import CryptoKit
import Darwin
import Foundation
import MenuCatalog
import os

public struct FileStamp: Codable, Hashable, Sendable {
    public let size: Int64?
    public let modified: Date
    private let directorySummary: DirectorySummary?
    private let identity: FileIdentity?

    private struct FileIdentity: Codable, Hashable, Sendable {
        let device: UInt64
        let inode: UInt64
    }

    private struct DirectorySummary: Codable, Hashable, Sendable {
        var descendantCount = 0
        var totalSize: Int64 = 0
        var latestModification = Date.distantPast
        var unreadableCount = 0
        var listingHash = Array(repeating: UInt8(0), count: SHA256.byteCount)

        mutating func include(_ entry: String) {
            let digest = SHA256.hash(data: Data(entry.utf8))
            for (index, byte) in digest.enumerated() { listingHash[index] ^= byte }
        }

        mutating func includeFailure(at path: String, error: Error) {
            unreadableCount += 1
            let failure = error as NSError
            include("error\0\(path)\0\(failure.domain)\0\(failure.code)")
        }
    }

    public init(of url: URL, includingIdentity: Bool = false) throws {
        let metadata = try Self.metadata(of: url)
        let isDirectory = metadata.st_mode & S_IFMT == S_IFDIR
        size = isDirectory ? nil : metadata.st_size
        modified = Date(
            timeIntervalSinceReferenceDate: TimeInterval(metadata.st_mtimespec.tv_sec)
                - Date.timeIntervalBetween1970AndReferenceDate
                + TimeInterval(metadata.st_mtimespec.tv_nsec) / 1_000_000_000)
        directorySummary = isDirectory ? Self.snapshot(of: url) : nil
        identity =
            includingIdentity
            ? FileIdentity(device: UInt64(UInt32(bitPattern: metadata.st_dev)), inode: metadata.st_ino) : nil
    }

    public init(fileStatus metadata: stat, includingIdentity: Bool = false) {
        size = metadata.st_size
        modified = Date(
            timeIntervalSinceReferenceDate: TimeInterval(metadata.st_mtimespec.tv_sec)
                - Date.timeIntervalBetween1970AndReferenceDate
                + TimeInterval(metadata.st_mtimespec.tv_nsec) / 1_000_000_000)
        directorySummary = nil
        identity =
            includingIdentity
            ? FileIdentity(device: UInt64(UInt32(bitPattern: metadata.st_dev)), inode: metadata.st_ino) : nil
    }

    func matches(_ path: String) -> Bool {
        guard directorySummary?.unreadableCount == nil || directorySummary?.unreadableCount == 0 else {
            return false
        }
        do {
            let current = try FileStamp(of: URL(fileURLWithPath: path), includingIdentity: identity != nil)
            return current == self
        } catch {
            return false
        }
    }

    func matchesIdentity(_ path: String) -> Bool {
        identity != nil && matches(path)
    }

    public func hasSameIdentity(as other: FileStamp) -> Bool {
        identity != nil && identity == other.identity
    }

    func matchesRenameSource(_ url: URL, identityOnly: Bool = false) -> Bool {
        guard identity != nil, let status = try? Self.metadata(of: url),
            status.st_mode & S_IFMT == S_IFREG || status.st_mode & S_IFMT == S_IFDIR
        else { return false }
        if identityOnly { return hasSameIdentity(as: FileStamp(fileStatus: status, includingIdentity: true)) }
        if directorySummary != nil { return matchesIdentity(url.path) }
        return self == FileStamp(fileStatus: status, includingIdentity: true)
    }

    private static func metadata(of url: URL) throws -> stat {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return metadata
    }

    private static func modificationDate(of metadata: stat) -> Date {
        Date(
            timeIntervalSince1970: TimeInterval(metadata.st_mtimespec.tv_sec)
                + TimeInterval(metadata.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    private static func snapshot(of root: URL) -> DirectorySummary {
        var summary = DirectorySummary()
        // Enumeration resolves aliases such as /var.
        let physicalRoot: URL
        do {
            physicalRoot = try OrganizationSafety.canonicalURL(root)
        } catch {
            summary.includeFailure(at: "", error: error)
            return summary
        }
        let prefix = physicalRoot.path.hasSuffix("/") ? physicalRoot.path : physicalRoot.path + "/"
        guard
            let entries = FileManager.default.enumerator(
                at: physicalRoot, includingPropertiesForKeys: nil,
                errorHandler: { url, error in
                    summary.includeFailure(at: String(url.path.dropFirst(prefix.count)), error: error)
                    return true
                })
        else {
            summary.includeFailure(at: "", error: CocoaError(.fileReadUnknown))
            return summary
        }
        for case let child as URL in entries {
            let path = String(child.path.dropFirst(prefix.count))
            summary.descendantCount += 1
            do {
                let metadata = try metadata(of: child)
                let modification = modificationDate(of: metadata)
                summary.totalSize += metadata.st_size
                summary.latestModification = max(summary.latestModification, modification)
                summary.include(
                    "\(path)\0\(metadata.st_mode)\0\(metadata.st_size)\0\(metadata.st_mtimespec.tv_sec)\0\(metadata.st_mtimespec.tv_nsec)"
                )
            } catch {
                summary.includeFailure(at: path, error: error)
                entries.skipDescendants()
            }
        }
        return summary
    }
}

public enum CommitRecord: Codable, Equatable, Sendable {
    case organized(OrganizationMoveRecord)
    case organizationFolder(OrganizationFolderRecord)
    case extractedInPlace(output: String)
    case replaced(original: String, trashed: String, output: String, stamp: FileStamp?, trashStamp: FileStamp? = nil)
    case derived(output: String, stamp: FileStamp?)
    case renamed(from: String, to: String, stamp: FileStamp? = nil)
    case removed(original: String, trashed: String, trashStamp: FileStamp? = nil)
}

public struct BatchRecord: Codable, Equatable, Identifiable, Sendable {
    public static let legacyTextEdit = "text.edit"
    public static let legacyFilesMove = "files.move"
    public static let legacyTraceSVG = "image.traceSVG"
    public static let legacyFinish = "files.finish"
    public static let legacyJARDecompile = "jar.decompile"
    public static let legacyIconSet = "image.iconSet"
    public let id: UUID
    public let operation: OperationID?
    public let legacyOperation: String?
    public let date: Date
    /// Only failed items after a partial undo.
    public internal(set) var items: [CommitRecord]
    public internal(set) var undone: Bool
    var renameParents: [String: OrganizationIdentity]?
    var companionGroups: [Int: UUID]?

    public init(
        id: UUID, operation: OperationID, date: Date,
        items: [CommitRecord], undone: Bool
    ) {
        self.id = id
        self.operation = operation
        legacyOperation = nil
        self.date = date
        self.items = items
        self.undone = undone
    }

    public var canUndo: Bool { !items.contains { if case .extractedInPlace = $0 { true } else { false } } }

    public var outputPaths: [String] {
        items.compactMap { record in
            switch record {
            case .replaced(_, _, let output, _, _), .derived(let output, _), .extractedInPlace(let output): output
            case .renamed(_, let to, _): to
            case .organized(let move): move.to.path
            case .organizationFolder: nil
            case .removed: nil
            }
        }
    }
}

extension BatchRecord {
    private enum CodingKeys: String, CodingKey {
        case id, operation, date, items, undone, renameParents, companionGroups
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        let identifier = try values.decode(String.self, forKey: .operation)
        if identifier == "video.trim" {
            operation = .videoEdit
            legacyOperation = nil
        } else if [
            Self.legacyTextEdit, Self.legacyFilesMove, Self.legacyTraceSVG, Self.legacyFinish, Self.legacyJARDecompile,
            Self.legacyIconSet,
        ].contains(identifier) {
            operation = nil
            legacyOperation = identifier
        } else {
            operation = try values.decode(OperationID.self, forKey: .operation)
            legacyOperation = nil
        }
        date = try values.decode(Date.self, forKey: .date)
        items = try values.decode([CommitRecord].self, forKey: .items)
        undone = try values.decode(Bool.self, forKey: .undone)
        renameParents = try values.decodeIfPresent([String: OrganizationIdentity].self, forKey: .renameParents)
        companionGroups = try values.decodeIfPresent([Int: UUID].self, forKey: .companionGroups)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        if let operation {
            try values.encode(operation, forKey: .operation)
        } else if let legacyOperation {
            try values.encode(legacyOperation, forKey: .operation)
        } else {
            throw EncodingError.invalidValue(
                self, EncodingError.Context(codingPath: values.codingPath, debugDescription: "Missing operation"))
        }
        try values.encode(date, forKey: .date)
        try values.encode(items, forKey: .items)
        try values.encode(undone, forKey: .undone)
        try values.encodeIfPresent(renameParents, forKey: .renameParents)
        try values.encodeIfPresent(companionGroups, forKey: .companionGroups)
    }
}

extension EngineError {
    public static let renameConflict = EngineError.commitFailed("Rename destination occupied")
    public static let renameRecoveryRequired = EngineError.commitFailed("Rename recovery requires the original files")
    public static let nestedRenameTargets = EngineError.commitFailed("Nested rename targets")
    public static let renameUnsupportedVolume = EngineError.commitFailed("Volume cannot safely recover renames")
    public static let renameGroupAborted = EngineError.commitFailed("Another rename in the group failed")
}

public enum UndoOutcome: Equatable, Sendable {
    case restored
    case skipped(SkipReason, path: String)
    case failed(EngineError, path: String)
}

public enum UndoFailure: Error, Equatable {
    case batchRunning
    case historySaveFailedAfterRestore(outcomes: [UndoOutcome])
}

public actor HistoryStore {
    let commitGate = LaneGate(width: 1)
    private var runningBatches: Set<UUID> = []
    private var terminating = false
    public static let capacity = 100
    private static let saveInterval: TimeInterval = 1

    private enum PersistenceState {
        case clean, appended, retryRequired
    }

    private var journal: HistoryJournal
    private var snapshot = HistorySnapshot()
    private var pending: [HistoryJournal.Entry] = []
    private var loadFailure: Error?
    private var organizationIntent: OrganizationMoveIntent?
    private var renameNeedsClearing = false
    private var recoveringRename = false
    nonisolated let staging: StagingArea
    private let committer = FileCommitter()
    private let logger = Logger(category: "history")
    private var lastSave = Date.distantPast
    private var persistenceState = PersistenceState.clean
    public var records: [BatchRecord] { snapshot.batches }
    public var organizationSuppressions: [OrganizationSuppression] { snapshot.organizationSuppressions ?? [] }
    /// Where an unreadable history file was moved.
    public private(set) var setAsideFile: URL?

    public init(supportDirectory: URL) {
        self.init(journal: HistoryJournal(supportDirectory: supportDirectory))
    }

    init(journal source: HistoryJournal) {
        staging = StagingArea(supportDirectory: source.snapshotURL.deletingLastPathComponent())
        var persistence = source
        do {
            snapshot = try persistence.load()
            if FileManager.default.fileExists(atPath: persistence.journalURL.path) {
                persistenceState = .retryRequired
                do {
                    try persistence.publish(snapshot)
                    try persistence.reset()
                    persistenceState = .clean
                } catch {
                    logger.error("History compaction failed: \(error.localizedDescription, privacy: .private)")
                }
            }
        } catch {
            logger.error("History unreadable: \(error.localizedDescription, privacy: .private)")
            if FileManager.default.fileExists(atPath: persistence.journalURL.path) {
                loadFailure = error
            } else {
                do {
                    setAsideFile = try PrivateFile.setAside(persistence.snapshotURL)
                } catch {
                    loadFailure = error
                    logger.fault("History could not be set aside: \(error.localizedDescription, privacy: .private)")
                }
            }
        }
        journal = persistence
        if loadFailure == nil {
            do {
                if let intent = try journal.renameToRecover(committed: snapshot.lastRenameID) {
                    try committer.recoverRename(intent)
                    try journal.finishRenameRecovery()
                }
            } catch {
                logger.error("Rename recovery pending: \(error.localizedDescription, privacy: .private)")
            }
            do {
                if let intent = try journal.loadOrganizationIntent() {
                    snapshot.organizationIntents = (snapshot.organizationIntents ?? []) + [intent]
                }
                try Self.recoverOrganizationIntents(snapshot: &snapshot, journal: &journal)
            } catch {
                loadFailure = error
                logger.error("History recovery failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    func record(
        _ newItems: [CommitRecord], batch id: UUID, operation: OperationID
    ) throws {
        try checkAcceptingWork()
        guard !newItems.isEmpty else { return }
        let previousSequence = snapshot.sequence ?? 0
        guard previousSequence < UInt64.max else { throw CocoaError(.fileWriteOutOfSpace) }
        let date = records.last(where: { $0.id == id })?.date ?? Date()
        let batch = BatchRecord(
            id: id, operation: operation, date: date, items: newItems, undone: false)
        snapshot.append(batch)
        let sequence = previousSequence + 1
        snapshot.sequence = sequence
        pending.append(HistoryJournal.Entry(sequence: sequence, batch: batch))
        if persistenceState != .retryRequired { persistenceState = .appended }
        let needsDurableBackup = newItems.contains { record in
            switch record {
            case .replaced, .removed, .organized, .organizationFolder: true
            case .derived, .renamed, .extractedInPlace: false
            }
        }
        do {
            if persistenceState == .retryRequired {
                try save()
            } else if needsDurableBackup {
                var contents = Data()
                for entry in pending { contents.append(try HistoryJournal.encoded(entry)) }
                try journal.append(contents)
                pending.removeAll(keepingCapacity: true)
                lastSave = Date()
            } else if Date().timeIntervalSince(lastSave) >= Self.saveInterval {
                try save()
            }
        } catch {
            persistenceState = .retryRequired
            throw error
        }
    }

    func sequentialRename(_ plans: [SequentialRename], batch: Batch) async throws -> [FileCommitter.Committed] {
        let cancellation = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await checkAcceptingCommits()
            guard batch.operation == .folderRename, !plans.isEmpty,
                !records.contains(where: { $0.id == batch.id })
            else { throw EngineError.invalidInput(.unsupportedFileType) }
            let result = try await performRename(plans, undoing: false, cancellation: cancellation)
            var parents: [String: OrganizationIdentity] = [:]
            var companions: [Int: UUID] = [:]
            var entries: [CommitRecord] = []
            var outputs: [FileCommitter.Committed] = []
            for plan in plans {
                let stamp = result.outputs[plan.source.path]
                if let groupID = plan.companionGroupID { companions[entries.count] = groupID }
                entries.append(.renamed(from: plan.source.path, to: plan.destination.path, stamp: stamp))
                parents[plan.directory.path] = plan.parentIdentity
                outputs.append(FileCommitter.Committed(output: plan.destination, stamp: stamp))
            }
            var record = BatchRecord(
                id: batch.id, operation: batch.operation, date: Date(), items: entries, undone: false)
            record.renameParents = parents
            if !companions.isEmpty { record.companionGroups = companions }
            snapshot.append(record)
            do {
                try save()
            } catch {
                // Batch flush retries the committed snapshot.
                logger.error("Rename history pending: \(error.localizedDescription, privacy: .private)")
            }
            return outputs
        } onCancel: {
            cancellation.withLock { $0 = true }
        }
    }

    private func performRename(
        _ plans: [SequentialRename], undoing: Bool, cancellation: OSAllocatedUnfairLock<Bool>
    ) async throws -> FileCommitter.RenameResult {
        let id = UUID()
        do {
            let groups = try RenameGroup.partition(plans, undoing: undoing)
            let result = try await committer.renameGroups(
                groups, id: id, journal: journal, undoing: undoing, cancellation: cancellation)
            if !result.outputs.isEmpty {
                snapshot.lastRenameID = id
                renameNeedsClearing = true
            }
            return result
        } catch EngineError.historyPersistenceFailed {
            // Publication may precede a failed fsync.
            journal.pendingRename = .unread
            throw EngineError.historyPersistenceFailed
        } catch FileCommitter.RenameFailure.interrupted(let intent) {
            journal.pendingRename = .loaded(intent)
            throw EngineError.renameRecoveryRequired
        }
    }

    private func undoRename(_ batch: BatchRecord, parents: [String: OrganizationIdentity]) async throws -> [UndoOutcome]
    {
        let inverse = try batch.items.enumerated().reversed().map { index, record -> SequentialRename in
            guard case .renamed(let from, let to, let stamp?) = record else { throw CocoaError(.fileReadCorruptFile) }
            let source = URL(fileURLWithPath: to, isDirectory: stamp.size == nil)
            let original = URL(fileURLWithPath: from, isDirectory: stamp.size == nil)
            let parent = source.deletingLastPathComponent()
            guard parent.path == original.deletingLastPathComponent().path, let identity = parents[parent.path] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return SequentialRename(
                source: source, destinationName: original.lastPathComponent,
                sourceStamp: stamp, parentIdentity: identity, companionGroupID: batch.companionGroups?[index])
        }
        let cancellation = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            guard records.contains(batch) else { return [] }
            let result: FileCommitter.RenameResult
            do {
                result = try await performRename(inverse, undoing: true, cancellation: cancellation)
            } catch let issue as FileCommitter.RenameIssue {
                return Array(repeating: .failed(issue.reason, path: issue.source.path), count: inverse.count)
            } catch {
                return inverse.map { move in
                    let path = move.source.path
                    return .failed(
                        EngineError.wrapping(error, path: path, otherwise: EngineError.commitFailed), path: path)
                }
            }
            let outcomes = inverse.map { result.skipped[$0.source.path] ?? .restored }
            return try finishUndo(batch, outcomes: outcomes, failed: [])
        } onCancel: {
            cancellation.withLock { $0 = true }
        }
    }

    func organize(_ plan: OrganizationMovePlan, batch: Batch) async throws -> URL {
        try await checkAcceptingCommits()
        let completed = try committer.organize(plan) { folder in
            try record([.organizationFolder(folder)], batch: batch.id, operation: batch.operation)
            try flush()
        } beforeMove: { move in
            let intent = OrganizationMoveIntent(
                id: UUID(), batchID: batch.id, operation: batch.operation, date: Date(), move: move)
            organizationIntent = intent
            try journal.publishOrganizationIntent(intent)
        }
        try record([.organized(completed)], batch: batch.id, operation: batch.operation)
        try journal.clearOrganizationIntent()
        organizationIntent = nil
        return completed.to
    }

    private static func recoverOrganizationIntents(snapshot: inout HistorySnapshot, journal: inout HistoryJournal)
        throws
    {
        guard let intents = snapshot.organizationIntents, !intents.isEmpty else { return }
        for intent in intents {
            let move = intent.move
            guard move.rootIdentity.matches(move.root, directory: true),
                OrganizationSafety.contains(move.from, in: move.root),
                OrganizationSafety.contains(move.to, in: move.root)
            else { throw EngineError.commitFailed("Organization recovery needs its original root") }
            let sourceMatches = move.stamp.matchesIdentity(move.from.path)
            let destinationMatches = move.stamp.matchesIdentity(move.to.path)
            guard !sourceMatches || !destinationMatches else {
                throw EngineError.commitFailed("Organization recovery has matching files at both paths")
            }
            if destinationMatches {
                try OrganizationSafety.validateDirectories(
                    to: move.to.deletingLastPathComponent(), root: move.root, identity: move.rootIdentity)
                let commit = CommitRecord.organized(move)
                if !snapshot.batches.contains(where: { $0.id == intent.batchID && $0.items.contains(commit) }) {
                    snapshot.append(
                        BatchRecord(
                            id: intent.batchID, operation: intent.operation, date: intent.date,
                            items: [commit], undone: false))
                }
            } else if !sourceMatches {
                throw EngineError.commitFailed("Organization recovery needs review; neither path matches")
            }
        }
        snapshot.organizationIntents = []
        try journal.publish(snapshot)
        try journal.reset()
        try journal.clearOrganizationIntent()
    }

    func flush() throws {
        if let loadFailure { throw loadFailure }
        if persistenceState != .clean { try save() }
    }

    func beginBatch(_ id: UUID) {
        runningBatches.insert(id)
    }

    func endBatch(_ id: UUID) {
        runningBatches.remove(id)
    }

    public var isAcceptingWork: Bool { (try? checkAcceptingWork()) != nil }

    public var diagnosticStatus: (records: Int, setAside: Bool, acceptingWork: Bool, healthy: Bool) {
        let acceptingWork = isAcceptingWork
        let healthy =
            acceptingWork && setAsideFile == nil && persistenceState != .retryRequired
            && organizationIntent == nil && journal.pendingRename == nil && !renameNeedsClearing && !recoveringRename
        return (records.count, setAsideFile != nil, acceptingWork, healthy)
    }

    func checkAcceptingWork() throws {
        if let loadFailure { throw loadFailure }
        if terminating { throw CancellationError() }
    }

    func checkAcceptingCommits() async throws {
        try checkAcceptingWork()
        do {
            if let intent = try journal.renameToRecover(committed: snapshot.lastRenameID) {
                recoveringRename = true
                defer { recoveringRename = false }
                try await Task.detached { [committer] in try committer.recoverRename(intent) }.value
                try journal.finishRenameRecovery()
            }
        } catch {
            logger.error("Rename recovery pending: \(error.localizedDescription, privacy: .private)")
            throw EngineError.renameRecoveryRequired
        }
        if let organizationIntent {
            snapshot.organizationIntents = [organizationIntent]
            try Self.recoverOrganizationIntents(snapshot: &snapshot, journal: &journal)
            self.organizationIntent = nil
            pending.removeAll(keepingCapacity: true)
            persistenceState = .clean
        }
        if persistenceState == .retryRequired {
            do {
                try save()
            } catch {
                throw EngineError.historyPersistenceFailed
            }
        }
        if renameNeedsClearing {
            do {
                try clearCommittedRename()
            } catch {
                throw EngineError.historyPersistenceFailed
            }
        }
    }

    func prepareForTermination() async throws {
        try await commitGate.acquire()
        do {
            terminating = true
            try flush()
            await commitGate.release()
        } catch {
            terminating = false
            await commitGate.release()
            throw error
        }
    }

    private func withCommitGate(when required: Bool = true, _ work: () async throws -> Void) async throws {
        guard required else { return try await work() }
        try await commitGate.acquire()
        do {
            try await work()
        } catch {
            await commitGate.release()
            throw error
        }
        await commitGate.release()
    }

    func prepareForExtraction() async throws {
        try await withCommitGate { try await checkAcceptingCommits() }
    }

    public func clear() async throws {
        // File presenters can synchronously request clearing.
        let needsGate = !recoveringRename && (journal.pendingRename != nil || organizationIntent != nil)
        try await withCommitGate(when: needsGate) {
            try Task.checkCancellation()
            if recoveringRename {
                try checkAcceptingWork()
            } else {
                try await checkAcceptingCommits()
            }
            snapshot.batches = []
            try save()
        }
    }

    public func undo(_ id: UUID) async throws -> [UndoOutcome] {
        try await commitGate.acquire()
        do {
            guard !runningBatches.contains(id) else { throw UndoFailure.batchRunning }
            try await checkAcceptingCommits()
            let outcomes = try await undoRecordedBatch(id)
            await commitGate.release()
            return outcomes
        } catch let failure as EngineError where failure == .renameRecoveryRequired {
            let batch = records.first { $0.id == id && $0.operation == .folderRename && !$0.undone }
            await commitGate.release()
            guard let batch else { throw failure }
            return batch.outputPaths.reversed().map { .failed(failure, path: $0) }
        } catch {
            await commitGate.release()
            throw error
        }
    }

    private func renameParents(for batch: BatchRecord) -> [String: OrganizationIdentity]? {
        if let parents = batch.renameParents { return parents }
        guard batch.operation == .folderRename, batch.items.count > 1 else { return nil }
        var sources = Set<String>()
        var targets = Set<String>()
        var interdependent = false
        var directories = Set<URL>()
        for entry in batch.items {
            guard case .renamed(let from, let to, .some) = entry else { return nil }
            let directory = URL(fileURLWithPath: to, isDirectory: false).deletingLastPathComponent()
            guard URL(fileURLWithPath: from, isDirectory: false).deletingLastPathComponent() == directory else {
                return nil
            }
            let source = RenameRules.key(from)
            let target = RenameRules.key(to)
            if sources.contains(target) || targets.contains(source) { interdependent = true }
            sources.insert(source)
            targets.insert(target)
            directories.insert(directory)
        }
        guard interdependent else { return nil }
        var parents: [String: OrganizationIdentity] = [:]
        for directory in directories {
            guard let identity = try? OrganizationIdentity(of: directory, directory: true) else { return nil }
            parents[directory.path] = identity
        }
        return parents
    }

    private func undoRecordedBatch(_ id: UUID) async throws -> [UndoOutcome] {
        guard let index = records.firstIndex(where: { $0.id == id }), !records[index].undone else { return [] }
        let batch = records[index]
        guard batch.canUndo else { return [] }
        if let parents = renameParents(for: batch) { return try await undoRename(batch, parents: parents) }
        let suppressions = batch.items.compactMap { record -> OrganizationSuppression? in
            guard case .organized(let move) = record else { return nil }
            return OrganizationSuppression(path: move.from.path, stamp: move.stamp)
        }
        if !suppressions.isEmpty {
            snapshot.organizationSuppressions = (snapshot.organizationSuppressions ?? []) + suppressions
            do {
                try save()
            } catch {
                throw EngineError.historyPersistenceFailed
            }
        }
        var outcomes: [UndoOutcome] = []
        var failed: [CommitRecord] = []
        for entry in batch.items.reversed() {
            let outcome = await committer.undo(entry)
            outcomes.append(outcome)
            if case .failed = outcome { failed.insert(entry, at: 0) }
        }
        return try finishUndo(batch, outcomes: outcomes, failed: failed)
    }

    private func finishUndo(_ batch: BatchRecord, outcomes: [UndoOutcome], failed: [CommitRecord]) throws
        -> [UndoOutcome]
    {
        if let currentIndex = records.firstIndex(where: { $0.id == batch.id && $0.date == batch.date }),
            records[currentIndex].items.starts(with: batch.items)
        {
            let appended = records[currentIndex].items.dropFirst(batch.items.count)
            snapshot.batches[currentIndex].items = failed + appended
            snapshot.batches[currentIndex].companionGroups = nil
            snapshot.batches[currentIndex].undone = snapshot.batches[currentIndex].items.isEmpty
        } else if !renameNeedsClearing {
            return outcomes
        }
        do {
            // Persist completed moves even after concurrent Clear.
            try save()
        } catch {
            if outcomes.contains(.restored) { throw UndoFailure.historySaveFailedAfterRestore(outcomes: outcomes) }
            throw EngineError.historyPersistenceFailed
        }
        return outcomes
    }

    private func clearCommittedRename() throws {
        try journal.clearRenameIntent()
        renameNeedsClearing = false
    }

    private func save() throws {
        persistenceState = .retryRequired
        try journal.publish(snapshot)
        pending.removeAll(keepingCapacity: true)
        try journal.reset()
        if renameNeedsClearing {
            do {
                try clearCommittedRename()
            } catch {
                // The snapshot already identifies this commit.
                logger.error("Rename cleanup pending: \(error.localizedDescription, privacy: .private)")
            }
        }
        lastSave = Date()
        persistenceState = .clean
    }
}
