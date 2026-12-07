import Darwin
import Foundation
import Synchronization
import Testing

struct TestTemporaryFolders: SuiteTrait, TestTrait, TestScoping {
    private final class Folders: Sendable {
        let paths = Mutex<Set<String>>([])

        func removeAll(report: (String) -> Void) {
            for path in paths.withLock({ $0 }) {
                do {
                    try FileManager.default.removeItem(atPath: path)
                } catch CocoaError.fileNoSuchFile {
                    continue
                } catch {
                    report("Failed to remove test fixture at \(path): \(error)")
                }
            }
        }
    }

    private static let ownedPaths: Mutex<Set<String>> = {
        // Runs after fixture and disk-image cleanup.
        atexit {
            let remaining = ownedPaths.withLock { paths in
                paths.filter { path in
                    var metadata = stat()
                    return lstat(path, &metadata) == 0 || (errno != ENOENT && errno != ENOTDIR)
                }
            }
            if !remaining.isEmpty {
                let message = "Expected zero remaining test fixtures, found \(remaining.count): \(remaining.sorted())\n"
                FileHandle.standardError.write(Data(message.utf8))
                _exit(EXIT_FAILURE)
            }
        }
        return Mutex([])
    }()

    @TaskLocal private static var current: Folders?
    private static let shared: Folders = {
        atexit {
            shared.removeAll {
                FileHandle.standardError.write(Data("\($0)\n".utf8))
            }
        }
        return Folders()
    }()

    var isRecursive: Bool { true }

    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        testCase == nil ? nil : self
    }

    func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void)
        async throws
    {
        let folders = Folders()
        defer { folders.removeAll { Issue.record(Comment(rawValue: $0)) } }
        try await Self.$current.withValue(folders) { try await function() }
    }

    static func makeFolder(in parent: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let folder = parent.appending(path: "MacEaseTests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        register(folder)
        return folder
    }

    static func expectRemoval(_ folder: URL) {
        _ = ownedPaths.withLock { $0.insert(folder.path) }
    }

    static func register(_ folder: URL) {
        expectRemoval(folder)
        _ = (current ?? shared).paths.withLock { $0.insert(folder.path) }
    }

    static func registerShared(_ folder: URL) {
        expectRemoval(folder)
        _ = shared.paths.withLock { $0.insert(folder.path) }
    }
}
