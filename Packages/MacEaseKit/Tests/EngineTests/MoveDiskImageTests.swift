import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders(), .serialized, .enabled("Requires disk-image creation", { try TestDiskImage.probe() }))
struct MoveDiskImageTests {
    @Test(arguments: ["ExFAT", "MS-DOS FAT32"])
    func exclusiveRenameCapabilityIsMeasured(filesystem: String) throws {
        let volume = try TestDiskImage(filesystem: filesystem)
        defer { #expect(throws: Never.self) { try volume.close() } }
        let source = volume.mount.appending(path: "source.txt")
        let destination = volume.mount.appending(path: "destination.txt")
        try Data("source".utf8).write(to: source)
        let status = renamex_np(source.path, destination.path, UInt32(RENAME_EXCL))
        let failure = errno
        if status == 0 {
            #expect(!FileManager.default.fileExists(atPath: source.path))
            #expect(try Data(contentsOf: destination) == Data("source".utf8))
            try Data("second".utf8).write(to: source)
            let collision = renamex_np(source.path, destination.path, UInt32(RENAME_EXCL))
            let collisionError = errno
            #expect(collision == -1)
            #expect(collisionError == EEXIST)
            #expect(try Data(contentsOf: source) == Data("second".utf8))
            #expect(try Data(contentsOf: destination) == Data("source".utf8))
        } else {
            #expect(status == -1)
            #expect(failure == ENOTSUP || failure == EOPNOTSUPP)
            #expect(try Data(contentsOf: source) == Data("source".utf8))
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    @Test(arguments: [Settings.OutputMode.newFile, .replace])
    func existingTextConversionAndNewFileWorkOnExFAT(mode: Settings.OutputMode) async throws {
        let volume = try TestDiskImage(filesystem: "ExFAT")
        defer { #expect(throws: Never.self) { try volume.close() } }
        let support = try TestVolume.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let source = volume.mount.appending(path: "report.txt")
        let original = Data("first\r\nsecond\r\n".utf8)
        try original.write(to: source)
        var settings = Settings()
        settings.outputMode = mode
        let request = OperationRequest(op: .textLineEndings, options: .text(.lineEndings(.lf)), inputs: [source])
        let converted = await engine.run(OperationPlanner.batch(for: request, settings: settings), settings: settings) {
            _ in
        }
        let expected = mode == .replace ? source : volume.mount.appending(path: "report_lf.txt")
        #expect(converted.outcomes == [.succeeded(outputs: [expected], warnings: [])])
        #expect(try Data(contentsOf: expected) == Data("first\nsecond\n".utf8))
        #expect(try await engine.undo(converted.batchID) == [.restored])
        #expect(try Data(contentsOf: source) == original)
        let create = OperationRequest(
            op: .folderNewFile,
            options: .folder(.newFile(NewFileTemplate(pathExtension: "txt", defaultBaseName: "Untitled"))),
            inputs: [volume.mount])
        let created = await engine.run(OperationPlanner.batch(for: create, settings: settings), settings: settings) {
            _ in
        }
        let newFile = volume.mount.appending(path: "Untitled.txt")
        #expect(created.outcomes == [.succeeded(outputs: [newFile], warnings: [])])
        #expect(try Data(contentsOf: newFile).isEmpty)
        #expect(try await engine.undo(created.batchID) == [.restored])
        #expect(!FileManager.default.fileExists(atPath: newFile.path))
    }

    @Test func readOnlyPublicationReportsTheDestinationLocation() async throws {
        let volume = try TestDiskImage(filesystem: "ExFAT")
        defer { #expect(throws: Never.self) { try volume.close() } }
        let staged = volume.mount.appending(path: "staged.txt")
        try Data().write(to: staged)
        let destination = volume.mount.appending(path: ".Trashes/output")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try volume.unmount()
        try volume.attach(readOnly: true)
        do {
            _ = try await FileCommitter().create(
                [StagedFile(url: staged, name: "Untitled.txt", check: .newFile(.empty))], in: destination)
            Issue.record("Expected read-only destination refusal")
        } catch let failure as FileCommitter.CreationFailure {
            #expect(failure.reason == .permissionDenied(.trash))
            #expect(failure.retained.isEmpty)
        } catch let failure as EngineError {
            #expect(failure == .permissionDenied(.trash))
        }
        #expect(try Data(contentsOf: staged).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    @Test func undoWithUnmountedDestinationKeepsOriginalAndSkipsMissingCopy() async throws {
        let volume = try TestDiskImage(filesystem: "ExFAT")
        defer { #expect(throws: Never.self) { try volume.close() } }
        let sourceDirectory = try TestVolume.makeFolder()
        let source = sourceDirectory.appending(path: "original.txt")
        try Data("original content".utf8).write(to: source)
        let output = volume.mount.appending(path: "original.txt")
        try FileManager.default.copyItem(at: source, to: output)
        let support = sourceDirectory.appending(path: "support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: false)
        let store = HistoryStore(supportDirectory: support)
        let id = UUID()
        try await store.record(
            [.derived(output: output.path, stamp: FileStamp(of: output))], batch: id, operation: .textEncoding)
        try volume.unmount()
        #expect(try await store.undo(id) == [.skipped(.undoOutputChanged, path: output.path)])
        #expect((await store.records).first?.undone == true)
        #expect(try Data(contentsOf: source) == Data("original content".utf8))
        try volume.attach()
        #expect(try Data(contentsOf: output) == Data("original content".utf8))
    }
}
