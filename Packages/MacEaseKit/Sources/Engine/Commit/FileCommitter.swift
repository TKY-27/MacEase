import Darwin
import Foundation
import Synchronization
import os

/// Sole path that moves user files.
struct FileCommitter: Sendable {
    private static let namingLock = Mutex(())

    enum Failure: Error {
        case changedSinceScan
        case destinationOccupied
        case noTrash
    }

    struct Trashed: Sendable {
        let url: URL
        let stamp: FileStamp?
    }

    struct Replaced: Sendable {
        let output: URL
        let stamp: FileStamp?
        let trashed: Trashed?
        let warning: ItemWarning?
    }

    struct Committed: Sendable {
        let output: URL
        let stamp: FileStamp?
    }

    private let logger = Logger(category: "commit")

    func replace(
        original: URL, with output: StagedFile, cloneDirectory: URL, expectedStamp: FileStamp,
        phase: @Sendable (ItemPhase) -> Void = { _ in }
    ) async throws -> Replaced {
        phase(.verifying)
        try await OutputVerifier.verify(output)
        phase(.saving)
        return try Self.namingLock.withLock { _ in
            try Task.checkCancellation()
            let directory = original.deletingLastPathComponent()
            let keepsName = output.name == original.lastPathComponent
            let changesCase = try Self.isCaseOnlyChange(
                from: original.lastPathComponent, to: output.name, in: directory)
            var nextCandidate = 1
            while true {
                try Task.checkCancellation()
                let destination =
                    keepsName
                    ? original
                    : changesCase
                        ? directory.appending(path: output.name)
                        : try AvailableName.url(for: output.name, in: directory, nextCandidate: &nextCandidate)
                do {
                    return try coordinate(replacing: original, destination: destination) { target, final in
                        guard expectedStamp.matches(target.path) else { throw Failure.changedSinceScan }
                        let attributes = try FinderAttributes(
                            of: target, keepingDescriptions: !output.hidesSourceContent)
                        try Task.checkCancellation()
                        try attributes.apply(to: output.url)
                        if keepsName || changesCase {
                            if output.hidesSourceContent {
                                // Edited content gets no special bits.
                                try Self.copyAccess(from: target, to: output.url, modeBits: 0o777)
                            }
                            let kept = try replaceKeepingName(
                                original: target, output: output, cloneDirectory: cloneDirectory)
                            if changesCase {
                                do {
                                    try FileManager.default.moveItem(at: target, to: final)
                                } catch {
                                    logger.error(
                                        "Case change failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public): \(error.localizedDescription, privacy: .private)"
                                    )
                                    return replaced(output: target, trashed: kept, warning: .outputNameUnchanged)
                                }
                            }
                            return replaced(output: final, trashed: kept, warning: nil)
                        }
                        try publishExclusive(output.url, to: final, allowingCopy: true)
                        do {
                            return replaced(output: final, trashed: try trashForHistory(target), warning: nil)
                        } catch let error as CocoaError where error.code == .featureUnsupported {
                            return replaced(output: final, trashed: nil, warning: .keptAsDerived)
                        } catch {
                            do {
                                try publishExclusive(final, to: output.url, allowingCopy: true)
                            } catch {
                                return replaced(output: final, trashed: nil, warning: .originalKept)
                            }
                            throw error
                        }
                    }
                } catch Failure.destinationOccupied {
                    continue
                } catch Failure.noTrash {
                    let committed = try coordinatedMove(output.url, toAvailableNameIn: directory, named: output.name)
                    return Replaced(
                        output: committed.output, stamp: committed.stamp, trashed: nil, warning: .keptAsDerived)
                }
            }
        }
    }

    private func replaceKeepingName(original: URL, output: StagedFile, cloneDirectory: URL) throws -> Trashed {
        let clone = cloneDirectory.appending(path: original.lastPathComponent)
        try cloneOrCopy(original, to: clone)
        try Self.copyAccess(from: original, to: clone, modeBits: 0o7777)
        let trashed: Trashed
        do {
            trashed = try trashForHistory(clone)
        } catch let error as CocoaError where error.code == .featureUnsupported {
            try FileManager.default.removeItem(at: clone)
            throw Failure.noTrash
        }
        do {
            // Inherited attributes can hold pictures.
            _ = try FileManager.default.replaceItemAt(
                original, withItemAt: output.url,
                options: output.hidesSourceContent ? .usingNewMetadataOnly : [])
        } catch {
            logger.error("Replace failed; an extra copy of the original stays in the Trash")
            throw error
        }
        return trashed
    }

    private func replaced(output: URL, trashed: Trashed?, warning: ItemWarning?) -> Replaced {
        Replaced(output: output, stamp: outputStamp(of: output), trashed: trashed, warning: warning)
    }

    private func outputStamp(of url: URL, includingIdentity: Bool = false) -> FileStamp? {
        do {
            return try FileStamp(of: url, includingIdentity: includingIdentity)
        } catch {
            logger.error(
                "Undo stamp unavailable: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public): \(error.localizedDescription, privacy: .private)"
            )
            return nil
        }
    }

    func derive(
        _ output: StagedFile, nextTo original: URL, expectedStamp: FileStamp? = nil, attributeSource: URL? = nil,
        preservingAttributes: Bool = true, phase: @Sendable (ItemPhase) -> Void = { _ in }
    ) async throws -> Committed {
        phase(.verifying)
        try await OutputVerifier.verify(output)
        phase(.saving)
        if let sourceURL = attributeSource ?? (expectedStamp == nil ? nil : original) {
            return try Self.namingLock.withLock { _ in
                var nextCandidate = 1
                while true {
                    try Task.checkCancellation()
                    let destination = try AvailableName.url(
                        for: output.name, in: original.deletingLastPathComponent(), nextCandidate: &nextCandidate)
                    do {
                        return try coordinate(reading: sourceURL, writing: destination, options: .forReplacing) {
                            source, final in
                            if let expectedStamp {
                                guard expectedStamp.matches(source.path) else { throw Failure.changedSinceScan }
                            }
                            try Task.checkCancellation()
                            if preservingAttributes {
                                try FinderAttributes(of: source, keepingDescriptions: !output.hidesSourceContent)
                                    .apply(to: output.url)
                            }
                            try publishExclusive(output.url, to: final, allowingCopy: true)
                            return Committed(output: final, stamp: outputStamp(of: final))
                        }
                    } catch Failure.destinationOccupied {
                        continue
                    }
                }
            }
        }
        return try Self.namingLock.withLock { _ in
            try coordinatedMove(output.url, toAvailableNameIn: original.deletingLastPathComponent(), named: output.name)
        }
    }

    struct CreationFailure: Error {
        let retained: [Committed]
        let reason: EngineError
    }

    func create(
        _ outputs: [StagedFile], in directory: URL, phase: @Sendable (ItemPhase) -> Void = { _ in },
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> [Committed] {
        guard directory.isFileURL, let primary = outputs.first,
            outputs.allSatisfy({ AvailableName.checkedName($0.name) }),
            Set(outputs.map(\.name)).count == outputs.count
        else { throw EngineError.invalidInput(.malformed("Invalid output group")) }
        let base = AvailableName.split(primary.name).base
        guard outputs.count == 1 || outputs.allSatisfy({ $0.name.hasPrefix(base + ".") }) else {
            throw EngineError.invalidInput(.malformed("Output group names do not match"))
        }
        let directoryStat = try primary.verifiedDownload?.destination ?? Self.directoryMetadata(of: directory)
        phase(.verifying)
        var inspected = outputs
        for index in inspected.indices {
            if case .downloadedMedia = inspected[index].check {
                try await inspected[index].verifyDownload(in: directory, progress: progress)
            } else {
                try await OutputVerifier.verify(inspected[index], progress: progress)
            }
        }
        let verified = inspected
        phase(.saving)
        let cancellation = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try Self.namingLock.withLock { _ in
                var nextCandidate = 1
                while true {
                    try Task.checkCancellation()
                    let primaryURL = try AvailableName.url(
                        for: primary.name, in: directory, nextCandidate: &nextCandidate)
                    let sharedBase = AvailableName.split(primaryURL.lastPathComponent).base
                    let destinations = outputs.map {
                        directory.appending(path: sharedBase + $0.name.dropFirst(base.count))
                    }
                    let occupied = try destinations.contains { destination in
                        var metadata = stat()
                        if lstat(destination.path, &metadata) == 0 { return true }
                        if errno == ENOENT { return false }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    if occupied { continue }
                    do {
                        return try coordinateCreation(
                            verified, destinations: destinations, directoryStat: directoryStat,
                            cancellation: cancellation)
                    } catch Failure.destinationOccupied { continue }
                }
            }
        } onCancel: {
            cancellation.withLock { $0 = true }
        }
    }

    private func coordinateCreation(
        _ outputs: [StagedFile], destinations: [URL], directoryStat: stat, cancellation: OSAllocatedUnfairLock<Bool>
    ) throws -> [Committed] {
        let sources = outputs.map { NSFileAccessIntent.writingIntent(with: $0.url, options: .forMoving) }
        let targets = destinations.map { NSFileAccessIntent.writingIntent(with: $0, options: .forReplacing) }
        let completed = DispatchSemaphore(value: 0)
        let result = Mutex<Result<[Committed], any Error>?>(nil)
        NSFileCoordinator(filePresenter: nil).coordinate(with: sources + targets, queue: OperationQueue()) { error in
            result.withLock { outcome in
                outcome = Result {
                    if let error { throw error }
                    if cancellation.withLock({ $0 }) { throw CancellationError() }
                    var moved: [Committed] = []
                    do {
                        for (index, (source, target)) in zip(sources, targets).enumerated() {
                            if let stamp = outputs[index].verifiedDownload?.file,
                                !stamp.matchesIdentity(source.url.path)
                            {
                                throw Failure.changedSinceScan
                            }
                            let parent = try Self.entryMetadata(of: target.url.deletingLastPathComponent())
                            guard parent.st_mode & S_IFMT == S_IFDIR,
                                parent.st_dev == directoryStat.st_dev, parent.st_ino == directoryStat.st_ino
                            else { throw Failure.changedSinceScan }
                            try publishExclusive(source.url, to: target.url)
                            moved.append(Committed(output: target.url, stamp: outputStamp(of: target.url)))
                        }
                        return moved
                    } catch {
                        var retained: [Committed] = []
                        for index in moved.indices.reversed() {
                            let committed = moved[index]
                            do {
                                guard committed.stamp?.matches(committed.output.path) == true else {
                                    throw Failure.changedSinceScan
                                }
                                try publishExclusive(committed.output, to: sources[index].url)
                            } catch { retained.append(committed) }
                        }
                        if !retained.isEmpty {
                            throw CreationFailure(
                                retained: retained,
                                reason: EngineError.wrapping(
                                    error, path: destinations[0].path, otherwise: EngineError.commitFailed))
                        }
                        throw error
                    }
                }
            }
            completed.signal()
        }
        completed.wait()
        return try result.withLock {
            guard let outcome = $0 else { throw EngineError.commitFailed("Coordination did not run") }
            return try outcome.get()
        }
    }

    func deriveGroup(
        _ output: StagedFile, destination: URL, sources: [URL: FileStamp], attributeSource: URL?,
        phase: @Sendable (ItemPhase) -> Void = { _ in }
    )
        async throws -> Committed
    {
        let cancellation = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            phase(.verifying)
            try await OutputVerifier.verify(output)
            phase(.saving)
            guard destination.isFileURL, AvailableName.checkedName(destination.lastPathComponent), !sources.isEmpty
            else {
                throw EngineError.invalidInput(.malformed("Invalid grouped output destination"))
            }
            return try Self.namingLock.withLock { _ in
                var nextCandidate = 1
                while true {
                    try Task.checkCancellation()
                    let final = try AvailableName.url(
                        for: destination.lastPathComponent,
                        in: destination.deletingLastPathComponent(), nextCandidate: &nextCandidate)
                    let reads = sources.keys.sorted { $0.path < $1.path }.map {
                        NSFileAccessIntent.readingIntent(with: $0, options: .withoutChanges)
                    }
                    let write = NSFileAccessIntent.writingIntent(with: final, options: .forReplacing)
                    let completed = DispatchSemaphore(value: 0)
                    let result = Mutex<Result<Committed, any Error>?>(nil)
                    NSFileCoordinator(filePresenter: nil).coordinate(with: reads + [write], queue: OperationQueue()) {
                        error in
                        result.withLock { outcome in
                            outcome = Result {
                                if let error { throw error }
                                for read in reads {
                                    guard let stamp = sources[read.url], stamp.matchesIdentity(read.url.path) else {
                                        throw Failure.changedSinceScan
                                    }
                                }
                                try Task.checkCancellation()
                                if let attributeSource {
                                    guard sources[attributeSource] != nil else { throw Failure.changedSinceScan }
                                    try FinderAttributes(
                                        of: attributeSource, keepingDescriptions: !output.hidesSourceContent
                                    ).apply(to: output.url)
                                }
                                if cancellation.withLock({ $0 }) { throw CancellationError() }
                                try publishExclusive(output.url, to: write.url)
                                return Committed(output: write.url, stamp: outputStamp(of: write.url))
                            }
                        }
                        completed.signal()
                    }
                    completed.wait()
                    do {
                        return try result.withLock {
                            guard let outcome = $0 else { throw EngineError.commitFailed("Coordination did not run") }
                            return try outcome.get()
                        }
                    } catch Failure.destinationOccupied {
                        continue
                    }
                }
            }
        } onCancel: {
            cancellation.withLock { $0 = true }
        }
    }

    func organize(
        _ plan: OrganizationMovePlan,
        createdFolder: (OrganizationFolderRecord) throws -> Void,
        beforeMove: (OrganizationMoveRecord) throws -> Void
    ) throws -> OrganizationMoveRecord {
        try Self.namingLock.withLock { _ in
            try OrganizationSafety.validate(plan)
            var directory = plan.root
            for component in plan.category.split(separator: "/") {
                let child = directory.appending(path: String(component), directoryHint: .isDirectory)
                try coordinate(writing: child, options: .forReplacing) { location in
                    try Task.checkCancellation()
                    try OrganizationSafety.validateDirectories(
                        to: directory, root: plan.root, identity: plan.rootIdentity)
                    if mkdir(location.path, 0o755) == 0 {
                        let record = OrganizationFolderRecord(
                            root: plan.root, rootIdentity: plan.rootIdentity,
                            url: location, identity: try OrganizationIdentity(of: location, directory: true))
                        try synchronizeOrganizationDirectory(directory)
                        try createdFolder(record)
                    } else if errno == EEXIST {
                        _ = try OrganizationIdentity(of: location, directory: true)
                    } else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    try OrganizationSafety.validateDirectories(
                        to: location, root: plan.root, identity: plan.rootIdentity)
                }
                directory = child
            }
            var nextCandidate = 1
            while true {
                let destination = try AvailableName.url(
                    for: plan.proposedName, in: directory, nextCandidate: &nextCandidate)
                do {
                    return try coordinate(replacing: plan.source, destination: destination, sourceOptions: .forMoving) {
                        source, target in
                        try Task.checkCancellation()
                        try OrganizationSafety.validate(plan)
                        try OrganizationSafety.validateDirectories(
                            to: directory, root: plan.root, identity: plan.rootIdentity)
                        guard source == plan.source, target == destination,
                            plan.sourceStamp.matchesIdentity(source.path)
                        else { throw Failure.changedSinceScan }
                        let record = OrganizationMoveRecord(
                            root: plan.root, rootIdentity: plan.rootIdentity,
                            from: source, to: target, stamp: plan.sourceStamp, category: plan.category)
                        try beforeMove(record)
                        try OrganizationSafety.validate(plan)
                        try OrganizationSafety.validateDirectories(
                            to: directory, root: plan.root, identity: plan.rootIdentity)
                        try publishExclusive(source, to: target)
                        try synchronizeOrganizationDirectory(directory)
                        try synchronizeOrganizationDirectory(source.deletingLastPathComponent())
                        return record
                    }
                } catch Failure.destinationOccupied {
                    continue
                }
            }
        }
    }

    private func synchronizeOrganizationDirectory(_ url: URL) throws {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { Darwin.close(descriptor) }
        guard fsync(descriptor) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    func rename(_ url: URL, to newName: String, requiresExactName: Bool = false) throws -> Committed {
        try Self.namingLock.withLock { _ in
            try Task.checkCancellation()
            let directory = url.deletingLastPathComponent()
            if try requiresExactName || Self.isCaseOnlyChange(from: url.lastPathComponent, to: newName, in: directory) {
                return try coordinate(
                    moving: url, to: directory.appending(path: newName), includingIdentity: true)
            }
            return try coordinatedMove(url, toAvailableNameIn: directory, named: newName, includingIdentity: true)
        }
    }

    /// Masked swaps and clones drop original access.
    private static func copyAccess(from original: URL, to copy: URL, modeBits: mode_t) throws {
        let metadata = try entryMetadata(of: original)
        if try entryMetadata(of: copy).st_gid != metadata.st_gid {
            guard chown(copy.path, uid_t.max, metadata.st_gid) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        guard chmod(copy.path, metadata.st_mode & modeBits) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let acl: acl_t
        if let originalACL = acl_get_file(original.path, ACL_TYPE_EXTENDED) {
            acl = originalACL
        } else {
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard let acquired = acl_get_file(copy.path, ACL_TYPE_EXTENDED) else {
                guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                return
            }
            acl_free(UnsafeMutableRawPointer(acquired))
            guard let empty = acl_init(0) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOMEM) }
            acl = empty
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        guard acl_set_file(copy.path, ACL_TYPE_EXTENDED, acl) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    static func directoryMetadata(of directory: URL) throws -> stat {
        let directoryStat = try entryMetadata(of: directory)
        guard directoryStat.st_mode & S_IFMT == S_IFDIR else {
            throw EngineError.invalidInput(.malformed("Creation destination is not a folder"))
        }
        return directoryStat
    }

    private static func entryMetadata(of url: URL) throws -> stat {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return metadata
    }

    private static func entryExistsNoFollow(_ path: String) throws -> Bool {
        var metadata = stat()
        if lstat(path, &metadata) == 0 { return true }
        if errno == ENOENT { return false }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// `nil` after a permanent delete.
    func remove(_ url: URL, permanently: Bool, condition: RemovalCondition? = nil) throws -> Trashed? {
        try Self.namingLock.withLock { _ in
            try Task.checkCancellation()
            switch condition {
            case .duplicate(let kept):
                do {
                    return try coordinate(reading: kept, writing: url, options: .forDeleting) { retained, target in
                        let key: Set<URLResourceKey> = [.fileResourceIdentifierKey]
                        let retainedID = try retained.resourceValues(forKeys: key).fileResourceIdentifier
                        let targetID = try target.resourceValues(forKeys: key).fileResourceIdentifier
                        guard retainedID?.isEqual(targetID) == false,
                            FileManager.default.contentsEqual(atPath: retained.path, andPath: target.path)
                        else { throw Failure.changedSinceScan }
                        return try removeCoordinated(target, permanently: permanently)
                    }
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
                {
                    throw Failure.changedSinceScan
                }
            case .emptyFolder(let settings):
                return try coordinate(writing: url, options: .forDeleting) { target in
                    guard try EmptyFolderScanner.isEmpty(target, settings: settings) else {
                        throw Failure.changedSinceScan
                    }
                    return try removeCoordinated(target, permanently: permanently)
                }
            case nil:
                return try coordinate(writing: url, options: .forDeleting) {
                    try removeCoordinated($0, permanently: permanently)
                }
            }
        }
    }

    private func removeCoordinated(_ url: URL, permanently: Bool) throws -> Trashed? {
        try Task.checkCancellation()
        if permanently {
            try FileManager.default.removeItem(at: url)
            return nil
        }
        return try trashForHistory(url)
    }

    private func trashForHistory(_ url: URL) throws -> Trashed {
        let trashed = try trashCoordinated(url)
        do {
            return Trashed(url: trashed, stamp: try FileStamp(of: trashed, includingIdentity: true))
        } catch {
            logger.error(
                "Trash stamp unavailable: \(error.localizedDescription, privacy: .private)"
            )
            return Trashed(url: trashed, stamp: nil)
        }
    }

    private func trashCoordinated(_ url: URL) throws -> URL {
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        guard let trashed else { throw EngineError.commitFailed("Trash returned no location") }
        return trashed as URL
    }

    func undo(_ record: CommitRecord) async -> UndoOutcome {
        let cancellation = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            undoCoordinated(record, cancellation: cancellation)
        } onCancel: {
            cancellation.withLock { $0 = true }
        }
    }

    private func undoCoordinated(
        _ record: CommitRecord, cancellation: OSAllocatedUnfairLock<Bool>
    ) -> UndoOutcome {
        do {
            return try Self.namingLock.withLock { _ in
                switch record {
                case .organized(let move):
                    return try coordinateUndo(paths: [move.from.path, move.to.path], cancellation: cancellation) {
                        urls, checkCancellation in
                        guard move.rootIdentity.matches(move.root, directory: true),
                            move.stamp.matchesIdentity(urls[1].path)
                        else {
                            return .skipped(.undoOutputChanged, path: move.to.path)
                        }
                        try OrganizationSafety.validateDirectories(
                            to: urls[0].deletingLastPathComponent(),
                            root: move.root, identity: move.rootIdentity)
                        try OrganizationSafety.validateDirectories(
                            to: urls[1].deletingLastPathComponent(),
                            root: move.root, identity: move.rootIdentity)
                        try checkCancellation()
                        do { try publishExclusive(urls[1], to: urls[0]) } catch Failure.destinationOccupied {
                            return .skipped(.undoOriginalOccupied, path: move.from.path)
                        }
                        try synchronizeOrganizationDirectory(urls[0].deletingLastPathComponent())
                        try synchronizeOrganizationDirectory(urls[1].deletingLastPathComponent())
                        return .restored
                    }
                case .organizationFolder(let folder):
                    return try coordinateUndo(paths: [folder.url.path], cancellation: cancellation) {
                        urls, checkCancellation in
                        guard folder.rootIdentity.matches(folder.root, directory: true),
                            folder.identity.matches(urls[0], directory: true)
                        else {
                            return .skipped(.undoOutputChanged, path: folder.url.path)
                        }
                        try OrganizationSafety.validateDirectories(
                            to: urls[0], root: folder.root, identity: folder.rootIdentity)
                        try checkCancellation()
                        guard rmdir(urls[0].path) == 0 else {
                            if errno == ENOTEMPTY { return .skipped(.undoOutputChanged, path: folder.url.path) }
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        return .restored
                    }
                case .extractedInPlace(let output):
                    return .skipped(.undoOutputChanged, path: output)
                case .replaced(let original, let trashed, let output, let stamp, let trashStamp):
                    return try coordinateUndo(paths: [original, trashed, output], cancellation: cancellation) {
                        urls, checkCancellation in
                        let originalURL = urls[0]
                        let trashedURL = urls[1]
                        let outputURL = urls[2]

                        guard let trashStamp, trashStamp.matchesIdentity(trashedURL.path) else {
                            return .skipped(.undoTrashItemMissing, path: original)
                        }
                        guard let stamp, stamp.matches(outputURL.path) else {
                            return .skipped(.undoOutputChanged, path: output)
                        }
                        let caseOnly = try Self.isCaseOnlyChange(
                            from: originalURL.path, to: outputURL.path, in: originalURL.deletingLastPathComponent())
                        if outputURL != originalURL, !caseOnly,
                            try Self.entryExistsNoFollow(originalURL.path)
                        {
                            return .skipped(.undoOriginalOccupied, path: original)
                        }
                        try checkCancellation()
                        let trashedOutput = try trashCoordinated(outputURL)
                        do {
                            try publishExclusive(trashedURL, to: originalURL)
                        } catch {
                            try publishExclusive(trashedOutput, to: outputURL)
                            throw error
                        }
                        return .restored
                    }
                case .derived(let output, let stamp):
                    return try coordinateUndo(paths: [output], cancellation: cancellation) { urls, checkCancellation in

                        guard let stamp, stamp.matches(urls[0].path) else {
                            return .skipped(.undoOutputChanged, path: output)
                        }
                        try checkCancellation()
                        _ = try trashCoordinated(urls[0])
                        return .restored
                    }
                case .renamed(let from, let to, let stamp):
                    return try coordinateUndo(paths: [from, to], cancellation: cancellation) {
                        urls, checkCancellation in

                        guard let stamp, stamp.matches(urls[1].path) else {
                            return .skipped(.undoOutputChanged, path: to)
                        }
                        let caseOnly = try Self.isCaseOnlyChange(
                            from: urls[0].path, to: urls[1].path, in: urls[0].deletingLastPathComponent())
                        if !caseOnly, try Self.entryExistsNoFollow(urls[0].path) {
                            return .skipped(.undoOriginalOccupied, path: from)
                        }
                        try checkCancellation()
                        let parent = urls[0].deletingLastPathComponent()
                        guard let resolved = realpath(parent.path, nil) else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        free(resolved)
                        if caseOnly {
                            try FileManager.default.moveItem(at: urls[1], to: urls[0])
                        } else {
                            do { try publishExclusive(urls[1], to: urls[0]) } catch Failure.destinationOccupied {
                                return .skipped(.undoOriginalOccupied, path: from)
                            }
                        }
                        return .restored
                    }
                case .removed(let original, let trashed, let trashStamp):
                    return try coordinateUndo(paths: [original, trashed], cancellation: cancellation) {
                        urls, checkCancellation in

                        guard let trashStamp, trashStamp.matchesIdentity(urls[1].path) else {
                            return .skipped(.undoTrashItemMissing, path: original)
                        }
                        guard try !Self.entryExistsNoFollow(urls[0].path) else {
                            return .skipped(.undoOriginalOccupied, path: original)
                        }
                        try checkCancellation()
                        do { try publishExclusive(urls[1], to: urls[0]) } catch Failure.destinationOccupied {
                            return .skipped(.undoOriginalOccupied, path: original)
                        }
                        return .restored
                    }
                }
            }
        } catch {
            let path: String
            switch record {
            case .replaced(_, let trashed, _, _, _), .removed(_, let trashed, _): path = trashed
            case .derived(let output, _), .extractedInPlace(let output): path = output
            case .renamed(_, let to, _): path = to
            case .organized(let move): path = move.to.path
            case .organizationFolder(let folder): path = folder.url.path
            }
            return .failed(EngineError.wrapping(error, path: path, otherwise: EngineError.commitFailed), path: path)
        }
    }

    private func coordinateUndo(
        paths: [String], cancellation: OSAllocatedUnfairLock<Bool>,
        _ body: @escaping @Sendable ([URL], @Sendable () throws -> Void) throws -> UndoOutcome
    ) throws -> UndoOutcome {
        var intents: [NSFileAccessIntent] = []
        let references = paths.map { path in
            if let existing = intents.first(where: { $0.url.path == path }) { return existing }
            let intent = NSFileAccessIntent.writingIntent(
                with: URL(fileURLWithPath: path), options: .forReplacing)
            intents.append(intent)
            return intent
        }
        let completed = DispatchSemaphore(value: 0)
        let result = Mutex<Result<UndoOutcome, any Error>?>(nil)
        let queue = OperationQueue()
        NSFileCoordinator(filePresenter: nil).coordinate(with: intents, queue: queue) { error in
            result.withLock { outcome in
                outcome = Result {
                    if let error { throw error }
                    return try body(references.map(\.url)) {
                        try Task.checkCancellation()
                        if cancellation.withLock({ $0 }) { throw CancellationError() }
                    }
                }
            }
            completed.signal()
        }
        completed.wait()
        return try result.withLock { outcome in
            guard let outcome else { throw EngineError.commitFailed("Coordination did not run") }
            return try outcome.get()
        }
    }

    static func isCaseOnlyChange(from oldName: String, to newName: String, in directory: URL) throws -> Bool {
        guard oldName != newName, oldName.lowercased() == newName.lowercased() else { return false }
        let values = try directory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        return values.volumeSupportsCaseSensitiveNames == false
    }

    private func coordinatedMove(
        _ source: URL, toAvailableNameIn directory: URL, named name: String, includingIdentity: Bool = false
    ) throws -> Committed {
        var nextCandidate = 1
        while true {
            try Task.checkCancellation()
            let destination = try AvailableName.url(for: name, in: directory, nextCandidate: &nextCandidate)
            do {
                return try coordinate(
                    moving: source, to: destination, includingIdentity: includingIdentity, retryOnCollision: true)
            } catch Failure.destinationOccupied {
                continue
            }
        }
    }

    private func publishExclusive(_ source: URL, to destination: URL, allowingCopy: Bool = false) throws {
        if renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return }
        let failure = errno
        if failure == EEXIST { throw Failure.destinationOccupied }
        if failure == EXDEV, allowingCopy {
            do { try FileManager.default.moveItem(at: source, to: destination) } catch let error as CocoaError
                where error.code == .fileWriteFileExists
            { throw Failure.destinationOccupied }
            return
        }
        guard failure == ENOTSUP || failure == EOPNOTSUPP else {
            throw EngineError.wrapping(
                POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO), path: destination.path,
                otherwise: EngineError.commitFailed)
        }
        let directory = try Self.entryMetadata(of: source).st_mode & S_IFMT == S_IFDIR
        var reserved: stat?
        var descriptor: Int32 = -1
        defer { if descriptor >= 0 { Darwin.close(descriptor) } }
        do {
            if directory {
                guard mkdir(destination.path, S_IRWXU) == 0 else {
                    if errno == EEXIST { throw Failure.destinationOccupied }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                reserved = try Self.entryMetadata(of: destination)
                guard reserved.map({ $0.st_mode & S_IFMT == S_IFDIR }) == true else {
                    throw Failure.destinationOccupied
                }
                descriptor = open(destination.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            } else {
                descriptor = open(
                    destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
            }
            guard descriptor >= 0 else {
                if [EEXIST, ENOTDIR, ELOOP, ENOENT].contains(errno) { throw Failure.destinationOccupied }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var opened = stat()
            guard fstat(descriptor, &opened) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if let reserved, reserved.st_dev != opened.st_dev || reserved.st_ino != opened.st_ino {
                throw Failure.destinationOccupied
            }
            reserved = opened
            guard try reservationMatches(destination, expected: opened) else { throw Failure.destinationOccupied }
            if Darwin.rename(source.path, destination.path) == 0 { return }
            if [EEXIST, ENOTEMPTY, EISDIR, ENOTDIR].contains(errno) { throw Failure.destinationOccupied }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        } catch {
            if let reserved {
                do {
                    if try reservationMatches(destination, expected: reserved) {
                        let removed = directory ? rmdir(destination.path) : unlink(destination.path)
                        if removed != 0, errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    }
                } catch {
                    logger.error(
                        "Publication reservation cleanup failed: \(error.localizedDescription, privacy: .private)")
                }
            }
            if let failure = error as? Failure { throw failure }
            throw EngineError.wrapping(error, path: destination.path, otherwise: EngineError.commitFailed)
        }
    }

    private func reservationMatches(_ url: URL, expected: stat) throws -> Bool {
        let current: stat
        do { current = try Self.entryMetadata(of: url) } catch let error as POSIXError where error.code == .ENOENT {
            return false
        }
        guard current.st_dev == expected.st_dev, current.st_ino == expected.st_ino,
            current.st_mode & S_IFMT == expected.st_mode & S_IFMT
        else { return false }
        if current.st_mode & S_IFMT == S_IFDIR {
            return try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty
        }
        return current.st_size == 0
    }

    private func cloneOrCopy(_ source: URL, to destination: URL) throws {
        if clonefile(source.path, destination.path, UInt32(CLONE_ACL)) == 0 { return }
        guard errno == ENOTSUP || errno == EXDEV else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try FileManager.default.copyItem(at: source, to: destination)
    }

    private func coordinate<Value>(
        writing url: URL,
        options: NSFileCoordinator.WritingOptions,
        _ body: (URL) throws -> Value
    ) throws -> Value {
        var coordinationError: NSError?
        var result: Result<Value, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: url, options: options, error: &coordinationError
        ) {
            target in
            result = Result { try body(target) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw EngineError.commitFailed("Coordination did not run") }
        return try result.get()
    }

    private func coordinate<Value>(
        replacing original: URL, destination: URL, sourceOptions: NSFileCoordinator.WritingOptions = .forReplacing,
        _ body: (URL, URL) throws -> Value
    ) throws -> Value {
        if original == destination {
            return try coordinate(writing: original, options: .forReplacing) { try body($0, $0) }
        }
        var coordinationError: NSError?
        var result: Result<Value, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: original, options: sourceOptions,
            writingItemAt: destination, options: .forReplacing, error: &coordinationError
        ) { target, final in
            result = Result { try body(target, final) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw EngineError.commitFailed("Coordination did not run") }
        return try result.get()
    }

    private func coordinate<Value>(
        reading retained: URL, writing target: URL, options: NSFileCoordinator.WritingOptions,
        _ body: (URL, URL) throws -> Value
    ) throws -> Value {
        var coordinationError: NSError?
        var result: Result<Value, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: retained, options: .withoutChanges,
            writingItemAt: target, options: options, error: &coordinationError
        ) { retained, target in
            result = Result {
                try Task.checkCancellation()
                return try body(retained, target)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw EngineError.commitFailed("Coordination did not run") }
        return try result.get()
    }

    private func coordinate(
        moving source: URL, to destination: URL,
        includingIdentity: Bool = false, retryOnCollision: Bool = false
    ) throws -> Committed {
        var coordinationError: NSError?
        var result: Result<Committed, any Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: source,
            options: .forMoving,
            writingItemAt: destination,
            options: .forReplacing,
            error: &coordinationError
        ) { from, to in
            result = Result {
                try Task.checkCancellation()
                if try Self.isCaseOnlyChange(from: from.path, to: to.path, in: to.deletingLastPathComponent()) {
                    try FileManager.default.moveItem(at: from, to: to)
                } else {
                    do { try publishExclusive(from, to: to, allowingCopy: true) } catch Failure.destinationOccupied
                        where !retryOnCollision
                    {
                        throw CocoaError(.fileWriteFileExists)
                    }
                }
                return Committed(output: to, stamp: outputStamp(of: to, includingIdentity: includingIdentity))
            }
        }
        if let coordinationError {
            if retryOnCollision, result == nil, coordinationError.domain == NSCocoaErrorDomain,
                coordinationError.code == NSFileWriteFileExistsError
            {
                throw Failure.destinationOccupied
            }
            throw coordinationError
        }
        guard let result else { throw EngineError.commitFailed("Coordination did not run") }
        return try result.get()
    }
}

/// Finder-style ` (2)` suffixes.
enum AvailableName {
    private static let compoundExtensions = ["tar.gz", "tar.bz2", "tar.xz", "tar.zst"]

    static func url(for name: String, in directory: URL) throws -> URL {
        var nextCandidate = 1
        return try url(for: name, in: directory, nextCandidate: &nextCandidate)
    }

    static func url(for name: String, in directory: URL, nextCandidate: inout Int) throws -> URL {
        directory.appending(
            path: try available(name, nextCandidate: &nextCandidate) { candidate in
                try Task.checkCancellation()
                let path = directory.appending(path: candidate).path
                var metadata = stat()
                if lstat(path, &metadata) == 0 { return true }
                if errno == ENOENT { return false }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path])
            })
    }

    static func available(_ name: String, isTaken: (String) throws -> Bool) rethrows -> String {
        var nextCandidate = 1
        return try available(name, nextCandidate: &nextCandidate, isTaken: isTaken)
    }

    private static func available(
        _ name: String, nextCandidate: inout Int, isTaken: (String) throws -> Bool
    ) rethrows -> String {
        let (base, pathExtension) = split(name)
        while true {
            let candidate = nextCandidate == 1 ? base : "\(base) (\(nextCandidate))"
            nextCandidate += 1
            let numbered = pathExtension.isEmpty ? candidate : "\(candidate).\(pathExtension)"
            if try !isTaken(numbered) { return numbered }
        }
    }

    static func split(_ name: String) -> (base: String, pathExtension: String) {
        let lowercased = name.lowercased()
        if let compound = compoundExtensions.first(where: { lowercased.hasSuffix(".\($0)") }) {
            let base = String(name.dropLast(compound.count + 1))
            return (base, String(name.suffix(compound.count)))
        }
        return ((name as NSString).deletingPathExtension, (name as NSString).pathExtension)
    }

    static func checkedName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".." && !name.contains("\u{0}")
    }
}
