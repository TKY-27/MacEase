import Foundation
import MenuCatalog
import Synchronization
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct CommitCancellationTests {
    @Test(arguments: [true, false])
    func interruptedTransformsRemoveStaging(derive: Bool) async throws {
        let root = try TestVolume.makeFolder()
        let support = root.appending(path: "support")
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let before = Data("original".utf8)
        let after = Data("transformed".utf8)
        let source = root.appending(path: "résumé.txt")
        try before.write(to: source)
        let pending = Mutex<Task<BatchOutcome, Never>?>(nil)
        let presenter = CommitCancellationPresenter(url: source) { pending.withLock { $0?.cancel() } }
        let ready = AsyncStream<Void>.makeStream()
        let work = WorkItem(inputs: [source]) { context in
            let url = try context.stagingURL(for: source, name: "result.txt")
            try after.write(to: url)
            NSFileCoordinator.addFilePresenter(presenter)
            let staged = StagedFile(
                url: url, name: derive ? "result.txt" : source.lastPathComponent, check: .text(.utf8))
            return derive ? .derived(nextTo: source, outputs: [staged]) : .replace(original: source, output: staged)
        }
        let batch = Batch(operation: .textEncoding, items: [work])
        let running = Task {
            for await _ in ready.stream { break }
            var settings = Settings()
            settings.outputMode = derive ? .newFile : .replace
            return await engine.run(batch, settings: settings) { _ in }
        }
        pending.withLock { $0 = running }
        ready.continuation.yield(())
        ready.continuation.finish()
        let outcome = await running.value
        NSFileCoordinator.removeFilePresenter(presenter)
        #expect(presenter.relinquished.withLock { $0 } && outcome.wasCancelled)
        #expect(outcome.record == nil)
        #expect(try Data(contentsOf: source) == before)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "result.txt").path))
        let registry = try Data(contentsOf: support.appending(path: "staging.json"))
        #expect(try JSONDecoder().decode([String].self, from: registry).isEmpty)
    }

    @Test func generatedLegacyMoveUndosKeepSourcesAndRespectChangedCopies() async throws {
        let seed: UInt64 = 2005
        var random = SeededRandom(seed: seed)
        let destination = try TestVolume.makeFolder()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
        let store = HistoryStore(supportDirectory: destination)
        for index in 0..<12 {
            let label: Comment = "seed \(seed) case \(index)"
            let name = "original-\(random.next()).txt"
            let source = root.appending(path: name)
            let copy = destination.appending(path: name)
            let bytes = Data(
                (0..<Int.random(in: 0...2048, using: &random)).map { _ in UInt8(truncatingIfNeeded: random.next()) })
            try bytes.write(to: source)
            try FileManager.default.copyItem(at: source, to: copy)
            let id = UUID()
            try await store.record(
                [.derived(output: copy.path, stamp: FileStamp(of: copy))], batch: id, operation: .textEncoding)
            if index.isMultiple(of: 2) {
                let changed = bytes + [0]
                try changed.write(to: copy)
                #expect(try await store.undo(id) == [.skipped(.undoOutputChanged, path: copy.path)], label)
                #expect(try Data(contentsOf: copy) == changed, label)
            } else {
                #expect(try await store.undo(id) == [.restored], label)
                #expect(!FileManager.default.fileExists(atPath: copy.path), label)
            }
            #expect(try Data(contentsOf: source) == bytes, label)
        }
    }

    @Test func generatedRenameCancellationKeepsExactlyTheCommittedPrefix() async throws {
        let seed: UInt64 = 2001
        var random = SeededRandom(seed: seed)
        for index in 0..<12 {
            let label: Comment = "seed \(seed) case \(index)"
            let root = try TestVolume.makeFolder()
            let count = Int.random(in: 2...6, using: &random)
            let cut = index % count
            let urls = (0..<count).map { root.appending(path: "\($0)-文.\(random.next()).txt") }
            let bodies = urls.map { _ in Data(String(random.next()).utf8) }
            for (url, bytes) in zip(urls, bodies) { try bytes.write(to: url) }
            let plans = urls.map { RenamePlan(url: $0, newName: "new-" + $0.lastPathComponent) }
            let engine = try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 1)
            let batch = Batch(operation: .folderRename, items: [WorkItem(inputs: urls) { _ in .rename(plans) }])
            let pending = Mutex<Task<BatchOutcome, Never>?>(nil)
            let presenter = CommitCancellationPresenter(url: urls[cut]) { pending.withLock { $0?.cancel() } }
            let ready = AsyncStream<Void>.makeStream()
            NSFileCoordinator.addFilePresenter(presenter)
            let running = Task {
                for await _ in ready.stream { break }
                return await engine.run(batch, settings: Settings()) { _ in }
            }
            pending.withLock { $0 = running }
            ready.continuation.yield(())
            ready.continuation.finish()
            let outcome = await running.value
            NSFileCoordinator.removeFilePresenter(presenter)
            #expect(outcome.wasCancelled && presenter.relinquished.withLock { $0 }, label)
            #expect((outcome.record?.items.count ?? 0) == cut, label)
            for (position, url) in urls.enumerated() {
                let renamed = root.appending(path: plans[position].newName)
                let (present, absent) = position < cut ? (renamed, url) : (url, renamed)
                #expect(try Data(contentsOf: present) == bodies[position], label)
                #expect(!FileManager.default.fileExists(atPath: absent.path), label)
            }
            if cut > 0 {
                #expect(try await engine.undo(batch.id) == Array(repeating: .restored, count: cut), label)
                for (url, bytes) in zip(urls, bodies) { #expect(try Data(contentsOf: url) == bytes, label) }
            }
        }
    }

    @Test func cancelledBatchRetainsEarlierRenameHistory() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseRename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
        try makeTree(["first.txt": "first", "second.txt": "second", "third.txt": "third"], in: root)
        let names = ["first", "second", "third"]
        let urls = names.map { root.appending(path: "\($0).txt") }
        let workItem = WorkItem(inputs: urls) { _ in
            .rename(zip(urls, names).map { RenamePlan(url: $0, newName: "\($1)-renamed.txt") })
        }
        let batch = Batch(operation: .folderRename, items: [workItem])
        let engine = try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 1)
        let pending = Mutex<Task<BatchOutcome, Never>?>(nil)
        let presenter = CommitCancellationPresenter(url: root.appending(path: "second.txt")) {
            pending.withLock { $0?.cancel() }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let ready = AsyncStream<Void>.makeStream()
        let running = Task {
            for await _ in ready.stream { break }
            return await engine.run(batch, settings: Settings()) { _ in }
        }
        pending.withLock { $0 = running }
        ready.continuation.yield(())
        ready.continuation.finish()

        let outcome = await running.value
        #expect(outcome.wasCancelled)
        #expect(try String(contentsOf: root.appending(path: "first-renamed.txt"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: root.appending(path: "second.txt"), encoding: .utf8) == "second")
        #expect(try String(contentsOf: root.appending(path: "third.txt"), encoding: .utf8) == "third")
        let record = try #require(outcome.record)
        #expect(record.items.count == 1)
        #expect(record.outputPaths == [root.appending(path: "first-renamed.txt").path])
    }

    @Test func cancellationDuringCoordinationKeepsOriginalName() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseRename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
        let original = root.appending(path: "original.txt")
        try Data("keep".utf8).write(to: original)
        let pending = Mutex<Task<FileCommitter.Committed, any Error>?>(nil)
        let presenter = CommitCancellationPresenter(url: original) {
            pending.withLock { $0?.cancel() }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let ready = AsyncStream<Void>.makeStream()
        let renaming = Task.detached {
            for await _ in ready.stream { break }
            return try FileCommitter().rename(original, to: "renamed.txt")
        }
        pending.withLock { $0 = renaming }
        ready.continuation.yield(())
        ready.continuation.finish()

        await #expect(throws: CancellationError.self) { try await renaming.value }
        #expect(presenter.relinquished.withLock { $0 })
        #expect(try String(contentsOf: original, encoding: .utf8) == "keep")
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "renamed.txt").path))
    }

    @Test(arguments: [false, true])
    func cancellationDuringDerivedCoordinationKeepsStagedOutput(checksSource: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseDerive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
        let original = root.appending(path: "original.txt")
        let staging = root.appending(path: "staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        let staged = staging.appending(path: "derived.txt")
        try Data("original".utf8).write(to: original)
        try Data("derived".utf8).write(to: staged)
        let expectedStamp = checksSource ? try FileStamp(of: original) : nil
        let pending = Mutex<Task<FileCommitter.Committed, any Error>?>(nil)
        let presenter = CommitCancellationPresenter(url: checksSource ? original : staged) {
            pending.withLock { $0?.cancel() }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let ready = AsyncStream<Void>.makeStream()
        let deriving = Task.detached {
            for await _ in ready.stream { break }
            return try await FileCommitter().derive(
                StagedFile(url: staged, name: "derived.txt", check: .text(.utf8)), nextTo: original,
                expectedStamp: expectedStamp)
        }
        pending.withLock { $0 = deriving }
        ready.continuation.yield(())
        ready.continuation.finish()

        await #expect(throws: CancellationError.self) { try await deriving.value }
        #expect(presenter.relinquished.withLock { $0 })
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        #expect(try String(contentsOf: staged, encoding: .utf8) == "derived")
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "derived.txt").path))
    }

    @Test func cancellationDuringGroupedCoordinationKeepsStagedOutput() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseGroupedCancel-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
        let original = root.appending(path: "original.txt")
        let staged = root.appending(path: "staged.txt")
        let destination = root.appending(path: "combined.txt")
        try Data("original".utf8).write(to: original)
        try Data("combined".utf8).write(to: staged)
        let stamp = try FileStamp(of: original, includingIdentity: true)
        let pending = Mutex<Task<FileCommitter.Committed, any Error>?>(nil)
        let presenter = CommitCancellationPresenter(url: original) { pending.withLock { $0?.cancel() } }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let ready = AsyncStream<Void>.makeStream()
        let deriving = Task.detached {
            for await _ in ready.stream { break }
            return try await FileCommitter().deriveGroup(
                StagedFile(url: staged, name: "combined.txt", check: .text(.utf8)), destination: destination,
                sources: [original: stamp], attributeSource: original)
        }
        pending.withLock { $0 = deriving }
        ready.continuation.yield(())
        ready.continuation.finish()
        await #expect(throws: CancellationError.self) { try await deriving.value }
        #expect(presenter.relinquished.withLock { $0 })
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        #expect(try String(contentsOf: staged, encoding: .utf8) == "combined")
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func cancellationDuringUndoCoordinationPreservesDerivedOutput() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseUndo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
        let output = root.appending(path: "derived.txt")
        try Data("derived".utf8).write(to: output)
        let stamp = try FileStamp(of: output)
        let pending = Mutex<Task<UndoOutcome, Never>?>(nil)
        let presenter = CommitCancellationPresenter(url: output) {
            pending.withLock { $0?.cancel() }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }
        let ready = AsyncStream<Void>.makeStream()
        let undoing = Task.detached {
            for await _ in ready.stream { break }
            return await FileCommitter().undo(
                .derived(output: output.path, stamp: stamp))
        }
        pending.withLock { $0 = undoing }
        ready.continuation.yield(())
        ready.continuation.finish()

        #expect(await undoing.value == .failed(.cancelled, path: output.path))
        #expect(presenter.relinquished.withLock { $0 })
        #expect(try String(contentsOf: output, encoding: .utf8) == "derived")
    }

    @Test func clearingHistoryDuringUndoDoesNotRestoreTheRecord() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseUndo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
        let support = root.appending(path: "support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: false)
        let output = root.appending(path: "derived.txt")
        try Data("derived".utf8).write(to: output)
        let store = HistoryStore(supportDirectory: support)
        let batchID = UUID()
        try await store.record(
            [.derived(output: output.path, stamp: FileStamp(of: output))], batch: batchID,
            operation: .textLineEndings)
        let presenter = ClearHistoryPresenter(url: output, store: store)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        #expect(try await store.undo(batchID) == [.restored])
        #expect(presenter.relinquished.withLock { $0 })
        try #require(presenter.clearResult.withLock { $0 }).get()
        #expect(await store.records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func clearingHistoryDuringRenameRecoveryDoesNotBlockThePresenter() async throws {
        let fixtures = HistoryCommitRecoveryTests()
        let (_, journal, _, root) = try fixtures.renameFixture()
        let move = try fixtures.interruptRename(in: root, journal: journal)
        try Data("occupied".utf8).write(to: move.source, options: .withoutOverwriting)
        let support = journal.snapshotURL.deletingLastPathComponent()
        let store = HistoryStore(supportDirectory: support)
        try await store.record([.renamed(from: "/old", to: "/new")], batch: UUID(), operation: .folderRename)
        try FileManager.default.removeItem(at: move.source)
        let presenter = ClearHistoryPresenter(url: move.destination, store: store)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        try await store.prepareForExtraction()
        #expect(presenter.relinquished.withLock { $0 })
        try #require(presenter.clearResult.withLock { $0 }).get()
        #expect(move.sourceStamp.matchesIdentity(move.source.path))
        #expect(try listing(root) == ["a.txt", "b.txt"])
        #expect(try journal.loadRenameIntent() == nil)
        #expect(await store.records.isEmpty)
        #expect(await HistoryStore(supportDirectory: support).records.isEmpty)
    }

    @Test func clearingHistoryDuringSequentialUndoKeepsRestoredNames() async throws {
        let (engine, journal, batch, root) = try HistoryCommitRecoveryTests().renameFixture()
        let completed = await engine.run(batch, settings: Settings()) { _ in }
        let record = try #require(completed.record)
        let presenter = ClearHistoryPresenter(url: root.appending(path: "1.txt"), store: engine.history)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        #expect(try await engine.undo(record.id) == [.restored, .restored])
        #expect(presenter.relinquished.withLock { $0 })
        try #require(presenter.clearResult.withLock { $0 }).get()
        #expect(await engine.history.records.isEmpty)
        #expect(try journal.loadRenameIntent() == nil)
        let reopened = HistoryStore(supportDirectory: journal.snapshotURL.deletingLastPathComponent())
        #expect(await reopened.records.isEmpty)
        #expect(try listing(root) == ["a.txt", "b.txt"])
        #expect(try String(contentsOf: root.appending(path: "a.txt"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: root.appending(path: "b.txt"), encoding: .utf8) == "second")
    }

    @Test func copiedOutputHistorySurvivesRestartAndUndoKeepsEditedOutput() async throws {
        let destination = try TestVolume.makeFolder()
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseMoveHistory-\(UUID().uuidString)")
        TestTemporaryFolders.register(root)
        let support = root.appending(path: "support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let source = root.appending(path: "original.txt")
        try Data("original bytes".utf8).write(to: source)
        let output = destination.appending(path: "original.txt")
        try FileManager.default.copyItem(at: source, to: output)
        let store = HistoryStore(supportDirectory: support)
        let id = UUID()
        try await store.record(
            [.derived(output: output.path, stamp: FileStamp(of: output))], batch: id, operation: .textEncoding)
        let reopened = HistoryStore(supportDirectory: support)
        #expect((await reopened.records).first?.id == id)
        try Data("edited output".utf8).write(to: output)
        #expect(try await reopened.undo(id) == [.skipped(.undoOutputChanged, path: output.path)])
        #expect(try Data(contentsOf: source) == Data("original bytes".utf8))
        #expect(try Data(contentsOf: output) == Data("edited output".utf8))
    }

    @Test func cancelledCrossVolumeUndoKeepsDerivedCopyAndHistoryRetryable() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseUndoMove-\(UUID().uuidString)")
        TestTemporaryFolders.register(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = try TestVolume.makeFolder()
        let source = root.appending(path: "original.txt")
        try Data("original".utf8).write(to: source)
        let copied = destination.appending(path: "original.txt")
        try FileManager.default.copyItem(at: source, to: copied)
        let support = root.appending(path: "support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: false)
        let store = HistoryStore(supportDirectory: support)
        let id = UUID()
        try await store.record(
            [.derived(output: copied.path, stamp: FileStamp(of: copied))], batch: id, operation: .textEncoding)
        let pending = Mutex<Task<[UndoOutcome], any Error>?>(nil)
        let presenter = CommitCancellationPresenter(url: copied) {
            pending.withLock { $0?.cancel() }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        let ready = AsyncStream<Void>.makeStream()
        let undoing = Task {
            for await _ in ready.stream { break }
            return try await store.undo(id)
        }
        pending.withLock { $0 = undoing }
        ready.continuation.yield(())
        ready.continuation.finish()
        #expect(try await undoing.value == [.failed(.cancelled, path: copied.path)])
        NSFileCoordinator.removeFilePresenter(presenter)
        #expect(try String(contentsOf: copied, encoding: .utf8) == "original")
        #expect(FileManager.default.fileExists(atPath: source.path))
        #expect(try await store.undo(id) == [.restored])
        #expect(try String(contentsOf: source, encoding: .utf8) == "original")
    }
}

private final class CommitCancellationPresenter: NSObject, NSFilePresenter, Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let relinquished = Mutex(false)
    private let cancel: @Sendable () -> Void

    init(url: URL, cancel: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.cancel = cancel
    }

    func relinquishPresentedItem(toWriter writer: @Sendable ((@Sendable () -> Void)?) -> Void) {
        relinquished.withLock { $0 = true }
        cancel()
        writer(nil)
    }

    func relinquishPresentedItem(toReader reader: @Sendable ((@Sendable () -> Void)?) -> Void) {
        relinquished.withLock { $0 = true }
        cancel()
        reader(nil)
    }
}

private final class ClearHistoryPresenter: NSObject, NSFilePresenter, Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    let relinquished = Mutex(false)
    let clearResult = Mutex<Result<Void, any Error>?>(nil)
    private let store: HistoryStore

    init(url: URL, store: HistoryStore) {
        presentedItemURL = url
        self.store = store
    }

    func relinquishPresentedItem(toWriter writer: @Sendable ((@Sendable () -> Void)?) -> Void) {
        relinquished.withLock { $0 = true }
        let completed = DispatchSemaphore(value: 0)
        Task {
            do {
                try await store.clear()
                clearResult.withLock { $0 = .success(()) }
            } catch {
                clearResult.withLock { $0 = .failure(error) }
            }
            completed.signal()
        }
        #expect(completed.wait(timeout: .now() + 10) == .success)
        writer(nil)
    }
}
