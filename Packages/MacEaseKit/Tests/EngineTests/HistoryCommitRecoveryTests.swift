import Darwin
import Foundation
import MenuCatalog
import Synchronization
import Testing

@testable import Engine

private func makeEngineWithBlockedJournal() throws -> (JobEngine, URL, URL) {
    let support = FileManager.default.temporaryDirectory.appending(path: "MacEaseHistoryBarrier-\(UUID().uuidString)")
    TestTemporaryFolders.register(support)
    let engine = try JobEngine(supportDirectory: support, concurrency: 2)
    let journal = support.appending(path: "history.journal")
    try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
    return (engine, support, journal)
}

private func replacement(of original: URL, with text: String) -> WorkItem {
    WorkItem(inputs: [original]) { context in
        let staged = try context.stagingURL(for: original, name: original.lastPathComponent)
        try Data(text.utf8).write(to: staged)
        return .replace(
            original: original,
            output: StagedFile(url: staged, name: original.lastPathComponent, check: .text(.utf8)))
    }
}

private func contents(of url: URL) throws -> String {
    try String(contentsOf: url, encoding: .utf8)
}

@Suite(TestTemporaryFolders()) struct HistoryCommitRecoveryTests {
    func renameFixture() throws -> (JobEngine, HistoryJournal, Batch, URL) {
        let root = try TestTemporaryFolders.makeFolder().resolvingSymlinksInPath()
        try makeTree(["a.txt": "first", "b.txt": "second"], in: root)
        let inventory = try RenameInventory(scope: .contents(root), settings: FolderSettings())
        let changes = try inventory.preview(sequence: .init()).changes
        let request = OperationRequest(
            op: .folderRename, options: .sequentialRename(changes), inputs: changes.map(\.source))
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        return (
            engine, HistoryJournal(supportDirectory: support),
            OperationPlanner.batch(for: request, settings: Settings()), root
        )
    }

    private func normalRename(in root: URL) -> Batch {
        let source = root.appending(path: "a.txt")
        return Batch(
            operation: .folderRename,
            items: [
                WorkItem(inputs: [source]) { _ in .rename([RenamePlan(url: source, newName: "1.txt")]) }
            ])
    }

    func interruptRename(in root: URL, journal: HistoryJournal) throws -> SequentialRename {
        let source = root.appending(path: "a.txt")
        let move = SequentialRename(
            source: source, destinationName: "partial.txt",
            sourceStamp: try FileStamp(of: source, includingIdentity: true),
            parentIdentity: try OrganizationIdentity(of: root, directory: true))
        try journal.publishRenameIntent(RenameIntent(id: UUID(), groups: RenameGroup.partition([move])))
        try FileManager.default.moveItem(at: source, to: move.destination)
        return move
    }

    @Test(arguments: [false, true])
    func unreadableRenameIntentAllowsFlushAndRecoversWithoutRestart(malformed: Bool) async throws {
        let (_, journal, batch, root) = try renameFixture()
        let move = try interruptRename(in: root, journal: journal)
        let url = journal.renameIntentURL
        let original = try Data(contentsOf: url)
        let truncated = Data(original.dropLast())
        if malformed {
            try truncated.write(to: url)
        } else {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        }
        let engine = try JobEngine(supportDirectory: url.deletingLastPathComponent(), concurrency: 1)
        let blocked = await engine.run(batch, settings: Settings()) { _ in }
        #expect(blocked.outcomes == Array(repeating: .failed(.renameRecoveryRequired), count: 2))
        #expect(!blocked.historyFailed)
        #expect(blocked.record == nil)
        try await engine.history.flush()
        #expect(try listing(root) == ["b.txt", "partial.txt"])
        #expect(move.sourceStamp.matchesIdentity(move.destination.path))
        if malformed {
            #expect(try Data(contentsOf: url) == truncated)
            try original.write(to: url)
        } else {
            #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            #expect(try Data(contentsOf: url) == original)
        }
        let retried = await engine.run(batch, settings: Settings()) { _ in }
        #expect(retried.record?.items.count == 2)
        #expect(try listing(root) == ["1.txt", "2.txt"])
        #expect(move.sourceStamp.matchesIdentity(root.appending(path: "1.txt").path))
        #expect(try journal.loadRenameIntent() == nil)
    }

    @Test func checksumAndSkipFinishWhileAnotherCommitHoldsTheGate() async throws {
        let (engine, _, _, root) = try renameFixture()
        let file = root.appending(path: "hello.txt")
        try Data("hello".utf8).write(to: file)
        let request = OperationRequest(op: .anyChecksum, options: .checksum(.sha256), inputs: [file])
        let checksum = OperationPlanner.batch(for: request, settings: Settings())
        let batch = Batch(
            operation: checksum.operation,
            items: checksum.items + [WorkItem(inputs: []) { _ in .skipped(.alreadyDone) }])
        try await engine.history.commitGate.acquire()
        let running = Task { await engine.run(batch, settings: Settings()) { _ in } }
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            running.cancel()
        }
        let result = await running.value
        timeout.cancel()
        await engine.history.commitGate.release()

        #expect(result.outcomes == [.succeeded(outputs: [], warnings: []), .skipped(.alreadyDone)])
        #expect(result.clipboardText == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824  hello.txt")
        #expect(result.record == nil)
    }

    @Test func readOnlyJobsNeitherRequireNorRetryRenameRecovery() async throws {
        let (_, journal, _, root) = try renameFixture()
        let move = try interruptRename(in: root, journal: journal)
        try Data("foreign".utf8).write(to: move.source, options: .withoutOverwriting)
        let engine = try JobEngine(supportDirectory: journal.snapshotURL.deletingLastPathComponent(), concurrency: 1)
        let pending = try Data(contentsOf: journal.renameIntentURL)
        let file = root.appending(path: "hello.txt")
        try Data("hello".utf8).write(to: file)
        let request = OperationRequest(op: .anyChecksum, options: .checksum(.sha256), inputs: [file])
        let checksum = OperationPlanner.batch(for: request, settings: Settings())
        let batch = Batch(
            operation: checksum.operation,
            items: checksum.items + [
                WorkItem(inputs: []) { _ in .text("tree", .clipboard) },
                WorkItem(inputs: []) { _ in .skipped(.alreadyDone) },
            ])
        for resolved in [false, true] {
            if resolved { try FileManager.default.removeItem(at: move.source) }
            let result = await engine.run(batch, settings: Settings()) { _ in }
            #expect(
                result.outcomes == [
                    .succeeded(outputs: [], warnings: []), .succeeded(outputs: [], warnings: []),
                    .skipped(.alreadyDone),
                ])
            #expect(
                result.clipboardText
                    == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824  hello.txt\ntree")
            #expect(!result.historyFailed)
            #expect(try Data(contentsOf: journal.renameIntentURL) == pending)
            #expect(move.sourceStamp.matchesIdentity(move.destination.path))
        }
        try await engine.history.checkAcceptingCommits()
        #expect(move.sourceStamp.matchesIdentity(move.source.path))
        #expect(try journal.loadRenameIntent() == nil)
    }

    @Test func launchCompactsDeltasWithoutConsumingAnUnresolvedRename() async throws {
        let (engine, journal, batch, root) = try renameFixture()
        let completed = await engine.run(batch, settings: Settings()) { _ in }
        let saved = try #require(completed.record)
        let id = UUID()
        let entries: [CommitRecord] = [
            .removed(original: "/first", trashed: "/trash/first"),
            .removed(original: "/second", trashed: "/trash/second"),
        ]
        for entry in entries {
            try await engine.history.record([entry], batch: id, operation: .folderRemoveDuplicates)
        }
        #expect(try !Data(contentsOf: journal.journalURL).isEmpty)
        try makeTree(["a.txt": "another file"], in: root)
        let move = try interruptRename(in: root, journal: journal)
        try Data("foreign".utf8).write(to: move.source, options: .withoutOverwriting)
        let intent = try Data(contentsOf: journal.renameIntentURL)
        let reopened = HistoryStore(supportDirectory: journal.snapshotURL.deletingLastPathComponent())
        await #expect(throws: EngineError.renameRecoveryRequired) { try await reopened.checkAcceptingCommits() }
        let blocked = try await reopened.undo(saved.id)
        #expect(blocked == saved.outputPaths.reversed().map { .failed(.renameRecoveryRequired, path: $0) })
        #expect(await reopened.records.first == saved)
        try await reopened.prepareForTermination()
        let snapshot = try JSONDecoder().decode(HistorySnapshot.self, from: Data(contentsOf: journal.snapshotURL))
        #expect(snapshot.sequence == 2)
        #expect(snapshot.batches.map(\.id) == [saved.id, id])
        #expect(snapshot.batches.first == saved)
        #expect(snapshot.batches.last?.items == entries)
        #expect(try Data(contentsOf: journal.journalURL).isEmpty)
        #expect(try Data(contentsOf: journal.renameIntentURL) == intent)
        #expect(try contents(of: move.source) == "foreign")
        #expect(move.sourceStamp.matchesIdentity(move.destination.path))
    }

    @Test func plannedExtractionIDsMatchDurableSessionsAndSurviveResume() async throws {
        let root = try TestVolume.makeFolder().resolvingSymlinksInPath()
        let fixtures = ArchiveExtractionRoutingTests()
        let archives = try ["first", "second"].map {
            try fixtures.fixture(in: root.appending(path: $0), encoding: "utf8")
        }
        let support = root.appending(path: "support")
        let store = HatchExtractionStore(supportDirectory: support, executableURL: fixtures.executable)
        let engine = try JobEngine(supportDirectory: support, concurrency: 2, hatchExtractions: store)
        let request = OperationRequest(
            op: .archiveHatchExtract, options: .archive(.hatchExtract(password: nil)), inputs: archives)
        let batch = OperationPlanner.batch(for: request, settings: Settings())
        let ids = batch.items.compactMap(\.extractionSessionID)
        try #require(Set(ids).count == 2)
        #expect(try store.sessions().isEmpty)
        let result = await engine.run(batch, settings: Settings()) { _ in }
        #expect(result.record?.items.count == 2)
        let sessions = try store.sessions()
        #expect(sessions.count == 2)
        for (archive, id) in zip(archives, ids) {
            #expect(sessions.first { $0.input.path == archive.path }?.id == id)
            let resume = OperationRequest(
                op: .archiveHatchExtract, options: .archive(.hatchExtract(password: nil, sessionID: id)),
                inputs: [archive])
            let resumed = OperationPlanner.batch(for: resume, settings: Settings())
            #expect(resumed.items.first?.extractionSessionID == id)
        }
    }

    @Test func failedIntentPublicationStopsBeforeRenaming() async throws {
        let (engine, journal, batch, root) = try renameFixture()
        try FileManager.default.createDirectory(at: journal.renameIntentURL, withIntermediateDirectories: false)
        let outcome = await engine.run(batch, settings: Settings()) { _ in }
        #expect(outcome.outcomes == Array(repeating: .failed(.historyPersistenceFailed), count: 2))
        #expect(outcome.record == nil)
        #expect(try listing(root) == ["a.txt", "b.txt"])
        #expect(try contents(of: root.appending(path: "a.txt")) == "first")
        #expect(try contents(of: root.appending(path: "b.txt")) == "second")
        try FileManager.default.removeItem(at: journal.renameIntentURL)
        let retried = await engine.run(batch, settings: Settings()) { _ in }
        #expect(retried.record?.items.count == 2)
        #expect(try listing(root) == ["1.txt", "2.txt"])
    }

    @Test func failedIntentSyncCannotRollBackALaterNormalRename() async throws {
        let (_, journal, batch, root) = try renameFixture()
        let support = journal.snapshotURL.deletingLastPathComponent()
        let failSync = Mutex(true)
        let failing = HistoryJournal(supportDirectory: support) { descriptor in
            fsync(failSync.withLock { $0 } ? -1 : descriptor)
        }
        let engine = JobEngine(history: HistoryStore(journal: failing), concurrency: 1)
        let failed = await engine.run(batch, settings: Settings()) { _ in }
        #expect(failed.outcomes == Array(repeating: .failed(.historyPersistenceFailed), count: 2))
        let pending = try #require(try journal.loadRenameIntent())
        let source = root.appending(path: "a.txt")
        let move = try #require(pending.groups.flatMap(\.moves).first { $0.source == source })
        try #require(move.destinationName == "1.txt")
        #expect(move.sourceStamp.matchesIdentity(source.path))
        failSync.withLock { $0 = false }
        let completed = await engine.run(normalRename(in: root), settings: Settings()) { _ in }
        #expect(completed.outcomes == [.succeeded(outputs: [move.destination], warnings: [])])
        #expect(!completed.historyFailed)
        #expect(try journal.loadRenameIntent() == nil)
        let reopened = HistoryStore(supportDirectory: support)
        #expect(await reopened.records.first?.id == completed.batchID)
        #expect(try listing(root) == ["1.txt", "b.txt"])
        #expect(move.sourceStamp.matchesIdentity(move.destination.path))
    }

    @Test func failedPersistenceRetryLeavesUndoAvailable() async throws {
        let (engine, journal, batch, root) = try renameFixture()
        try FileManager.default.createDirectory(at: journal.snapshotURL, withIntermediateDirectories: false)
        let completed = await engine.run(batch, settings: Settings()) { _ in }
        let original = try #require(completed.record)
        try #require(completed.historyFailed)
        await #expect(throws: EngineError.historyPersistenceFailed) { try await engine.undo(original.id) }
        #expect(await engine.history.records == [original])
        #expect(try listing(root) == ["1.txt", "2.txt"])
        try FileManager.default.removeItem(at: journal.snapshotURL)
        #expect(try await engine.undo(original.id) == [.restored, .restored])
        #expect(try listing(root) == ["a.txt", "b.txt"])
    }

    @Test(arguments: [false, true])
    func failedSaveAfterRestoreOnlyRetriesPersistence(grouped: Bool) async throws {
        let (engine, journal, sequence, root) = try renameFixture()
        let batch = grouped ? sequence : normalRename(in: root)
        let completed = await engine.run(batch, settings: Settings()) { _ in }
        let original = try #require(completed.record)
        let expected = Array(repeating: UndoOutcome.restored, count: grouped ? 2 : 1)
        try FileManager.default.removeItem(at: journal.snapshotURL)
        try FileManager.default.createDirectory(at: journal.snapshotURL, withIntermediateDirectories: false)
        await #expect(throws: UndoFailure.historySaveFailedAfterRestore(outcomes: expected)) {
            try await engine.undo(original.id)
        }
        let consumed = try #require(await engine.history.records.first)
        #expect(consumed.undone && consumed.items.isEmpty)
        #expect(try contents(of: root.appending(path: "a.txt")) == "first")
        #expect(try contents(of: root.appending(path: "b.txt")) == "second")
        #expect((try journal.loadRenameIntent() != nil) == grouped)
        try FileManager.default.removeItem(at: journal.snapshotURL)
        try await engine.history.flush()
        #expect(try await engine.undo(original.id).isEmpty)
        #expect(try journal.loadRenameIntent() == nil)
        let reopened = HistoryStore(supportDirectory: journal.snapshotURL.deletingLastPathComponent())
        #expect(await reopened.records == [consumed])
        #expect(try await reopened.undo(original.id).isEmpty)
        #expect(try listing(root) == ["a.txt", "b.txt"])
    }

    @Test(arguments: [false, true])
    func committedRenamesSurviveSnapshotFailure(repairBeforeFlush: Bool) async throws {
        let (engine, journal, batch, root) = try renameFixture()
        try FileManager.default.createDirectory(at: journal.snapshotURL, withIntermediateDirectories: false)
        let outcome = await engine.run(batch, settings: Settings()) { progress in
            if repairBeforeFlush, progress.completedItems == 1 {
                #expect(throws: Never.self) { try FileManager.default.removeItem(at: journal.snapshotURL) }
            }
        }
        let destinations = ["1.txt", "2.txt"].map { root.appending(path: $0) }
        #expect(outcome.outcomes == destinations.map { .succeeded(outputs: [$0], warnings: []) })
        #expect(outcome.record?.outputPaths == destinations.map(\.path))
        #expect(try contents(of: destinations[0]) == "first")
        #expect(try contents(of: destinations[1]) == "second")
        #expect(outcome.historyFailed == !repairBeforeFlush)
        if repairBeforeFlush {
            #expect(outcome.historyError == nil)
        } else {
            #expect(outcome.historyError == .historyPersistenceFailed)
            #expect(try journal.loadRenameIntent() != nil)
            try FileManager.default.removeItem(at: journal.snapshotURL)
            try await engine.history.flush()
        }
        #expect(try journal.loadRenameIntent() == nil)
        let reopened = HistoryStore(supportDirectory: journal.snapshotURL.deletingLastPathComponent())
        #expect(try await reopened.undo(batch.id) == [.restored, .restored])
        #expect(try listing(root) == ["a.txt", "b.txt"])
    }

    @Test func journalPermissionFailureBlocksLaterCommitsUntilRetry() async throws {
        let seed: UInt64 = 2004
        var random = SeededRandom(seed: seed)
        for index in 0..<6 {
            let label: Comment = "seed \(seed) case \(index)"
            let folder = try TestVolume.makeFolder()
            let support = folder.appending(path: "support")
            let engine = try JobEngine(supportDirectory: support, concurrency: 1)
            let source = folder.appending(path: "note-\(random.next()).txt")
            let original = String(random.next())
            let first = String(random.next())
            let second = String(random.next())
            try Data(original.utf8).write(to: source)
            let journal = support.appending(path: "history.journal")
            try Data().write(to: journal)
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: journal.path)
            let batch = Batch(operation: .textLineEndings, items: [replacement(of: source, with: first)])
            let failed = await engine.run(batch, settings: Settings()) { _ in }
            #expect(failed.historyFailed, label)
            let afterFailure = try contents(of: source)
            #expect(afterFailure == first || afterFailure == original, label)
            let next = Batch(operation: .textLineEndings, items: [replacement(of: source, with: second)])
            let blocked = await engine.run(next, settings: Settings()) { _ in }
            #expect(blocked.historyFailed, label)
            #expect(try contents(of: source) == afterFailure, label)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: journal.path)
            let retry = await engine.run(next, settings: Settings()) { _ in }
            #expect(!retry.historyFailed, label)
            #expect(try contents(of: source) == second, label)
            #expect(try await engine.undo(retry.batchID) == [.restored], label)
            #expect(try contents(of: source) == afterFailure, label)
        }
    }

    @Test func failedReplaceRecordBlocksTheNextReplaceUntilPreflightRetrySucceeds() async throws {
        let folder = try TestVolume.makeFolder()
        let first = folder.appending(path: "first.txt")
        let second = folder.appending(path: "second.txt")
        try Data("first original".utf8).write(to: first)
        try Data("second original".utf8).write(to: second)
        let support = folder.appending(path: "support")
        let engine = try JobEngine(supportDirectory: support, concurrency: 2)
        let journal = support.appending(path: "history.journal")
        let (firstCompleted, continuation) = AsyncStream<Void>.makeStream()
        let orderedSecond = WorkItem(inputs: [second]) { context in
            for await _ in firstCompleted { break }
            let staged = try context.stagingURL(for: second, name: second.lastPathComponent)
            try Data("second replacement".utf8).write(to: staged)
            return .replace(
                original: second,
                output: StagedFile(url: staged, name: second.lastPathComponent, check: .text(.utf8)))
        }
        let batch = Batch(
            operation: .textLineEndings,
            items: [
                WorkItem(inputs: [first]) { context in
                    let staged = try context.stagingURL(for: first, name: first.lastPathComponent)
                    try Data("first replacement".utf8).write(to: staged)
                    try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
                    return .replace(
                        original: first,
                        output: StagedFile(url: staged, name: first.lastPathComponent, check: .text(.utf8)))
                }, orderedSecond,
            ])

        let failed = await engine.run(batch, settings: Settings()) { progress in
            if progress.completedItems == 1 {
                continuation.yield(())
                continuation.finish()
            }
        }

        #expect(failed.historyFailed)
        #expect(
            failed.outcomes == [
                .succeeded(outputs: [first], warnings: []),
                .failed(.historyPersistenceFailed),
            ])
        #expect(try contents(of: first) == "first replacement")
        #expect(try contents(of: second) == "second original")
        let pendingRecord = try #require(failed.record)
        #expect(pendingRecord.items.count == 1)
        guard case .replaced(let originalPath, let trashPath, _, _, _) = try #require(pendingRecord.items.first)
        else {
            Issue.record("expected first replacement record")
            return
        }
        #expect(originalPath == first.path)
        #expect(try contents(of: URL(fileURLWithPath: trashPath)) == "first original")

        try FileManager.default.removeItem(at: journal)
        let retried = await engine.run(
            Batch(operation: .textLineEndings, items: [replacement(of: second, with: "second replacement")]),
            settings: Settings()
        ) { _ in }

        #expect(!retried.historyFailed)
        #expect(retried.outcomes == [.succeeded(outputs: [second], warnings: [])])
        #expect(try contents(of: second) == "second replacement")
        let reloaded = try JobEngine(supportDirectory: support, concurrency: 1)
        let records = await reloaded.history.records
        #expect(records.map(\.id) == [batch.id, retried.batchID])
        #expect(records.map(\.items.count) == [1, 1])
        #expect(
            records.flatMap(\.items).compactMap { record in
                if case .replaced(let original, _, _, _, _) = record { return original }
                return nil
            } == [first.path, second.path])
    }

    @Test func failedHistoryBlocksRenameTrashPermanentRemovalAndDerivedOutput() async throws {
        let folder = try TestVolume.makeFolder()
        let seed = folder.appending(path: "seed.txt")
        let renamed = folder.appending(path: "rename.txt")
        let trashed = folder.appending(path: "trash.txt")
        let permanentlyRemoved = folder.appending(path: "permanent.txt")
        let source = folder.appending(path: "source.txt")
        for url in [seed, renamed, trashed, permanentlyRemoved, source] {
            try Data(url.lastPathComponent.utf8).write(to: url)
        }
        let (engine, _, _) = try makeEngineWithBlockedJournal()
        let failed = await engine.run(
            Batch(operation: .textLineEndings, items: [replacement(of: seed, with: "changed")]),
            settings: Settings()
        ) { _ in }
        #expect(failed.historyFailed)

        let rename = await engine.run(
            Batch(
                operation: .folderRename,
                items: [
                    WorkItem(inputs: [renamed]) { _ in
                        .rename([RenamePlan(url: renamed, newName: "after.txt")])
                    }
                ]), settings: Settings()
        ) { _ in }
        #expect(rename.outcomes == [.failed(.historyPersistenceFailed)])
        #expect(try contents(of: renamed) == "rename.txt")
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "after.txt").path))

        let trash = await engine.run(
            Batch(
                operation: .folderRemoveDuplicates,
                items: [
                    WorkItem(inputs: [trashed]) { _ in .trash([trashed], permanently: false) }
                ]), settings: Settings()
        ) { _ in }
        #expect(trash.outcomes == [.failed(.historyPersistenceFailed)])
        #expect(try contents(of: trashed) == "trash.txt")

        let permanent = await engine.run(
            Batch(
                operation: .folderRemoveDuplicates,
                items: [
                    WorkItem(inputs: [permanentlyRemoved]) { _ in .trash([permanentlyRemoved], permanently: true) }
                ]), settings: Settings()
        ) { _ in }
        #expect(permanent.outcomes == [.failed(.historyPersistenceFailed)])
        #expect(try contents(of: permanentlyRemoved) == "permanent.txt")

        let derivedName = "source_derived.txt"
        let derived = await engine.run(
            Batch(
                operation: .textConvert,
                items: [
                    WorkItem(inputs: [source]) { context in
                        let staged = try context.stagingURL(for: source, name: derivedName)
                        try Data("derived".utf8).write(to: staged)
                        return .derived(
                            nextTo: source,
                            outputs: [StagedFile(url: staged, name: derivedName, check: .text(.utf8))])
                    }
                ]), settings: Settings()
        ) { _ in }
        #expect(derived.outcomes == [.failed(.historyPersistenceFailed)])
        #expect(try contents(of: source) == "source.txt")
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: derivedName).path))
        #expect(await engine.history.records.count == 1)
    }

    @Test func failedFirstTrashRecordStopsTheSameWorkItemBeforeItsSecondRemoval() async throws {
        let folder = try TestVolume.makeFolder()
        let first = folder.appending(path: "first.txt")
        let second = folder.appending(path: "second.txt")
        try Data("first original".utf8).write(to: first)
        try Data("second original".utf8).write(to: second)
        let (engine, support, journal) = try makeEngineWithBlockedJournal()
        let batch = Batch(
            operation: .folderRemoveDuplicates,
            items: [
                WorkItem(inputs: [first, second]) { _ in .trash([first, second], permanently: false) }
            ])

        let outcome = await engine.run(batch, settings: Settings()) { _ in }

        #expect(outcome.historyFailed)
        #expect(outcome.outcomes == [.failed(.historyPersistenceFailed)])
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(try contents(of: second) == "second original")
        let record = try #require(outcome.record)
        #expect(record.items.count == 1)
        guard case .removed(let originalPath, let trashPath, _) = try #require(record.items.first) else {
            Issue.record("expected first removal record")
            return
        }
        #expect(originalPath == first.path)
        #expect(try contents(of: URL(fileURLWithPath: trashPath)) == "first original")

        try FileManager.default.removeItem(at: journal)
        let resumed = await engine.run(
            Batch(
                operation: .folderRemoveDuplicates,
                items: [
                    WorkItem(inputs: [second]) { _ in .trash([second], permanently: false) }
                ]), settings: Settings()
        ) { _ in }
        #expect(resumed.outcomes == [.succeeded(outputs: [], warnings: [])])
        #expect(!resumed.historyFailed)
        let reloaded = try JobEngine(supportDirectory: support, concurrency: 1)
        let records = await reloaded.history.records
        #expect(records.map(\.id) == [batch.id, resumed.batchID])
        #expect(records.map(\.items.count) == [1, 1])
        #expect(
            records.flatMap(\.items).compactMap { entry in
                if case .removed(let original, _, _) = entry { return original }
                return nil
            } == [first.path, second.path])
    }

    @Test func failedHistoryStillAllowsTextResultsAndSkips() async throws {
        let (engine, _, _) = try makeEngineWithBlockedJournal()
        await #expect(throws: (any Error).self) {
            try await engine.history.record(
                [.removed(original: "/original", trashed: "/trash")],
                batch: UUID(), operation: .folderRemoveDuplicates)
        }
        let outcome = await engine.run(
            Batch(
                operation: .textConvert,
                items: [
                    WorkItem(inputs: []) { _ in .text("clipboard result", .clipboard) },
                    WorkItem(inputs: []) { _ in .text("report result", .report) },
                    WorkItem(inputs: []) { _ in .skipped(.alreadyDone) },
                ]), settings: Settings()
        ) { _ in }
        #expect(outcome.historyFailed)
        #expect(
            outcome.outcomes == [
                .succeeded(outputs: [], warnings: []), .succeeded(outputs: [], warnings: []), .skipped(.alreadyDone),
            ])
        #expect(outcome.clipboardText == "clipboard result")
        #expect(outcome.reportText == "report result")
    }
}
