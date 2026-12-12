import Foundation
import Synchronization
import Testing
import os

@testable import Engine

@Suite(.serialized) struct MediaToolProcessTests {
    // Well beyond Dispatch's 64-thread soft limit.
    private static let childCount = 200
    private static let deadline = Duration.seconds(60)
    private static let hangDeadline = Duration.seconds(10)
    // Exceeds one 64 KiB pipe buffer.
    private static let fill = "printf '%0100000d\\n' 0"
    private static let shell = URL(fileURLWithPath: "/bin/sh")
    // Pipe buffer plus one read.
    private static let stalledMebibyteLimit = 4
    private static let descriptorRuns = 300
    // Larger than any pipe buffer.
    private static let unreadInputBytes = 4 * 1_024 * 1_024

    private static func tools(in folder: URL) throws -> MediaDownloadTools {
        for name in ["python3", "qjs", "ffmpeg", "ffprobe"] {
            try FileManager.default.createSymbolicLink(
                at: folder.appending(path: name), withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
        }
        return try MediaDownloadTools(directory: folder)
    }

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MediaToolProcess-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    @discardableResult
    private static func waitUntil(within limit: Duration = deadline, _ condition: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + limit
        while !condition(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private static func outcome<Success: Sendable>(
        of run: Task<Success, any Error>, within limit: Duration = hangDeadline
    ) async throws -> Result<Success, any Error>? {
        let finished = Mutex<Result<Success, any Error>?>(nil)
        Task {
            let result = await run.result
            finished.withLock { $0 = result }
        }
        try await waitUntil(within: limit) { finished.withLock { $0 != nil } }
        return finished.withLock { $0 }
    }

    private static func isAlive(_ identifier: Int32) -> Bool {
        kill(identifier, 0) == 0
    }

    /// The tool's descendants die with it.
    private static func expectStopped(_ identifiers: borrowing Mutex<[Int32]>) async throws {
        let recorded = identifiers.withLock { $0 }
        #expect(!recorded.isEmpty)
        try await waitUntil(within: .seconds(5)) { !recorded.contains(where: isAlive) }
        #expect(!recorded.contains(where: isAlive), "\(recorded) outlived the run")
    }

    private static func killSurvivors(_ identifiers: [Int32]) {
        for identifier in identifiers where isAlive(identifier) {
            kill(identifier, SIGKILL)
        }
    }

    @Test func manyChildrenFillingBothPipesAllFinish() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let script = "\(Self.fill) >&2; \(Self.fill); \(Self.fill) >&2"
        let finished = OSAllocatedUnfairLock(initialState: 0)
        let runs = Task {
            try await withThrowingTaskGroup(of: Data.self) { group in
                for _ in 0..<Self.childCount {
                    group.addTask {
                        let result = try await MediaToolProcess().run(
                            executable: Self.shell, arguments: ["-c", script], directory: folder, tools: tools)
                        finished.withLock { $0 += 1 }
                        return result.stdout
                    }
                }
                return try await group.reduce(into: [Data]()) { $0.append($1) }
            }
        }
        try await Self.waitUntil { finished.withLock { $0 } == Self.childCount }
        guard finished.withLock({ $0 }) == Self.childCount else {
            runs.cancel()
            Issue.record("Only \(finished.withLock { $0 }) of \(Self.childCount) children finished")
            return
        }
        let expected = Data(String(repeating: "0", count: 100_000).utf8 + [10])
        #expect(try await runs.value.allSatisfy { $0 == expected })
    }

    @Test func cancellationReapsManyChildrenIgnoringTermination() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let script = "trap '' TERM; \(Self.fill) >&2; echo started $$; \(Self.fill); exec /bin/sleep 600"
        let children = OSAllocatedUnfairLock(initialState: [Int32]())
        let cancelled = OSAllocatedUnfairLock(initialState: 0)
        defer { Self.killSurvivors(children.withLock { $0 }) }
        let runs = Task {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<Self.childCount {
                    group.addTask {
                        do {
                            _ = try await MediaToolProcess().run(
                                executable: Self.shell, arguments: ["-c", script], directory: folder, tools: tools
                            ) { line in
                                guard line.hasPrefix("started "), let child = Int32(line.dropFirst(8)) else { return }
                                children.withLock { $0.append(child) }
                            }
                        } catch is CancellationError {
                            cancelled.withLock { $0 += 1 }
                        } catch {
                            Issue.record("Unexpected failure: \(error)")
                        }
                    }
                }
            }
        }
        try await Self.waitUntil { children.withLock { $0.count } == Self.childCount }
        #expect(children.withLock { $0.count } == Self.childCount)
        runs.cancel()
        try await Self.waitUntil { cancelled.withLock { $0 } == Self.childCount }
        #expect(cancelled.withLock { $0 } == Self.childCount)
        #expect(children.withLock { $0 }.filter(Self.isAlive).isEmpty)
    }

    @Test func stalledLineCallbackHoldsBackOutputAndKeepsCap() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let counter = folder.appending(path: "written")
        // Twice the capture cap, counted per MiB.
        let script =
            "echo $$; i=0; while [ $i -lt 64 ]; do /bin/dd if=/dev/zero bs=1048576 count=1 2>/dev/null; "
            + "i=$((i+1)); echo $i > written; done"
        let children = Mutex<[Int32]>([])
        let writtenDuringStall = Mutex<Int?>(nil)
        defer { Self.killSurvivors(children.withLock { $0 }) }
        let run = Task {
            try await MediaToolProcess().runTyped(
                executable: Self.shell, arguments: ["-c", script], directory: folder, tools: tools
            ) { line in
                guard let child = Int32(line) else { return }
                children.withLock { $0.append(child) }
                Thread.sleep(forTimeInterval: 1)
                let written = FileManager.default.contents(atPath: counter.path).map {
                    String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                writtenDuringStall.withLock { $0 = Int(written ?? "0") }
            }
        }
        guard let outcome = try await Self.outcome(of: run) else {
            run.cancel()
            Issue.record("The runner did not return")
            return
        }
        let written = try #require(writtenDuringStall.withLock { $0 })
        #expect(written < Self.stalledMebibyteLimit)
        #expect(throws: MediaToolProcess.Failure.outputLimitExceeded) { try outcome.get() }
    }

    @Test func watchdogKeepsRunningWhileLineCallbackBlocks() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let children = Mutex<[Int32]>([])
        let ticks = Mutex(0)
        let ticksDuringStall = Mutex<Int?>(nil)
        defer { Self.killSurvivors(children.withLock { $0 }) }
        let run = Task {
            try await MediaToolProcess().runTyped(
                executable: Self.shell, arguments: ["-c", "echo $$; exec /bin/sleep 600"], directory: folder,
                tools: tools,
                monitor: MediaToolProcess.Monitor(interval: .milliseconds(50)) { ticks.withLock { $0 += 1 } }
            ) { line in
                guard let child = Int32(line) else { return }
                children.withLock { $0.append(child) }
                let before = ticks.withLock { $0 }
                Thread.sleep(forTimeInterval: 1)
                ticksDuringStall.withLock { $0 = ticks.withLock { $0 } - before }
            }
        }
        try await Self.waitUntil { ticksDuringStall.withLock { $0 } != nil }
        run.cancel()
        let stalled = try #require(ticksDuringStall.withLock { $0 })
        // Twenty expected; scheduling noise allowed.
        #expect(stalled >= 5)
        guard let outcome = try await Self.outcome(of: run) else {
            Issue.record("The runner did not return")
            return
        }
        #expect(throws: CancellationError.self) { try outcome.get() }
    }

    @Test func announcedDownloadWaitOutlastsInactivityLimit() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let script = "echo '[download] Sleeping 1.00 seconds as required by the site...'; sleep 1; echo done"
        let result = try await MediaToolProcess().runTyped(
            executable: Self.shell, arguments: ["-c", script], directory: folder, tools: tools,
            noProgressTimeout: .milliseconds(300), watchdogReset: .transfer(folder))
        #expect(String(decoding: result.stdout, as: UTF8.self).hasSuffix("done\n"))
    }

    @Test func watchdogStopsWaitingForGrandchildHoldingOutput() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let processes = Mutex<[Int32]>([])
        defer { Self.killSurvivors(processes.withLock { $0 }) }
        let run = Task {
            try await MediaToolProcess().runTyped(
                executable: Self.shell, arguments: ["-c", "/bin/sleep 600 & echo $!; echo $$"], directory: folder,
                tools: tools, noProgressTimeout: .milliseconds(300)
            ) { line in
                if let identifier = Int32(line) { processes.withLock { $0.append(identifier) } }
            }
        }
        guard let outcome = try await Self.outcome(of: run) else {
            run.cancel()
            Issue.record("The runner waited for the grandchild")
            return
        }
        #expect(throws: MediaToolProcess.Failure.timedOut) { try outcome.get() }
        let identifiers = processes.withLock { $0 }
        try #require(identifiers.count == 2)
        #expect(!Self.isAlive(identifiers[1]))
        #expect(Self.isAlive(identifiers[0]), "the runner signalled after the tool was reaped")
    }

    @Test func cancellationStopsARunningToolAndItsGrandchild() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let processes = Mutex<[Int32]>([])
        defer { Self.killSurvivors(processes.withLock { $0 }) }
        let run = Task {
            try await MediaToolProcess().runTyped(
                executable: Self.shell, arguments: ["-c", "/bin/sleep 600 & echo $!; echo $$; wait"],
                directory: folder, tools: tools
            ) { line in
                if let identifier = Int32(line) { processes.withLock { $0.append(identifier) } }
            }
        }
        try #require(
            try await Self.waitUntil {
                let identifiers = processes.withLock { $0 }
                return identifiers.count == 2 && identifiers.allSatisfy(Self.isAlive)
            })
        run.cancel()
        guard let outcome = try await Self.outcome(of: run) else {
            Issue.record("Cancellation waited for the tool")
            return
        }
        #expect(throws: CancellationError.self) { try outcome.get() }
        try await Self.expectStopped(processes)
    }

    @Test func cancellationAfterToolExitReturnsWithoutSignalling() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let processes = Mutex<[Int32]>([])
        defer { Self.killSurvivors(processes.withLock { $0 }) }
        let run = Task {
            try await MediaToolProcess().runTyped(
                executable: Self.shell, arguments: ["-c", "/bin/sleep 600 & echo $!; echo $$"], directory: folder,
                tools: tools
            ) { line in
                if let identifier = Int32(line) { processes.withLock { $0.append(identifier) } }
            }
        }
        try #require(
            try await Self.waitUntil {
                let identifiers = processes.withLock { $0 }
                return identifiers.count == 2 && Self.isAlive(identifiers[0]) && !Self.isAlive(identifiers[1])
            }, "the tool never exited while its grandchild held the output")
        run.cancel()
        guard let outcome = try await Self.outcome(of: run) else {
            Issue.record("Cancellation waited for the grandchild")
            return
        }
        #expect(throws: CancellationError.self) { try outcome.get() }
        let grandchild = processes.withLock { $0[0] }
        #expect(Self.isAlive(grandchild), "the runner signalled after the tool was reaped")
    }

    @Test func watchdogStopsChildThatStopsReadingInput() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let input = Pipe()
        try #require(fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1)
        let runner = MediaToolProcess()
        let children = Mutex<[Int32]>([])
        defer { Self.killSurvivors(children.withLock { $0 }) }
        let run = Task {
            try await runner.runTyped(
                executable: Self.shell, arguments: ["-c", "echo $$; exec /bin/sleep 600"], directory: folder,
                tools: tools, input: input.fileHandleForReading, noProgressTimeout: .milliseconds(300)
            ) { line in
                if let child = Int32(line) { children.withLock { $0.append(child) } }
            }
        }
        try await Self.waitUntil { !children.withLock { $0.isEmpty } }
        let child = try #require(children.withLock { $0.first })
        // Idle between writes is not a stall.
        try await Task.sleep(for: .milliseconds(900))
        #expect(Self.isAlive(child))
        let write = Task { try await runner.write(Data(count: Self.unreadInputBytes), to: input.fileHandleForWriting) }
        guard let written = try await Self.outcome(of: write) else {
            Issue.record("The stalled write never returned")
            return
        }
        #expect(throws: (any Error).self) { try written.get() }
        guard let outcome = try await Self.outcome(of: run) else {
            run.cancel()
            Issue.record("The runner did not return")
            return
        }
        #expect(throws: MediaToolProcess.Failure.timedOut) { try outcome.get() }
    }

    @Test func repeatedRunsLeaveNoDescriptorsOpen() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let before = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        for _ in 0..<Self.descriptorRuns {
            _ = try await MediaToolProcess().run(
                executable: Self.shell, arguments: ["-c", "echo out; echo err >&2"], directory: folder,
                tools: tools, noProgressTimeout: .seconds(30))
        }
        let after = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        // Slack for suites running in parallel.
        #expect(after - before < Self.descriptorRuns / 10)
    }

    @Test func lastErrorLineDecidesOverEarlierErrnoWarnings() {
        let diagnostics = """
            WARNING: optional cache: Permission denied
            WARNING: [Errno 28] No space left on device: '/cache/entry'
            ERROR: HTTP Error 429: Too Many Requests
            """
        #expect(
            MediaToolProcess.classifyExitFailure(diagnostics: diagnostics, status: 1)
                == .exited(status: 1, reason: MediaToolProcess.refusedMessage))
        #expect(
            MediaToolProcess.classifyExitFailure(
                diagnostics: "WARNING: retrying\nERROR: [Errno 13] Permission denied: '/out/video.mp4'", status: 1)
                == .permissionDenied("The destination or media tool is not accessible"))
    }

    @Test func classificationReadsTheErrorAfterLongDiagnostics() async throws {
        let folder = try Self.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        // Warnings alone exceed 64 KiB.
        let script = """
            i=0; while [ $i -lt 2000 ]; do echo "WARNING: fragment $i retried after a slow response" >&2; \
            i=$((i+1)); done; echo 'ERROR: HTTP Error 429: Too Many Requests' >&2; exit 1
            """
        await #expect(throws: MediaToolProcess.Failure.exited(status: 1, reason: MediaToolProcess.refusedMessage)) {
            try await MediaToolProcess().runTyped(
                executable: Self.shell, arguments: ["-c", script], directory: folder, tools: tools)
        }
    }
}
