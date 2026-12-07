import Darwin
import Foundation
import Testing

@Suite struct TestTemporaryFoldersTests {
    @Test func exitGuardFailsForAnOwnedFixtureLeftBehind() async throws {
        let result = try await #require(processExitsWith: .failure, observing: [\.standardOutputContent]) {
            let folder = FileManager.default.temporaryDirectory.appending(path: "MacEaseGuard-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            TestTemporaryFolders.expectRemoval(folder)
            FileHandle.standardOutput.write(Data(folder.path.utf8))
            exit(EXIT_SUCCESS)
        }
        let path = String(decoding: result.standardOutputContent, as: UTF8.self)
        try #require(!path.isEmpty)
        try FileManager.default.removeItem(atPath: path)
    }

    @Test func throwingTestScopeRemovesOnlyItsOwnFixtures() async throws {
        let parent = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: parent) } }
        let test = try #require(Test.current)
        await #expect(throws: CancellationError.self) {
            try await TestTemporaryFolders().provideScope(for: test, testCase: Test.Case.current) {
                let owned = try TestTemporaryFolders.makeFolder(in: parent)
                try Data([1]).write(to: owned.appending(path: "payload"))
                throw CancellationError()
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty)
    }

    @Test func registeredSupportFoldersAreRemovedWhenTheTestProcessExits() async throws {
        let result = try await #require(processExitsWith: .success, observing: [\.standardOutputContent]) {
            let directory = FileManager.default.temporaryDirectory.appending(
                path: "MacEaseCleanup-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            TestTemporaryFolders.register(directory)
            TestTemporaryFolders.register(directory)
            try Data("support".utf8).write(to: directory.appending(path: "settings.json"))
            FileHandle.standardOutput.write(Data(directory.path.utf8))
            exit(EXIT_SUCCESS)
        }
        let path = String(decoding: result.standardOutputContent, as: UTF8.self)
        try #require(!path.isEmpty)
        defer {
            if FileManager.default.fileExists(atPath: path) {
                #expect(throws: Never.self) { try FileManager.default.removeItem(atPath: path) }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: path))
    }
}
