import Darwin
import Foundation
import MenuCatalog
import Synchronization
import Testing

@testable import Engine

private final class CommitCollisionPresenter: NSObject, NSFilePresenter, Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let creation = Mutex<Result<Void, any Error>?>(nil)
    private let destination: URL

    init(source: URL, destination: URL) {
        presentedItemURL = source
        self.destination = destination
    }

    func relinquishPresentedItem(toWriter writer: @Sendable ((@Sendable () -> Void)?) -> Void) {
        creation.withLock { result in
            guard result == nil else { return }
            result = Result { try Data("other writer".utf8).write(to: destination, options: .withoutOverwriting) }
        }
        writer(nil)
    }
}

private func write(_ text: String, to url: URL) throws {
    try Data(text.utf8).write(to: url)
}

private func read(_ url: URL) throws -> String {
    try String(contentsOf: url, encoding: .utf8)
}

private func setACL(_ text: String, on url: URL) throws {
    guard let acl = acl_from_text(text) else { throw POSIXError(.init(rawValue: errno) ?? .EINVAL) }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    guard acl_set_file(url.path, ACL_TYPE_EXTENDED, acl) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
}

private func aclText(of url: URL) throws -> String? {
    guard let acl = acl_get_file(url.path, ACL_TYPE_EXTENDED) else {
        if errno == ENOENT { return nil }
        throw POSIXError(.init(rawValue: errno) ?? .EIO)
    }
    defer { acl_free(UnsafeMutableRawPointer(acl)) }
    guard let text = acl_to_text(acl, nil) else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    defer { acl_free(text) }
    return String(cString: text)
}

private func replacing(_ original: URL, name: String, text: String) -> WorkItem {
    WorkItem(inputs: [original]) { context in
        let staged = try context.stagingURL(for: original, name: name)
        try write(text, to: staged)
        return .replace(original: original, output: StagedFile(url: staged, name: name, check: .text(.utf8)))
    }
}

@Suite(TestTemporaryFolders(), .serialized) struct CommitTests {
    @Test func occupiedNamesAndRacingPublishersKeepTheirFiles() async throws {
        let seed: UInt64 = 4001
        var random = SeededRandom(seed: seed)
        for index in 0..<6 {
            let label: Comment = "seed \(seed) case \(index)"
            let folder = try TestTemporaryFolders.makeFolder()
            let source = folder.appending(path: "source.txt")
            let staged = folder.appending(path: "staged.txt")
            let missing = folder.appending(path: "missing")
            try write("original", to: source)
            try write("derived", to: staged)
            let stem = "résumé.\(random.next())"
            let ext = index.isMultiple(of: 3) ? "tar.gz" : "txt"
            func candidate(_ number: Int) -> URL {
                let suffix = number == 1 ? "" : " (\(number))"
                return folder.appending(path: "\(stem)\(suffix).\(ext)")
            }
            let count = Int.random(in: 1...16, using: &random)
            for number in 1...count {
                if number.isMultiple(of: 2) {
                    try write("keep \(number)", to: candidate(number))
                } else {
                    try FileManager.default.createSymbolicLink(at: candidate(number), withDestinationURL: missing)
                }
            }
            let base = candidate(1).lastPathComponent
            let planned = try AvailableName.url(for: base, in: folder)
            #expect(planned == candidate(count + 1), label)
            let rename = index.isMultiple(of: 2)
            let presenter = CommitCollisionPresenter(
                source: rename ? source : staged, destination: candidate(count + 1))
            NSFileCoordinator.addFilePresenter(presenter)
            defer { NSFileCoordinator.removeFilePresenter(presenter) }
            let result: FileCommitter.Committed
            if rename {
                result = try FileCommitter().rename(source, to: base)
            } else {
                result = try await FileCommitter().derive(
                    StagedFile(url: staged, name: base, check: .text(.utf8)), nextTo: source)
            }
            #expect(result.output == candidate(count + 2), label)
            #expect(try read(result.output) == (rename ? "original" : "derived"), label)
            #expect(try read(candidate(count + 1)) == "other writer", label)
            for number in 1...count {
                if number.isMultiple(of: 2) {
                    #expect(try read(candidate(number)) == "keep \(number)", label)
                } else {
                    #expect(
                        try FileManager.default.destinationOfSymbolicLink(atPath: candidate(number).path)
                            == missing.path, label)
                }
            }
        }
    }

    @Test func fallbackCommitsKeepOriginalBytesAcrossOutputModes() async throws {
        let seed: UInt64 = 2002
        var random = SeededRandom(seed: seed)
        let engine = try ImageFixtures.engine(concurrency: 1)
        for index in 0..<12 {
            let label: Comment = "seed \(seed) case \(index)"
            let folder = try TestVolume.makeFolder()
            let original = folder.appending(path: "é.\(random.next()).txt")
            let before = Data(String(random.next()).utf8)
            let after = Data(String(random.next()).utf8)
            try before.write(to: original)
            let work = WorkItem(inputs: [original]) { context in
                context.markFallbackInputUsed()
                let staged = try context.stagingURL(for: original, name: "converted.txt")
                try after.write(to: staged)
                return .replace(
                    original: original,
                    output: StagedFile(url: staged, name: original.lastPathComponent, check: .text(.utf8)))
            }
            var settings = Settings()
            settings.outputMode = index.isMultiple(of: 2) ? .replace : .newFile
            let outcome = await engine.run(Batch(operation: .textEncoding, items: [work]), settings: settings) { _ in }
            let output = URL(fileURLWithPath: try #require(outcome.record?.outputPaths.first, label))
            #expect(output.path != original.path, label)
            #expect(try Data(contentsOf: original) == before, label)
            #expect(try Data(contentsOf: output) == after, label)
            #expect(try await engine.undo(outcome.batchID) == [.restored], label)
            #expect(try Data(contentsOf: original) == before, label)
            #expect(!FileManager.default.fileExists(atPath: output.path), label)
        }
    }

    @Test func permissionErrorsUseTheFailingLocationIncludingReadOnlyVolumes() {
        let destination = "/Volumes/MacEaseFixture/report.txt"
        for code in [EACCES, EROFS] {
            let failure = NSError(
                domain: NSPOSIXErrorDomain, code: Int(code),
                userInfo: [NSFilePathErrorKey: destination])
            #expect(EngineError.wrapping(failure, path: "/tmp/source.txt") == .permissionDenied(.removableVolume))
        }
    }

    @Test func folderRenameUndoResolvesSymlinkedParent() async throws {
        let boot = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        TestTemporaryFolders.register(boot)
        try FileManager.default.createDirectory(at: boot, withIntermediateDirectories: false)
        let disk = try TestVolume.makeFolder()
        let sourceDirectory = disk.appending(path: "source")
        let alias = boot.appending(path: "alias")
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: sourceDirectory.path)
        let folder = alias.appending(path: "old")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let batch = Batch(
            operation: .folderRename,
            items: [
                WorkItem(inputs: [folder]) { _ in
                    .rename([RenamePlan(url: folder, newName: "new")])
                }
            ])
        let engine = try ImageFixtures.engine()
        let renamed = await engine.run(batch, settings: Settings()) { _ in }
        #expect(try await engine.undo(renamed.batchID) == [.restored])
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test(arguments: ["note.txt", "note.json", "NOTE.txt"])
    func replacementSkipsOriginalEditedDuringTheJob(outputName: String) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let original = folder.appending(path: "note.txt")
        try write("old", to: original)
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [original]) { context in
            let staged = try context.stagingURL(for: original, name: outputName)
            try write("converted", to: staged)
            try write("saved by another app", to: original)
            return .replace(original: original, output: StagedFile(url: staged, name: outputName, check: .text(.utf8)))
        }

        let outcome = await engine.run(Batch(operation: .textLineEndings, items: [workItem]), settings: Settings()) {
            _ in
        }

        #expect(outcome.outcomes == [.skipped(.changedSinceScan)])
        #expect(try read(original) == "saved by another app")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["note.txt"])
        #expect(outcome.record == nil)
    }

    @Test func replacementSkipsSameSizeEditWithChangedModificationDate() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let original = folder.appending(path: "note.txt")
        try write("old", to: original)
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [original]) { context in
            let staged = try context.stagingURL(for: original, name: "note.txt")
            try write("replacement", to: staged)
            let stamp = try FileStamp(of: original)
            try write("new", to: original)
            try FileManager.default.setAttributes(
                [.modificationDate: stamp.modified.addingTimeInterval(1)], ofItemAtPath: original.path)
            return .replace(original: original, output: StagedFile(url: staged, name: "note.txt", check: .text(.utf8)))
        }

        let outcome = await engine.run(Batch(operation: .textLineEndings, items: [workItem]), settings: Settings()) {
            _ in
        }

        #expect(outcome.outcomes == [.skipped(.changedSinceScan)])
        #expect(try read(original) == "new")
        #expect(outcome.record == nil)
    }

    @Test(arguments: [["first output", "second output"], ["one", "two"]])
    func concurrentReplacementsPreserveBackupsAndUndo(texts: [String]) async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "note.txt")
        try write("old", to: original)
        let engine = try ImageFixtures.engine()
        let barrier = CommitBarrier()
        let workItems = texts.map { text in
            WorkItem(inputs: [original]) { context in
                let staged = try context.stagingURL(for: original, name: "note.txt")
                try write(text, to: staged)
                await barrier.arrive()
                return .replace(
                    original: original, output: StagedFile(url: staged, name: "note.txt", check: .text(.utf8)))
            }
        }

        let outcome = await engine.run(Batch(operation: .textLineEndings, items: workItems), settings: Settings()) {
            _ in
        }

        let expectedCommits = texts.first?.utf8.count == "old".utf8.count ? texts.count : 1
        #expect(outcome.outcomes.filter { $0 == .skipped(.changedSinceScan) }.count == texts.count - expectedCommits)
        #expect(outcome.outcomes.filter { if case .succeeded = $0 { true } else { false } }.count == expectedCommits)
        #expect(texts.contains(try read(original)))
        let record = try #require(outcome.record)
        #expect(record.items.count == expectedCommits)
        guard case .replaced(_, let trashed, _, _, _) = try #require(record.items.first) else {
            Issue.record("expected replaced record")
            return
        }
        #expect(try read(URL(fileURLWithPath: trashed)) == "old")
        #expect(try await engine.history.undo(record.id) == Array(repeating: .restored, count: expectedCommits))
        #expect(try read(original) == "old")
    }

    @Test func undoWaitsForTheCommitGateBeforeCheckingTheOutput() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "race.txt")
        try write("original", to: original)
        let engine = try ImageFixtures.engine()
        let first = await engine.run(
            Batch(operation: .textLineEndings, items: [replacing(original, name: "race.txt", text: "first")]),
            settings: Settings()
        ) { _ in }
        let firstRecord = try #require(first.record)
        let staged = folder.appending(path: "staged.txt")
        let cloneDirectory = folder.appending(path: "clones")
        try FileManager.default.createDirectory(at: cloneDirectory, withIntermediateDirectories: false)
        try write("second replacement", to: staged)
        let expectedStamp = try FileStamp(of: original)
        let (started, continuation) = AsyncStream<Void>.makeStream()
        try await engine.history.commitGate.acquire()
        let pendingUndo = Task {
            continuation.yield(())
            continuation.finish()
            return try await engine.undo(firstRecord.id)
        }
        for await _ in started { break }
        do {
            let replaced = try await FileCommitter().replace(
                original: original, with: StagedFile(url: staged, name: "race.txt", check: .text(.utf8)),
                cloneDirectory: cloneDirectory, expectedStamp: expectedStamp)
            let trashed = try #require(replaced.trashed)
            try await engine.history.record(
                [
                    .replaced(
                        original: original.path, trashed: trashed.url.path, output: replaced.output.path,
                        stamp: replaced.stamp, trashStamp: trashed.stamp)
                ],
                batch: UUID(), operation: .textLineEndings)
            await engine.history.commitGate.release()
        } catch {
            await engine.history.commitGate.release()
            _ = try await pendingUndo.value
            throw error
        }

        #expect(try await pendingUndo.value == [.skipped(.undoOutputChanged, path: original.path)])
        #expect(try read(original) == "second replacement")
        guard case .replaced(_, let firstBackup, _, _, _) = try #require(firstRecord.items.first) else {
            Issue.record("expected replaced record")
            return
        }
        #expect(try read(URL(fileURLWithPath: firstBackup)) == "original")
    }

    @Test func cancelledUndoCannotBypassTheHeldCommitGate() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let original = folder.appending(path: "before.txt")
        try write("keep", to: original)
        let engine = try ImageFixtures.engine()
        let outcome = await engine.run(
            Batch(
                operation: .folderRename,
                items: [
                    WorkItem(inputs: [original]) { _ in .rename([RenamePlan(url: original, newName: "after.txt")]) }
                ]), settings: Settings()
        ) { _ in }
        try await engine.history.commitGate.acquire()
        let pendingUndo = Task { try await engine.undo(outcome.batchID) }
        pendingUndo.cancel()
        await #expect(throws: CancellationError.self) { try await pendingUndo.value }
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(try read(folder.appending(path: "after.txt")) == "keep")
        await engine.history.commitGate.release()
        #expect(try await engine.undo(outcome.batchID) == [.restored])
    }

    @Test func replaceWithSameNameTrashesOriginalAndUndoRestoresIt() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "note.txt")
        try write("old", to: original)
        let engine = try ImageFixtures.engine()

        let outcome = await engine.run(
            Batch(operation: .textLineEndings, items: [replacing(original, name: "note.txt", text: "new")]),
            settings: Settings()
        ) { _ in }

        #expect(outcome.outcomes == [.succeeded(outputs: [original], warnings: [])])
        #expect(try read(original) == "new")
        let record = try #require(outcome.record)
        guard case .replaced(_, let trashed, _, _, _) = try #require(record.items.first) else {
            Issue.record("expected replaced record")
            return
        }
        #expect(trashed.contains("/.Trashes/"))
        #expect(URL(fileURLWithPath: trashed).lastPathComponent == "note.txt")
        #expect(try read(URL(fileURLWithPath: trashed)) == "old")

        #expect(try await engine.history.undo(record.id) == [.restored])
        #expect(try read(original) == "old")
        #expect(!FileManager.default.fileExists(atPath: trashed))
    }

    @Test(arguments: [0o600, 0o640, 0o4755, 0o2755] as [mode_t])
    func maskedReplaceKeepsTheOriginalsPermissionsAndACL(mode: mode_t) async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "private.txt")
        try write("old", to: original)
        let canary = "com.example.canary"
        let status = setxattr(original.path, canary, "secret", 6, 0, 0)
        guard status == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        try setACL("!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:writeextattr", on: original)
        guard chmod(original.path, mode) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let before = try FileManager.default.attributesOfItem(atPath: original.path)
        let originalACL = try aclText(of: original)
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [original]) { context in
            let staged = try context.stagingURL(for: original, name: "private.txt")
            try write("masked", to: staged)
            return .replace(
                original: original,
                output: StagedFile(url: staged, name: "private.txt", check: .text(.utf8), hidesSourceContent: true))
        }

        let outcome = await engine.run(Batch(operation: .textLineEndings, items: [workItem]), settings: Settings()) {
            _ in
        }

        #expect(outcome.outcomes == [.succeeded(outputs: [original], warnings: [])])
        #expect(try read(original) == "masked")
        let after = try FileManager.default.attributesOfItem(atPath: original.path)
        #expect(after[.posixPermissions] as? Int == Int(mode & 0o777))
        #expect(after[.ownerAccountID] as? Int == before[.ownerAccountID] as? Int)
        #expect(after[.groupOwnerAccountID] as? Int == before[.groupOwnerAccountID] as? Int)
        #expect(try aclText(of: original) == originalACL)
        #expect(getxattr(original.path, canary, nil, 0, 0, 0) < 0)

        #expect(try await engine.undo(outcome.batchID) == [.restored])
        #expect(try read(original) == "old")
        let restored = try FileManager.default.attributesOfItem(atPath: original.path)
        #expect(restored[.posixPermissions] as? Int == Int(mode))
        #expect(try aclText(of: original) == originalACL)
        #expect(getxattr(original.path, canary, nil, 0, 0, 0) == 6)
    }

    @Test(arguments: [false, true])
    func undoRestoresTheOriginalsGroupModeAndWholeACL(masked: Bool) async throws {
        let folder = try TestVolume.makeFolder()
        let shared = folder.appending(path: "shared.txt")
        let bare = folder.appending(path: "bare.txt")
        var folderStat = stat()
        guard lstat(folder.path, &folderStat) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        var groups = [gid_t](repeating: 0, count: Int(NGROUPS_MAX))
        let groupCount = Int(getgroups(Int32(groups.count), &groups))
        let otherGroup = try #require(groups.prefix(max(groupCount, 0)).first { $0 != folderStat.st_gid })
        for url in [shared, bare] {
            try write("old", to: url)
            guard chown(url.path, uid_t.max, otherGroup) == 0, chmod(url.path, 0o640) == 0 else {
                throw POSIXError(.init(rawValue: errno) ?? .EIO)
            }
        }
        try setACL(
            """
            !#acl 1
            group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny:writeextattr
            group:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:deny,inherited:chown
            """, on: shared)
        let sharedACL = try #require(try aclText(of: shared))
        #expect(sharedACL.contains("inherited"))
        let committer = FileCommitter()

        for url in [shared, bare] {
            let label: Comment = "\(url.lastPathComponent) masked \(masked)"
            let before = try FileManager.default.attributesOfItem(atPath: url.path)
            let expectedACL = try aclText(of: url)
            let cloneDirectory = folder.appending(path: "clones-\(url.lastPathComponent)")
            try FileManager.default.createDirectory(at: cloneDirectory, withIntermediateDirectories: false)
            try setACL(
                "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow,file_inherit:read",
                on: cloneDirectory)
            let staged = folder.appending(path: "staged-\(url.lastPathComponent)")
            try write("new", to: staged)

            let replaced = try await committer.replace(
                original: url,
                with: StagedFile(
                    url: staged, name: url.lastPathComponent, check: .text(.utf8), hidesSourceContent: masked),
                cloneDirectory: cloneDirectory, expectedStamp: FileStamp(of: url))
            let trashed = try #require(replaced.trashed)
            let undone = await committer.undo(
                .replaced(
                    original: url.path, trashed: trashed.url.path, output: replaced.output.path,
                    stamp: replaced.stamp, trashStamp: trashed.stamp))

            #expect(undone == .restored, label)
            #expect(try read(url) == "old", label)
            let restored = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(restored[.posixPermissions] as? Int == 0o640, label)
            #expect(restored[.ownerAccountID] as? Int == before[.ownerAccountID] as? Int, label)
            #expect(restored[.groupOwnerAccountID] as? Int == Int(otherGroup), label)
            #expect(try aclText(of: url) == expectedACL, label)
        }
    }

    @Test func maskedNewFileGetsTheSamePermissionsAsAnUnmaskedOne() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let source = folder.appending(path: "source.txt")
        try write("source", to: source)
        guard chmod(source.path, 0o600) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let engine = try ImageFixtures.engine()
        func derived(_ name: String, masked: Bool) -> WorkItem {
            WorkItem(inputs: [source]) { context in
                let staged = try context.stagingURL(for: source, name: name)
                try write("derived", to: staged)
                return .derived(
                    nextTo: source,
                    outputs: [StagedFile(url: staged, name: name, check: .text(.utf8), hidesSourceContent: masked)])
            }
        }

        _ = await engine.run(
            Batch(
                operation: .textConvert,
                items: [derived("plain.txt", masked: false), derived("masked.txt", masked: true)]),
            settings: Settings()
        ) { _ in }

        let plain = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "plain.txt").path)
        let masked = try FileManager.default.attributesOfItem(atPath: folder.appending(path: "masked.txt").path)
        #expect(plain[.posixPermissions] != nil)
        #expect(masked[.posixPermissions] as? Int == plain[.posixPermissions] as? Int)
    }

    @Test func caseOnlyReplacementCanBeUndone() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "NOTE.txt")
        let output = folder.appending(path: "note.txt")
        try write("original", to: original)
        let engine = try ImageFixtures.engine()
        let outcome = await engine.run(
            Batch(operation: .textLineEndings, items: [replacing(original, name: "note.txt", text: "converted")]),
            settings: Settings()
        ) { _ in }

        #expect(outcome.outcomes == [.succeeded(outputs: [output], warnings: [])])
        #expect(try read(output) == "converted")
        let record = try #require(outcome.record)
        #expect(try await engine.history.undo(record.id) == [.restored])
        #expect(try read(original) == "original")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["NOTE.txt"])
    }

    @Test func folderInputWithUnreadableChildStillRunsBody() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let locked = folder.appending(path: ".locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer {
            #expect(throws: Never.self) {
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            }
        }
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [folder]) { _ in .text("folder report", .report) }

        let outcome = await engine.run(Batch(operation: .folderTree, items: [workItem]), settings: Settings()) { _ in }

        #expect(outcome.outcomes == [.succeeded(outputs: [], warnings: [])])
        #expect(outcome.reportText == "folder report")
    }

    @Test func derivedFolderWithUnreadableChildStillRecordsCommit() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let original = folder.appending(path: "archive.tar")
        let output = folder.appending(path: "extracted")
        let staged = folder.appending(path: "staged")
        try write("archive", to: original)
        defer {
            for candidate in [staged, output] where FileManager.default.fileExists(atPath: candidate.path) {
                #expect(throws: Never.self) {
                    try FileManager.default.setAttributes(
                        [.posixPermissions: 0o700], ofItemAtPath: candidate.appending(path: "locked").path)
                }
            }
        }
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [original]) { _ in
            let child = staged.appending(path: "locked")
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
            try write("keep", to: child.appending(path: "child.txt"))
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: child.path)
            return .derived(nextTo: original, outputs: [StagedFile(url: staged, name: "extracted", check: .folder)])
        }

        let outcome = await engine.run(Batch(operation: .archiveExtract, items: [workItem]), settings: Settings()) {
            _ in
        }

        #expect(outcome.outcomes == [.succeeded(outputs: [output], warnings: [])])
        let record = try #require(outcome.record)
        #expect(record.items.count == 1)
        #expect(try await engine.history.undo(record.id) == [.skipped(.undoOutputChanged, path: output.path)])
        #expect(FileManager.default.fileExists(atPath: output.path))
    }

    @Test func replaceWithNewExtensionKeepsBothUntilTrashed() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "data.csv")
        try write("a,b", to: original)
        let engine = try ImageFixtures.engine()

        let outcome = await engine.run(
            Batch(operation: .textConvert, items: [replacing(original, name: "data.json", text: "[]")]),
            settings: Settings()
        ) { _ in }

        let output = folder.appending(path: "data.json")
        #expect(outcome.outcomes == [.succeeded(outputs: [output], warnings: [])])
        #expect(!FileManager.default.fileExists(atPath: original.path))
        let record = try #require(outcome.record)
        _ = try await engine.history.undo(record.id)
        #expect(try read(original) == "a,b")
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func derivedOutputsGetNumberedNames() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "clip.txt")
        try write("x", to: original)
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [original]) { context in
            let first = try context.stagingURL(for: original, name: "clip.txt")
            try write("one", to: first)
            return .derived(nextTo: original, outputs: [StagedFile(url: first, name: "clip.txt", check: .text(.utf8))])
        }

        let outcome = await engine.run(
            Batch(operation: .videoToGIF, items: [workItem, workItem]), settings: Settings()
        ) { _ in
        }

        let names = outcome.outcomes.flatMap { outcome -> [String] in
            if case .succeeded(let outputs, _) = outcome { outputs.map(\.lastPathComponent) } else { [] }
        }
        #expect(Set(names) == ["clip (2).txt", "clip (3).txt"])
        #expect(try read(original) == "x")
    }

    @Test func derivedOutputSkipsDanglingSymlink() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "photo.txt")
        let collision = folder.appending(path: "photo_resized.txt")
        let missing = folder.appending(path: "missing.txt")
        let staged = folder.appending(path: "staged.txt")
        try write("original", to: original)
        try write("resized", to: staged)
        try FileManager.default.createSymbolicLink(at: collision, withDestinationURL: missing)

        let committed = try await FileCommitter().derive(
            StagedFile(url: staged, name: collision.lastPathComponent, check: .text(.utf8)),
            nextTo: original, expectedStamp: FileStamp(of: original))

        #expect(committed.output.lastPathComponent == "photo_resized (2).txt")
        #expect(try read(committed.output) == "resized")
        #expect(try read(original) == "original")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: collision.path) == missing.path)
    }

    @Test func derivedOutputRetriesAConcurrentCollision() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let original = folder.appending(path: "source.txt")
        let staged = folder.appending(path: "staged.txt")
        let collision = folder.appending(path: "result.txt")
        try write("original", to: original)
        try write("derived", to: staged)
        let presenter = CommitCollisionPresenter(source: staged, destination: collision)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        let committed = try await FileCommitter().derive(
            StagedFile(url: staged, name: collision.lastPathComponent, check: .text(.utf8)), nextTo: original)

        try #require(presenter.creation.withLock { $0 }).get()
        #expect(committed.output.lastPathComponent == "result (2).txt")
        #expect(try read(collision) == "other writer")
        #expect(try read(committed.output) == "derived")
        #expect(try read(original) == "original")
    }

    @Test func renameRetriesAConcurrentCollision() throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let original = folder.appending(path: "source.txt")
        let collision = folder.appending(path: "result.txt")
        try write("original", to: original)
        let presenter = CommitCollisionPresenter(source: original, destination: collision)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        let committed = try FileCommitter().rename(original, to: collision.lastPathComponent)

        try #require(presenter.creation.withLock { $0 }).get()
        #expect(committed.output.lastPathComponent == "result (2).txt")
        #expect(try read(collision) == "other writer")
        #expect(try read(committed.output) == "original")
        #expect(!FileManager.default.fileExists(atPath: original.path))
    }

    @Test func renamedReplacementRetriesAConcurrentCollision() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let original = folder.appending(path: "source.txt")
        let staged = folder.appending(path: "staged.txt")
        let collision = folder.appending(path: "result.txt")
        let clones = folder.appending(path: "clones")
        try FileManager.default.createDirectory(at: clones, withIntermediateDirectories: false)
        try write("original", to: original)
        try write("replacement", to: staged)
        let presenter = CommitCollisionPresenter(source: original, destination: collision)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        let replaced = try await FileCommitter().replace(
            original: original,
            with: StagedFile(url: staged, name: collision.lastPathComponent, check: .text(.utf8)),
            cloneDirectory: clones, expectedStamp: FileStamp(of: original))

        try #require(presenter.creation.withLock { $0 }).get()
        #expect(replaced.output.lastPathComponent == "result (2).txt")
        #expect(try read(collision) == "other writer")
        #expect(try read(replaced.output) == "replacement")
        #expect(try read(#require(replaced.trashed).url) == "original")
    }

    @Test func unverifiableOutputLeavesOriginalUntouched() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "photo.png")
        try write("not really a png", to: original)
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [original]) { context in
            let staged = try context.stagingURL(for: original, name: "photo.png")
            try write("garbage", to: staged)
            return .replace(original: original, output: StagedFile(url: staged, name: "photo.png", check: .image))
        }

        let outcome = await engine.run(Batch(operation: .imageResize, items: [workItem]), settings: Settings()) { _ in }

        guard case .failed(.encodeFailed) = try #require(outcome.outcomes.first) else {
            Issue.record("expected encode failure, got \(outcome.outcomes)")
            return
        }
        #expect(try read(original) == "not really a png")
        #expect(outcome.record == nil)
    }

    @Test func oneFailureDoesNotStopTheBatch() async throws {
        let folder = try TestVolume.makeFolder()
        let good = folder.appending(path: "good.txt")
        try write("1", to: good)
        let failing = WorkItem(inputs: [good]) { _ in throw EngineError.unsupportedCodec("WMV") }
        let engine = try ImageFixtures.engine()

        let outcome = await engine.run(
            Batch(operation: .textLineEndings, items: [failing, replacing(good, name: "good.txt", text: "2")]),
            settings: Settings()
        ) { _ in }

        #expect(outcome.outcomes.first == .failed(.unsupportedCodec("WMV")))
        #expect(try read(good) == "2")
    }

    @Test func cancellationRemovesStagingAndKeepsOriginals() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "long.txt")
        try write("keep", to: original)
        let engine = try ImageFixtures.engine()
        let stagingSeen = StagingProbe()
        let workItem = WorkItem(inputs: [original]) { context in
            let staged = try context.stagingURL(for: original, name: "long.txt")
            try write("partial", to: staged)
            await stagingSeen.record(staged)
            try await Task.sleep(for: .seconds(30))
            return .replace(original: original, output: StagedFile(url: staged, name: "long.txt", check: .text(.utf8)))
        }

        let task = Task {
            await engine.run(Batch(operation: .textLineEndings, items: [workItem]), settings: Settings()) { _ in }
        }
        while await stagingSeen.url == nil { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        let outcome = await task.value

        #expect(outcome.wasCancelled)
        #expect(try read(original) == "keep")
        let staged = try #require(await stagingSeen.url)
        #expect(!FileManager.default.fileExists(atPath: staged.deletingLastPathComponent().path))
    }

    @Test func replacePreservesDatesAndTags() async throws {
        let folder = try TestVolume.makeFolder()
        var original = folder.appending(path: "tagged.txt")
        try write("old", to: original)
        let created = Date(timeIntervalSince1970: 1_000_000_000)
        var values = URLResourceValues()
        values.creationDate = created
        values.contentModificationDate = created
        try original.setResourceValues(values)
        try (original as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
        let engine = try ImageFixtures.engine()

        _ = await engine.run(
            Batch(operation: .textLineEndings, items: [replacing(original, name: "tagged.txt", text: "new")]),
            settings: Settings()
        ) { _ in }

        original.removeAllCachedResourceValues()
        let result = try original.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .tagNamesKey])
        #expect(result.creationDate == created)
        #expect(result.contentModificationDate == created)
        #expect(result.tagNames == ["Red"])
    }

    @Test(arguments: [false, true])
    func sourceDerivedOutputPreservesFinderAttributes(sourceIsFolder: Bool) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let source = folder.appending(path: sourceIsFolder ? "archive" : "document.txt")
        if sourceIsFolder {
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        } else {
            try write("original", to: source)
        }
        let created = Date(timeIntervalSince1970: 1_000_000_000)
        let modified = Date(timeIntervalSince1970: 1_100_000_000)
        var values = URLResourceValues()
        values.creationDate = created
        values.contentModificationDate = modified
        var mutableSource = source
        try mutableSource.setResourceValues(values)
        try (source as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
        let commentName = "com.apple.metadata:kMDItemFinderComment"
        let comment = Data("source comment".utf8)
        let status = comment.withUnsafeBytes { bytes in
            setxattr(source.path, commentName, bytes.baseAddress, bytes.count, 0, 0)
        }
        guard status == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }

        let outputName = sourceIsFolder ? "extracted" : "converted.txt"
        let output = folder.appending(path: outputName)
        let workItem = WorkItem(inputs: [source]) { context in
            let staged = try context.stagingURL(for: source, name: outputName)
            if sourceIsFolder {
                try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: false)
                try write("derived", to: staged.appending(path: "contents.txt"))
            } else {
                try write("derived", to: staged)
            }
            return .derived(
                nextTo: source,
                outputs: [StagedFile(url: staged, name: outputName, check: sourceIsFolder ? .folder : .text(.utf8))])
        }
        let engine = try ImageFixtures.engine()
        let outcome = await engine.run(
            Batch(operation: sourceIsFolder ? .archiveExtract : .textConvert, items: [workItem]),
            settings: Settings()
        ) { _ in }

        #expect(outcome.outcomes == [.succeeded(outputs: [output], warnings: [])])
        let result = try output.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .tagNamesKey])
        #expect(result.creationDate == created)
        #expect(result.contentModificationDate == modified)
        #expect(result.tagNames == ["Red"])
        var copiedComment = Data(count: comment.count)
        let read = copiedComment.withUnsafeMutableBytes { bytes in
            getxattr(output.path, commentName, bytes.baseAddress, bytes.count, 0, 0)
        }
        #expect(read == comment.count)
        #expect(copiedComment == comment)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func sourceLessReportDoesNotInheritFinderTags() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let existing = folder.appending(path: "report.txt")
        try write("existing", to: existing)
        try (existing as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
        let engine = try ImageFixtures.engine()

        let outcome = await engine.saveReport("saved", to: existing, operation: .folderAnalyze)

        let saved = folder.appending(path: "report (2).txt")
        #expect(outcome.outcomes == [.succeeded(outputs: [saved], warnings: [])])
        #expect(try saved.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? [] == [])
        #expect(try read(existing) == "existing")
        #expect(try read(saved) == "saved")
    }

    @Test func renameAndUndo() async throws {
        let folder = try TestVolume.makeFolder()
        let first = folder.appending(path: "a.txt")
        let second = folder.appending(path: "b.txt")
        try write("a", to: first)
        try write("b", to: second)
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [first, second]) { _ in
            .rename([RenamePlan(url: first, newName: "b (2).txt"), RenamePlan(url: second, newName: "c.txt")])
        }

        let outcome = await engine.run(Batch(operation: .folderRename, items: [workItem]), settings: Settings()) { _ in
        }

        #expect(
            outcome.outcomes == [
                .succeeded(
                    outputs: [folder.appending(path: "b (2).txt"), folder.appending(path: "c.txt")], warnings: [])
            ])
        #expect(try read(folder.appending(path: "b (2).txt")) == "a")
        #expect(try read(folder.appending(path: "c.txt")) == "b")
        let record = try #require(outcome.record)
        #expect(try await engine.history.undo(record.id) == [.restored, .restored])
        #expect(try read(first) == "a")
        #expect(try read(second) == "b")
    }

    @Test func staleRenamePlanRefusesAnOccupiedName() async throws {
        let folder = try TestVolume.makeFolder()
        let first = folder.appending(path: "a.txt")
        let second = folder.appending(path: "b.txt")
        try write("a", to: first)
        try write("b", to: second)
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [first, second]) { _ in
            .rename([RenamePlan(url: first, newName: "b.txt"), RenamePlan(url: second, newName: "c.txt")])
        }

        let outcome = await engine.run(Batch(operation: .folderRename, items: [workItem]), settings: Settings()) { _ in
        }

        let occupiedError = EngineError.commitFailed("\(NSCocoaErrorDomain) \(CocoaError.fileWriteFileExists.rawValue)")
        #expect(outcome.outcomes == [.failed(occupiedError)])
        #expect(outcome.record == nil)
        #expect(try listing(folder) == ["a.txt", "b.txt"])
        #expect(try read(first) == "a")
        #expect(try read(second) == "b")
    }

    @Test func undoSkipsOutputsEditedAfterCommit() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "edit.txt")
        try write("old", to: original)
        let engine = try ImageFixtures.engine()
        let outcome = await engine.run(
            Batch(operation: .textLineEndings, items: [replacing(original, name: "edit.txt", text: "new")]),
            settings: Settings()
        ) { _ in }
        try write("edited by the user afterwards", to: original)

        let record = try #require(outcome.record)
        guard case .replaced(_, _, _, let stamp, _) = try #require(record.items.first) else {
            Issue.record("expected replaced record")
            return
        }
        #expect(try #require(stamp).size == Int64("new".utf8.count))
        #expect(try await engine.history.undo(record.id) == [.skipped(.undoOutputChanged, path: original.path)])
        #expect(try read(original) == "edited by the user afterwards")
    }

    @Test(arguments: ["source.txt", "result.txt", "SOURCE.txt"])
    func returnedCommitStampsPreserveThePreEditOutput(replacementName: String) async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "source.txt")
        try write("source", to: original)
        let committer = FileCommitter()
        let staged = folder.appending(path: "staged.txt")
        let cloneDirectory = folder.appending(path: "clones")
        try FileManager.default.createDirectory(at: cloneDirectory, withIntermediateDirectories: false)
        try write("replacement", to: staged)

        let replaced = try await committer.replace(
            original: original, with: StagedFile(url: staged, name: replacementName, check: .text(.utf8)),
            cloneDirectory: cloneDirectory, expectedStamp: FileStamp(of: original))
        let trashed = try #require(replaced.trashed)
        let replacementStamp = try #require(replaced.stamp)
        #expect(replacementStamp.matches(replaced.output.path))
        try write("edited replacement after commit", to: replaced.output)
        #expect(!replacementStamp.matches(replaced.output.path))
        #expect(
            await committer.undo(
                .replaced(
                    original: original.path, trashed: trashed.url.path, output: replaced.output.path,
                    stamp: replacementStamp, trashStamp: trashed.stamp))
                == .skipped(.undoOutputChanged, path: replaced.output.path))
        #expect(try read(replaced.output) == "edited replacement after commit")

        let derivedStage = folder.appending(path: "derived-stage.txt")
        try write("derived", to: derivedStage)
        let derived = try await committer.derive(
            StagedFile(url: derivedStage, name: "derived.txt", check: .text(.utf8)), nextTo: replaced.output)
        let derivedStamp = try #require(derived.stamp)
        #expect(derivedStamp.matches(derived.output.path))
        try write("edited derived after commit", to: derived.output)
        #expect(!derivedStamp.matches(derived.output.path))
        #expect(
            await committer.undo(
                .derived(output: derived.output.path, stamp: derivedStamp))
                == .skipped(.undoOutputChanged, path: derived.output.path))
        #expect(try read(derived.output) == "edited derived after commit")

        let renamed = try committer.rename(derived.output, to: "renamed.txt")
        let renameStamp = try #require(renamed.stamp)
        #expect(renameStamp.matchesIdentity(renamed.output.path))
        try write("edited rename after commit", to: renamed.output)
        #expect(!renameStamp.matches(renamed.output.path))
        #expect(
            await committer.undo(
                .renamed(from: derived.output.path, to: renamed.output.path, stamp: renameStamp))
                == .skipped(.undoOutputChanged, path: renamed.output.path))
        #expect(try read(renamed.output) == "edited rename after commit")
    }

    @Test func trashedItemsCanBeRestored() async throws {
        let folder = try TestVolume.makeFolder()
        let duplicate = folder.appending(path: "copy.txt")
        try write("dup", to: duplicate)
        let engine = try ImageFixtures.engine()
        let outcome = await engine.run(
            Batch(
                operation: .folderRemoveDuplicates,
                items: [WorkItem(inputs: [duplicate]) { _ in .trash([duplicate], permanently: false) }]),
            settings: Settings()
        ) { _ in }
        #expect(!FileManager.default.fileExists(atPath: duplicate.path))
        let record = try #require(outcome.record)
        #expect(try await engine.history.undo(record.id) == [.restored])
        #expect(try read(duplicate) == "dup")
    }

    @Test func historyKeepsTheLastHundredBatchesAcrossLaunches() async throws {
        let support = try TestTemporaryFolders.makeFolder()
        let store = HistoryStore(supportDirectory: support)
        for index in 0..<105 {
            try await store.record(
                [.renamed(from: "/a\(index)", to: "/b\(index)")], batch: UUID(), operation: .folderRename)
        }
        try await store.flush()
        let reloaded = HistoryStore(supportDirectory: support)
        let records = await reloaded.records
        #expect(records.count == 100)
        #expect(records.first?.items == [.renamed(from: "/a5", to: "/b5")])
        let mode = try FileManager.default.attributesOfItem(atPath: support.appending(path: "history.json").path)[
            .posixPermissions]
        #expect(mode as? Int == 0o600)
    }

    @Test func undoWorksAfterTheHistoryIsReloaded() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "reload.txt")
        try write("old", to: original)
        let support = FileManager.default.temporaryDirectory.appending(path: "MacEaseSupport-\(UUID().uuidString)")
        TestTemporaryFolders.register(support)
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await engine.run(
            Batch(operation: .textLineEndings, items: [replacing(original, name: "reload.txt", text: "new")]),
            settings: Settings()
        ) { _ in }
        let record = try #require(outcome.record)

        let relaunched = try JobEngine(supportDirectory: support, concurrency: 1)
        #expect(try await relaunched.history.undo(record.id) == [.restored])
        #expect(try read(original) == "old")
    }

    @Test func unreadableHistoryIsSetAsideNotFatal() async throws {
        let support = try TestTemporaryFolders.makeFolder()
        try write("{ not json", to: support.appending(path: "history.json"))
        let store = HistoryStore(supportDirectory: support)
        #expect(await store.records.isEmpty)
        let setAside = try #require(await store.setAsideFile)
        #expect(try read(setAside) == "{ not json")
    }

    @Test func caseOnlyRenameKeepsTheSameFile() async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "photo.JPG")
        try write("x", to: original)
        let engine = try ImageFixtures.engine()
        let workItem = WorkItem(inputs: [original]) { _ in .rename([RenamePlan(url: original, newName: "photo.jpg")]) }
        _ = await engine.run(Batch(operation: .folderRename, items: [workItem]), settings: Settings()) { _ in }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names == ["photo.jpg"])
    }

    @Test func compoundExtensionsGetNumberedBeforeTheSuffix() throws {
        let folder = try TestVolume.makeFolder()
        try write("x", to: folder.appending(path: "backup.tar.gz"))
        #expect(try AvailableName.url(for: "backup.tar.gz", in: folder).lastPathComponent == "backup (2).tar.gz")
    }

    @Test func dottedFolderCollisionsKeepTheWholeDirectoryName() async throws {
        let root = try TestTemporaryFolders.makeFolder()
        try makeTree(["trip.2026/keep": "original", "staged/photo": "new", "another/": ""], in: root)
        let staged = StagedFile(url: folderURL(root, "staged"), name: "trip.2026", check: .folder)
        let committer = FileCommitter()
        let created = try await committer.create([staged], in: root)
        #expect(created.map(\.output.lastPathComponent) == ["trip.2026 (2)"])
        let renamed = try committer.rename(folderURL(root, "another"), to: "trip.2026")
        #expect(renamed.output.lastPathComponent == "trip.2026 (3)")
        #expect(try read(root.appending(path: "trip.2026/keep")) == "original")
        #expect(try read(root.appending(path: "trip.2026 (2)/photo")) == "new")
        #expect(try AvailableName.url(for: "trip.2026", in: root).lastPathComponent == "trip (2).2026")
    }

    @Test func nameRetriesAdvanceAfterACollisionDisappears() throws {
        let folder = try TestVolume.makeFolder()
        let collision = folder.appending(path: "result.txt")
        var nextCandidate = 1
        #expect(try AvailableName.url(for: "result.txt", in: folder, nextCandidate: &nextCandidate) == collision)
        try write("other writer", to: collision)
        try FileManager.default.removeItem(at: collision)
        #expect(
            try AvailableName.url(for: "result.txt", in: folder, nextCandidate: &nextCandidate).lastPathComponent
                == "result (2).txt")
    }

    @Test func staleStagingCleanupOnlyTouchesStagingDirectories() throws {
        let support = try TestTemporaryFolders.makeFolder()
        let precious = try TestVolume.makeFolder()
        try write("keep", to: precious.appending(path: "file.txt"))
        let staging = StagingArea(supportDirectory: support)
        let stale = try staging.makeDirectory(for: precious.appending(path: "file.txt"))
        let registry = try JSONEncoder().encode([stale.path, precious.path])
        try registry.write(to: support.appending(path: "staging.json"))

        StagingArea(supportDirectory: support).removeStale()

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(try read(precious.appending(path: "file.txt")) == "keep")
    }
}

private actor CommitBarrier {
    private var arrival: CheckedContinuation<Void, Never>?

    func arrive() async {
        if let arrival {
            self.arrival = nil
            arrival.resume()
        } else {
            await withCheckedContinuation { arrival = $0 }
        }
    }
}

private actor StagingProbe {
    var url: URL?
    func record(_ url: URL) { self.url = url }
}

@Suite(TestTemporaryFolders()) struct LaneGateTests {
    @Test func zeroConcurrencyStartsTheFirstCPUJob() async throws {
        let folder = try TestVolume.makeFolder()
        let engine = try JobEngine(supportDirectory: folder, concurrency: 0)
        let destination = folder.appending(path: "result.txt")
        let saving = Task { await engine.saveReport("result", to: destination, operation: .audioTrim) }
        let deadline = Task {
            try await Task.sleep(for: .seconds(5))
            saving.cancel()
        }
        defer { deadline.cancel() }
        let outcome = await saving.value
        #expect(outcome.outcomes == [.succeeded(outputs: [destination], warnings: [])])
    }

    @Test func neverExceedsItsWidth() async throws {
        let gate = LaneGate(width: 3)
        let counter = ConcurrencyCounter()
        await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await gate.acquire()
                    await counter.enter()
                    try await Task.sleep(for: .milliseconds(5))
                    await counter.leave()
                    await gate.release()
                }
            }
        }
        #expect(await counter.peak == 3)
    }
}

private actor ConcurrencyCounter {
    private var current = 0
    private(set) var peak = 0
    func enter() {
        current += 1
        peak = max(peak, current)
    }
    func leave() { current -= 1 }
}
