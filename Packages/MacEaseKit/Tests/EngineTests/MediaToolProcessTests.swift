import Foundation
import Synchronization
import Testing

@testable import Engine

struct MediaToolProcessTests {
    // Well beyond Dispatch's 64-thread soft limit.
    private static let childCount = 200
    private static let deadline = Duration.seconds(60)
    // Exceeds one 64 KiB pipe buffer.
    private static let fill = "printf '%0100000d\\n' 0"

    private static func tools(in folder: URL) throws -> MediaDownloadTools {
        for name in ["python3", "qjs", "ffmpeg", "ffprobe"] {
            try FileManager.default.createSymbolicLink(
                at: folder.appending(path: name), withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
        }
        return try MediaDownloadTools(directory: folder)
    }

    private static func waitUntil(_ count: borrowing Mutex<Int>, reaches target: Int) async throws {
        let end = ContinuousClock.now + deadline
        while count.withLock({ $0 }) < target, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @Test func manyChildrenFillingBothPipesAllFinish() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MediaToolProcess-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let script = "\(Self.fill) >&2; \(Self.fill); \(Self.fill) >&2"
        let finished = Mutex(0)
        let runs = Task {
            try await withThrowingTaskGroup(of: Data.self) { group in
                for _ in 0..<Self.childCount {
                    group.addTask {
                        let result = try await MediaToolProcess().run(
                            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                            directory: folder, tools: tools)
                        finished.withLock { $0 += 1 }
                        return result.stdout
                    }
                }
                return try await group.reduce(into: [Data]()) { $0.append($1) }
            }
        }
        try await Self.waitUntil(finished, reaches: Self.childCount)
        guard finished.withLock({ $0 }) == Self.childCount else {
            runs.cancel()
            Issue.record("Only \(finished.withLock { $0 }) of \(Self.childCount) children finished")
            return
        }
        let expected = Data(String(repeating: "0", count: 100_000).utf8 + [10])
        #expect(try await runs.value.allSatisfy { $0 == expected })
    }

    @Test func cancellationReapsManyChildrenIgnoringTermination() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MediaToolProcess-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = try Self.tools(in: folder)
        let script = "trap '' TERM; \(Self.fill) >&2; echo started; \(Self.fill); exec /bin/sleep 600"
        let started = Mutex(0)
        let cancelled = Mutex(0)
        let runs = Task {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<Self.childCount {
                    group.addTask {
                        do {
                            _ = try await MediaToolProcess().run(
                                executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
                                directory: folder, tools: tools
                            ) { line in
                                if line == "started" { started.withLock { $0 += 1 } }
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
        try await Self.waitUntil(started, reaches: Self.childCount)
        #expect(started.withLock { $0 } == Self.childCount)
        runs.cancel()
        try await Self.waitUntil(cancelled, reaches: Self.childCount)
        #expect(cancelled.withLock { $0 } == Self.childCount)
    }
}
