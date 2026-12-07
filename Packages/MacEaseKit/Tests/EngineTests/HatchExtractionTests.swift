import Foundation
import MenuCatalog
import Testing

@testable import Engine

@Suite(TestTemporaryFolders(), .serialized) struct HatchExtractionTests {
    private var executable: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Vendor/build/macease-hatchzip")
    }

    @Test func extractedContentSurvivesUndoAndHistoryClear() async throws {
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "payload.txt")
        try Data("independently written payload".utf8).write(to: source)
        let archive = folder.appending(path: "bundle.zip")
        let writer = Process()
        writer.executableURL = URL(filePath: "/usr/bin/ditto")
        writer.arguments = ["-c", "-k", source.path, archive.path]
        try writer.run()
        writer.waitUntilExit()
        #expect(writer.terminationStatus == 0)
        let support = folder.appending(path: "support")
        let store = HatchExtractionStore(supportDirectory: support, executableURL: executable)
        let engine = try JobEngine(supportDirectory: support, concurrency: 1, hatchExtractions: store)
        let batch = OperationPlanner.batch(
            for: OperationRequest(
                op: .archiveHatchExtract, options: .archive(.hatchExtract(password: nil)), inputs: [archive]),
            settings: Settings())
        let result = await engine.run(batch, settings: Settings()) { _ in }
        let record = try #require(result.record)
        #expect(!record.canUndo)
        #expect(!FileManager.default.fileExists(atPath: archive.path))
        let output = URL(filePath: try #require(record.outputPaths.first)).appending(path: "payload.txt")
        #expect(try Data(contentsOf: output) == Data("independently written payload".utf8))
        #expect(try await engine.undo(batch.id).isEmpty)
        try await engine.history.clear()
        #expect(try Data(contentsOf: output) == Data("independently written payload".utf8))
        let reopened = HatchExtractionStore(supportDirectory: support, executableURL: executable)
        let session = try #require(reopened.sessions().first)
        #expect(session.state == "finished")
        #expect(session.output.path == output.deletingLastPathComponent().path)
    }

    @Test func encryptedArchiveRequestsPasswordWithoutRetainingFailedSession() async throws {
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "secret.txt")
        try Data("encrypted fixture content".utf8).write(to: source)
        let archive = folder.appending(path: "encrypted.zip")
        let writer = Process()
        writer.executableURL = URL(filePath: "/usr/bin/zip")
        writer.arguments = ["-q", "-j", "-P", "fixture-password", archive.path, source.path]
        try writer.run()
        writer.waitUntilExit()
        #expect(writer.terminationStatus == 0)
        let original = try Data(contentsOf: archive)
        let support = folder.appending(path: "support")
        let store = HatchExtractionStore(supportDirectory: support, executableURL: executable)
        let engine = try JobEngine(supportDirectory: support, concurrency: 1, hatchExtractions: store)
        for (password, expected) in [(nil, InvalidInput.passwordRequired), ("incorrect", .wrongPassword)] {
            let batch = ArchivePlanner.batch(
                .hatchExtract(password: password), op: .archiveHatchExtract, archives: [archive])
            let result = await engine.run(batch, settings: Settings()) { _ in }
            #expect(result.outcomes == [.failed(.invalidInput(expected))])
            #expect(try Data(contentsOf: archive) == original)
            #expect(try store.sessions().isEmpty)
        }
        let batch = ArchivePlanner.batch(
            .hatchExtract(password: "fixture-password"), op: .archiveHatchExtract, archives: [archive])
        let result = await engine.run(batch, settings: Settings()) { _ in }
        guard case .succeeded(let outputs, _) = result.outcomes.first else {
            Issue.record("The correct password did not extract the archive")
            return
        }
        let output = try #require(outputs.first).appending(path: "secret.txt")
        #expect(try Data(contentsOf: output) == Data(contentsOf: source))
    }

    @Test func selectedSplitVolumesProduceOneExtraction() async throws {
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "payload.txt")
        try Data("selected split archive payload".utf8).write(to: source)
        let archive = folder.appending(path: "split.zip")
        let writer = Process()
        writer.executableURL = URL(filePath: "/usr/bin/ditto")
        writer.arguments = ["-c", "-k", source.path, archive.path]
        try writer.run()
        writer.waitUntilExit()
        #expect(writer.terminationStatus == 0)
        let bytes = try Data(contentsOf: archive)
        let first = archive.appendingPathExtension("001")
        let second = archive.appendingPathExtension("002")
        try bytes.prefix(bytes.count / 2).write(to: first)
        try bytes.suffix(from: bytes.count / 2).write(to: second)
        try FileManager.default.removeItem(at: archive)
        let support = folder.appending(path: "support")
        let store = HatchExtractionStore(supportDirectory: support, executableURL: executable)
        let engine = try JobEngine(supportDirectory: support, concurrency: 2, hatchExtractions: store)
        let batch = ArchivePlanner.batch(
            .hatchExtract(password: nil), op: .archiveHatchExtract, archives: [second, first, second])
        #expect(batch.items.count == 1)
        #expect(batch.items.first?.inputs == [first])
        let result = await engine.run(batch, settings: Settings()) { _ in }
        guard case .succeeded(let outputs, _) = result.outcomes.first else {
            Issue.record("The selected split set did not extract")
            return
        }
        #expect(result.outcomes.count == 1)
        #expect(try store.sessions().count == 1)
        let output = try #require(outputs.first).appending(path: "payload.txt")
        #expect(try Data(contentsOf: output) == Data(contentsOf: source))
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(!FileManager.default.fileExists(atPath: second.path))
    }

    @Test func cloudFolderAliasIsRejectedBeforeOpeningArchive() async throws {
        let folder = try TestVolume.makeFolder()
        let cloud = folder.appending(path: "Library/Mobile Documents/CloudDocs")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        let original = Data("untouched cloud fixture".utf8)
        try original.write(to: cloud.appending(path: "archive.zip"))
        let alias = folder.appending(path: "Desktop")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: cloud)
        let support = folder.appending(path: "support")
        let store = HatchExtractionStore(supportDirectory: support, executableURL: executable)
        do {
            _ = try await store.extract(input: alias.appending(path: "archive.zip")) { _ in }
            Issue.record("A cloud-folder alias unexpectedly reached extraction")
        } catch let error as EngineError {
            #expect(error == .unexpected("Cloud and network locations cannot be extracted in place"))
        }
        #expect(try Data(contentsOf: cloud.appending(path: "archive.zip")) == original)
        #expect(try store.sessions().isEmpty)
    }

    @Test func corruptArchiveDoesNotChangeSource() async throws {
        let folder = try TestVolume.makeFolder()
        let archive = folder.appending(path: "invalid.zip")
        let original = Data("PK not an archive".utf8)
        try original.write(to: archive)
        let support = folder.appending(path: "support")
        let store = HatchExtractionStore(supportDirectory: support, executableURL: executable)
        let engine = try JobEngine(supportDirectory: support, concurrency: 1, hatchExtractions: store)
        let batch = ArchivePlanner.batch(.hatchExtract(password: nil), op: .archiveHatchExtract, archives: [archive])
        let result = await engine.run(batch, settings: Settings()) { _ in }
        guard case .failed = result.outcomes.first else {
            Issue.record("An invalid archive unexpectedly succeeded")
            return
        }
        #expect(try Data(contentsOf: archive) == original)
        #expect(result.record == nil)
        #expect(try store.sessions().isEmpty)
    }

    @Test func completionWarningReachesJobOutcome() async throws {
        let folder = try TestVolume.makeFolder()
        let archive = folder.appending(path: "warning.zip")
        try Data("protocol fixture".utf8).write(to: archive)
        let output = folder.appending(path: "extracted", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let event = try JSONSerialization.data(withJSONObject: [
            "event": "finished", "output": output.path, "message": "Folder attributes were not restored",
        ])
        let line = try #require(String(data: event, encoding: .utf8))
        let executable = folder.appending(path: "hatch-protocol-fixture.sh")
        try "#!/bin/sh\nread request\ncat <<'EVENT'\n\(line)\nEVENT\n".write(
            to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let support = folder.appending(path: "support")
        let store = HatchExtractionStore(supportDirectory: support, executableURL: executable)
        let engine = try JobEngine(supportDirectory: support, concurrency: 1, hatchExtractions: store)
        let batch = ArchivePlanner.batch(.hatchExtract(password: nil), op: .archiveHatchExtract, archives: [archive])
        let outcome = await engine.run(batch, settings: Settings()) { _ in }
        guard case .succeeded(let outputs, let warnings) = try #require(outcome.outcomes.first) else {
            Issue.record("Warning completion did not succeed")
            return
        }
        #expect(outputs == [output])
        #expect(warnings == [.archiveFolderAttributesNotRestored])
    }

    @Test func runningExtractionsLeaveConcurrencyPoolFree() async throws {
        let folder = try TestVolume.makeFolder()
        let executable = folder.appending(path: "hatch-pause-fixture.sh")
        try "#!/bin/sh\nread request\nread command\necho '{\"event\":\"paused\",\"output\":\"/\"}'\n".write(
            to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let store = HatchExtractionStore(supportDirectory: folder.appending(path: "support"), executableURL: executable)
        // More extractions than cooperative threads.
        let sessions = (0..<ProcessInfo.processInfo.activeProcessorCount + 2).map { _ in UUID() }
        for id in sessions {
            // Separate parents avoid coordination waits.
            let parent = folder.appending(path: id.uuidString, directoryHint: .isDirectory)
            let session = store.directory.appending(path: id.uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
            let archive = parent.appending(path: "paused.zip")
            try Data("protocol fixture".utf8).write(to: archive)
            let manifest = try JSONSerialization.data(withJSONObject: [
                "input": archive.path, "output": parent.path, "state": "paused",
            ])
            try manifest.write(to: session.appending(path: "manifest.json"))
        }
        let extractions = sessions.map { id in
            Task { try await store.extract(input: nil, resuming: id) { _ in } }
        }
        // Overcommit queue unblocks a starved pool.
        DispatchQueue(label: "HatchExtractionTests.unblock").asyncAfter(deadline: .now() + 5) {
            for extraction in extractions { extraction.cancel() }
        }
        let start = ContinuousClock.now
        try await Task.sleep(for: .milliseconds(500))
        #expect(ContinuousClock.now - start < .seconds(3))
        for extraction in extractions { extraction.cancel() }
        for extraction in extractions {
            #expect(try await extraction.value.paused)
        }
    }
}
