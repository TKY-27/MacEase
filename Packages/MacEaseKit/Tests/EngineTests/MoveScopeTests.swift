import Foundation
import Testing

@testable import Engine

@Suite(.serialized) struct MoveScopeTests {
    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseScope-\(UUID().uuidString.prefix(8))")
        TestTemporaryFolders.register(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    @Test(arguments: [false, true])
    func legacyDerivedPublicationCopiesWhenStagingIsOnAnotherVolume(readingSource: Bool) async throws {
        let root = try workspace()
        let destination = try TestVolume.makeFolder()
        let source = destination.appending(path: "source.txt")
        try Data("source".utf8).write(to: source)
        let staged = root.appending(path: "staged.txt")
        try Data("converted".utf8).write(to: staged)
        let output = try await FileCommitter().derive(
            StagedFile(url: staged, name: "converted.txt", check: .text(.utf8)), nextTo: source,
            expectedStamp: readingSource ? try FileStamp(of: source) : nil)
        #expect(try Data(contentsOf: output.output) == Data("converted".utf8))
        #expect(try Data(contentsOf: source) == Data("source".utf8))
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(await FileCommitter().undo(.derived(output: output.output.path, stamp: output.stamp)) == .restored)
    }

    @Test func differentNameReplacePreservesCrossVolumeStagingBehavior() async throws {
        let root = try workspace()
        let destination = try TestVolume.makeFolder()
        let source = destination.appending(path: "original.txt")
        try Data("original bytes".utf8).write(to: source)
        let staged = root.appending(path: "staged.txt")
        try Data("converted bytes".utf8).write(to: staged)
        let replacement = try await FileCommitter().replace(
            original: source,
            with: StagedFile(url: staged, name: "converted.txt", check: .text(.utf8)),
            cloneDirectory: root, expectedStamp: FileStamp(of: source))
        let trashed = try #require(replacement.trashed)
        #expect(try Data(contentsOf: replacement.output) == Data("converted bytes".utf8))
        let undo = await FileCommitter().undo(
            .replaced(
                original: source.path, trashed: trashed.url.path,
                output: replacement.output.path, stamp: replacement.stamp, trashStamp: trashed.stamp))
        #expect(undo == .restored)
        #expect(try Data(contentsOf: source) == Data("original bytes".utf8))
        #expect(!FileManager.default.fileExists(atPath: replacement.output.path))
    }
}
