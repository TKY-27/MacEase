import Darwin
import Foundation
import MenuCatalog
import Synchronization
import os

public enum ItemOutcome: Equatable, Sendable {
    case succeeded(outputs: [URL], warnings: [ItemWarning])
    case skipped(SkipReason)
    case failed(EngineError)
}

public struct BatchOutcome: Sendable {
    public let batchID: UUID
    public let operation: OperationID
    public let inputs: [[URL]]
    public let outcomes: [ItemOutcome]
    public let clipboardText: String?
    public let reportText: String?
    public let record: BatchRecord?
    public let historyFailed: Bool
    public var historyError: EngineError? { historyFailed ? .historyPersistenceFailed : nil }
    public let details: [ItemDetails]
    // History can be cleared mid-download.
    public internal(set) var downloadCommits: [CommitRecord] = []

    public var wasCancelled: Bool { outcomes.contains(.failed(.cancelled)) }
}

public enum BatchProgressReporting: Sendable {
    case everyUpdate, activity
}

public struct ProgressThrottle: Sendable {
    private var lastFraction = -1.0
    private var lastMilestone = -1
    private static let minimumStep = 0.01

    public init() {}

    public mutating func accepts(_ fraction: Double, milestone: Int = 0) -> Bool {
        guard
            fraction - lastFraction >= Self.minimumStep || fraction < lastFraction
                || (fraction >= 1 && lastFraction < 1) || milestone != lastMilestone
        else { return false }
        lastFraction = fraction
        lastMilestone = milestone
        return true
    }
}

public struct BatchProgress: Sendable {
    public let fraction: Double
    public let sequence: UInt64
    public let stageFractions: [Double?]
    public var currentFileFraction: Double? { currentItem.flatMap { stageFractions[$0] } }
    public let completedItems: Int
    /// An unfinished item, preferring one already started.
    public let currentItem: Int?
    public let itemPhases: [ItemPhase]
    public let itemOutcomes: [ItemOutcome?]
    public let downloadStamps: [Int: [URL: FileStamp]]
    public let elapsedSeconds: [Double]
}

public final class JobEngine: Sendable {
    public let history: HistoryStore
    public let staging: StagingArea
    public let hatchExtractions: HatchExtractionStore
    private let cpuGate: LaneGate
    private let hardwareVideoGate = LaneGate(width: 1)
    private let downloadGate = LaneGate(width: 2)
    private let downloadProcessingGate = LaneGate(width: 2)
    private let committer = FileCommitter()
    private let logger = Logger(category: "jobs")

    public convenience init(supportDirectory: URL, concurrency: Int, hatchExtractions: HatchExtractionStore? = nil)
        throws
    {
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        self.init(
            history: HistoryStore(supportDirectory: supportDirectory), concurrency: concurrency,
            hatchExtractions: hatchExtractions)
    }

    init(history: HistoryStore, concurrency: Int, hatchExtractions: HatchExtractionStore? = nil) {
        self.history = history
        staging = history.staging
        self.hatchExtractions = hatchExtractions ?? HatchExtractionStore(supportDirectory: staging.supportDirectory)
        cpuGate = LaneGate(width: concurrency)
    }

    public func undo(_ id: UUID) async throws -> [UndoOutcome] {
        try await history.undo(id)
    }

    public func prepareForTermination() async throws {
        try await history.prepareForTermination()
    }

    public func setConcurrency(_ width: Int) async {
        await cpuGate.setWidth(width)
    }

    public func saveReport(_ text: String, to destination: URL, operation: OperationID) async -> BatchOutcome {
        let workItem = WorkItem(inputs: []) { context in
            let name = destination.lastPathComponent
            guard destination.isFileURL, AvailableName.checkedName(name) else {
                throw EngineError.invalidInput(.malformed(destination.absoluteString))
            }
            let staged = try context.stagingURL(for: destination.deletingLastPathComponent(), name: name)
            try Data(text.utf8).write(to: staged)
            return .derived(
                nextTo: destination,
                outputs: [StagedFile(url: staged, name: name, check: .text(.utf8))])
        }
        return await run(Batch(operation: operation, items: [workItem]), settings: Settings()) { _ in }
    }

    public func saveReport(_ analysis: FolderAnalysis, as format: AnalysisExportFormat, to destination: URL)
        async throws -> BatchOutcome
    {
        await saveReport(try analysis.serialized(as: format), to: destination, operation: .folderAnalyze)
    }

    private struct ItemResultSummary: Sendable {
        let index: Int
        let inputs: [URL]
        let outcome: ItemOutcome
        let text: (String, TextDestination)?
        let details: ItemDetails
        let failedRename: URL?

        func renameResults() -> [Self] {
            inputs.enumerated().map { position, source in
                let result: ItemOutcome
                var detail = ItemDetails()
                detail.elapsedSeconds = details.elapsedSeconds
                detail.inputStamps[source] = details.inputStamps[source]
                if case .succeeded(let outputs, let warnings) = outcome {
                    let destination = outputs[position]
                    result = .succeeded(outputs: [destination], warnings: warnings)
                    detail.outputStamps[destination] = details.outputStamps[destination]
                } else if let failedRename, failedRename != source {
                    result = .failed(.renameGroupAborted)
                } else {
                    result = outcome
                }
                return Self(
                    index: position, inputs: [source], outcome: result, text: nil, details: detail, failedRename: nil)
            }
        }
    }

    /// Cancel the calling task to stop.
    public func run(
        _ batch: Batch,
        settings: Settings,
        progress: @escaping @Sendable (BatchProgress) -> Void
    ) async -> BatchOutcome {
        await run(batch, settings: settings, reporting: .everyUpdate, progress: progress)
    }

    public func run(
        _ batch: Batch, settings: Settings, reporting: BatchProgressReporting,
        progress: @escaping @Sendable (BatchProgress) -> Void
    ) async -> BatchOutcome {
        await history.beginBatch(batch.id)
        let tracker = BatchTracker(itemCount: batch.items.count, reporting: reporting)
        let nestedSelection =
            batch.operation == .folderRename && batch.items.count > 1
            && RenameRules.nestedTarget(in: batch.items.flatMap(\.inputs)) != nil
        let grouped = await withTaskGroup(of: ItemResultSummary.self) { group in
            for (index, workItem) in batch.items.enumerated() {
                group.addTask {
                    let context = ItemContext(
                        settings: settings, staging: self.staging,
                        hatchExtractions: workItem.extractionSessionID.map {
                            HatchExtractionStore(store: self.hatchExtractions, sessionID: $0)
                        } ?? self.hatchExtractions,
                        omittedStreams: workItem.omittedStreams,
                        downloadSlots: workItem.lane == .download
                            ? (self.downloadGate, self.downloadProcessingGate) : nil,
                        phase: { tracker.phase(index, phase: $0, report: progress) }
                    ) { fraction in
                        tracker.update(index, fraction: fraction, report: progress)
                    }
                    let started = Date()
                    var failedRename: URL?
                    let result: (ItemOutcome, (String, TextDestination)?)
                    if nestedSelection {
                        result = (.failed(.nestedRenameTargets), nil)
                    } else {
                        result = await self.perform(
                            workItem, of: batch, context: context, tracker: tracker, failedRename: &failedRename)
                    }
                    let (outcome, text) = result
                    var details = context.details
                    tracker.finish(
                        index, outcome: outcome,
                        downloadStamps: batch.operation == .folderDownloadMedia ? details.outputStamps : [:],
                        report: progress)
                    details.elapsedSeconds = Date().timeIntervalSince(started)
                    return ItemResultSummary(
                        index: index, inputs: workItem.inputs, outcome: outcome, text: text, details: details,
                        failedRename: failedRename)
                }
            }
            var collected: [ItemResultSummary] = []
            for await summary in group { collected.append(summary) }
            return collected.sorted { $0.index < $1.index }
        }
        do {
            try await history.flush()
        } catch {
            tracker.markHistoryFailed()
            logger.error(
                "History write failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public): \(error.localizedDescription, privacy: .private)"
            )
        }

        await history.endBatch(batch.id)
        let summaries =
            batch.operation == .folderRename
            ? grouped.flatMap { batch.items[$0.index].reportsIndividualRenames ? $0.renameResults() : [$0] }
            : grouped
        let texts = summaries.compactMap(\.text)
        let clipboard = texts.filter { $0.1 == .clipboard }.map(\.0)
        let reports = texts.filter { $0.1 == .report }.map(\.0)
        let showsReport = !reports.isEmpty || (batch.reportsMultipleTexts && clipboard.count > 1)
        return BatchOutcome(
            batchID: batch.id,
            operation: batch.operation,
            inputs: summaries.map(\.inputs),
            outcomes: summaries.map(\.outcome),
            clipboardText: clipboard.isEmpty ? nil : clipboard.joined(separator: "\n"),
            reportText: showsReport ? (reports.isEmpty ? clipboard : reports).joined(separator: "\n") : nil,
            record: await history.records.last { $0.id == batch.id },
            historyFailed: tracker.historyFailed,
            details: summaries.map(\.details),
            downloadCommits: tracker.downloadCommits
        )
    }

    private func produce(_ workItem: WorkItem, context: ItemContext) async throws -> ItemResult {
        do {
            return try await workItem.body(context)
        } catch EngineError.invalidInput(.unpreservedStreams(let streams)) {
            guard workItem.unpreservedStreams.permitsAutomaticOmission,
                !streams.isEmpty, context.canContinueBeforeEncoding
            else { throw EngineError.invalidInput(.unpreservedStreams(streams)) }
            let stamps = context.details.inputStamps
            try validateContinuationInputs(workItem, stamps: stamps)
            let savesNewFile = try await workItem.savesNewFile(context: context)
            try validateContinuationInputs(workItem, stamps: stamps)
            guard savesNewFile else { throw EngineError.invalidInput(.unpreservedStreams(streams)) }
            context.omitStreams(Set(streams))
            let result = try await workItem.body(context)
            if case .replace = result, workItem.newFileNaming == nil, !context.usedFallbackInput {
                throw EngineError.invalidInput(.unpreservedStreams(streams))
            }
            for (input, stamp) in stamps { try ActivitySession.validate(input, stamp: stamp) }
            context.warnStreamsOmitted(streams)
            return result
        }
    }

    private func validateContinuationInputs(_ workItem: WorkItem, stamps: [URL: FileStamp]) throws {
        try Task.checkCancellation()
        for input in workItem.inputs {
            guard let stamp = stamps[input] else { throw ActivityAvailability.unavailable }
            if try input.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                throw FileCommitter.Failure.changedSinceScan
            }
            do {
                try ActivitySession.validate(input, stamp: stamp)
            } catch ActivityAvailability.changed {
                try Task.checkCancellation()
                throw FileCommitter.Failure.changedSinceScan
            }
        }
    }

    private func perform(
        _ workItem: WorkItem,
        of batch: Batch,
        context: ItemContext,
        tracker: BatchTracker,
        failedRename: inout URL?
    ) async -> (ItemOutcome, (String, TextDestination)?) {
        let gate: LaneGate
        switch workItem.lane {
        case .cpu: gate = cpuGate
        case .hardwareVideo: gate = hardwareVideoGate
        case .download: gate = downloadGate
        }
        var currentGate: LaneGate { context.processingDownload ? downloadProcessingGate : gate }
        let path = workItem.inputs.first?.path ?? ""
        defer { context.removeStaging() }
        let result: ItemResult
        var commitsInPlace = false
        var inputStamps: [URL: FileStamp] = [:]
        do {
            try await gate.acquire()
            do {
                context.phase(.preparing)
                if let expected = workItem.requiredInputStamps {
                    inputStamps = expected
                    context.recordInputs(expected)
                    for input in workItem.inputs {
                        guard let stamp = expected[input] else { throw ActivityAvailability.unavailable }
                        try ActivitySession.validate(input, stamp: stamp)
                    }
                }
                let scansInputs = !workItem.durableArchive && !workItem.managesInputStamps
                if scansInputs { try Self.downloadIfNeeded(workItem.inputs) }
                if workItem.requiredInputStamps == nil {
                    var identities: [URL: FileStamp] = [:]
                    for input in workItem.inputs where scansInputs {
                        var metadata = stat()
                        guard lstat(input.path, &metadata) == 0 else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        if metadata.st_mode & S_IFMT != S_IFDIR {
                            inputStamps[input] = FileStamp(fileStatus: metadata, includingIdentity: false)
                            identities[input] = FileStamp(fileStatus: metadata, includingIdentity: true)
                        }
                    }
                    context.recordInputs(identities)
                }
                if workItem.durableArchive { try await history.prepareForExtraction() }
                result = try await produce(workItem, context: context)
                if context.omittedStreams != workItem.omittedStreams { inputStamps = context.details.inputStamps }
                if case .hatchExtraction = result {
                    commitsInPlace = true
                } else if workItem.durableArchive {
                    inputStamps = context.details.inputStamps
                    guard workItem.inputs.allSatisfy({ inputStamps[$0] != nil }) else {
                        throw EngineError.unexpected("Archive fallback has no source identity")
                    }
                }
                await currentGate.release()
            } catch {
                await currentGate.release()
                throw error
            }
            if !commitsInPlace { try Task.checkCancellation() }
        } catch FileCommitter.Failure.changedSinceScan {
            return (.skipped(.changedSinceScan), nil)
        } catch {
            return (.failed(logged(EngineError.wrapping(error, path: path), batch: batch, workItem: workItem)), nil)
        }
        if commitsInPlace {
            return await Task.detached {
                await self.commitDurable(result, batch: batch, context: context, tracker: tracker)
            }.value
        }
        let needsCommit: Bool
        switch result {
        case .text, .skipped: needsCommit = false
        default: needsCommit = true
        }
        if needsCommit {
            do {
                try await history.commitGate.acquire()
            } catch {
                return (.failed(EngineError.wrapping(error, path: path)), nil)
            }
        }
        var records: [CommitRecord] = []
        let outcome: (ItemOutcome, (String, TextDestination)?)
        do {
            try await history.checkAcceptingWork()
            outcome = try await commit(
                result, newFileNaming: workItem.newFileNaming, fallbackNewFileNaming: workItem.fallbackNewFileNaming,
                inputs: workItem.inputs,
                inputStamps: inputStamps,
                context: context, batch: batch, tracker: tracker, records: &records)
        } catch let issue as FileCommitter.RenameIssue {
            failedRename = issue.source
            outcome = (issue.reason == .retryInputChanged ? .skipped(.changedSinceScan) : .failed(issue.reason), nil)
        } catch FileCommitter.Failure.changedSinceScan {
            outcome = (.skipped(.changedSinceScan), nil)
        } catch {
            let engineError = EngineError.wrapping(error, path: path, otherwise: EngineError.commitFailed)
            outcome = (.failed(logged(engineError, batch: batch, workItem: workItem)), nil)
        }
        if needsCommit {
            await recordCommits(&records, batch: batch, tracker: tracker)
            await history.commitGate.release()
        }
        return outcome
    }

    private func commitDurable(
        _ result: ItemResult, batch: Batch, context: ItemContext, tracker: BatchTracker
    ) async -> (ItemOutcome, (String, TextDestination)?) {
        guard case .hatchExtraction(let extraction) = result else {
            return (.failed(.unexpected("Invalid durable extraction result")), nil)
        }
        if extraction.paused { return (.failed(.cancelled), nil) }
        do {
            try await history.commitGate.acquire()
        } catch {
            return (.failed(EngineError.wrapping(error, path: extraction.output.path)), nil)
        }
        var records: [CommitRecord] = [.extractedInPlace(output: extraction.output.path)]
        await recordCommits(&records, batch: batch, tracker: tracker)
        await history.commitGate.release()
        return (.succeeded(outputs: [extraction.output], warnings: context.warnings), nil)
    }

    private func recordCommits(_ records: inout [CommitRecord], batch: Batch, tracker: BatchTracker) async {
        guard !records.isEmpty else { return }
        defer { records.removeAll(keepingCapacity: true) }
        if batch.operation == .folderDownloadMedia { tracker.trackDownloads(records) }
        do {
            try await history.record(
                records, batch: batch.id, operation: batch.operation)
        } catch {
            tracker.markHistoryFailed()
            logger.error(
                "History write failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public): \(error.localizedDescription, privacy: .private)"
            )
        }
    }

    private func recordOutput(_ url: URL, stamp: FileStamp?, context: ItemContext) {
        guard let stamp, stamp.size != nil, stamp.matches(url.path) else { return }
        do { context.recordOutput(url, stamp: try FileStamp(of: url, includingIdentity: true)) } catch {
            logger.error("Result identity unavailable: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func logged(_ error: EngineError, batch: Batch, workItem: WorkItem) -> EngineError {
        guard error != .cancelled else { return error }
        let pathExtension = workItem.inputs.first?.pathExtension ?? ""
        let operation = batch.operation.rawValue
        let detail = String(describing: error)
        logger.error(
            "\(operation, privacy: .public) failed on .\(pathExtension, privacy: .public): \(detail, privacy: .private)"
        )
        return error
    }

    private func settleFallback(
        _ result: ItemResult, newFileNaming: NewFileNaming?, context: ItemContext
    ) -> ItemResult {
        guard context.usedFallbackInput else { return result }
        switch result {
        case .replace(let original, let output):
            if context.settings.outputMode == .replace { context.warn(.keptAsNewFileForFormat) }
            let outputName = newFileNaming?.name(for: original, outputName: output.name) ?? output.name
            let named = StagedFile(
                url: output.url, name: outputName, check: output.check, hidesSourceContent: output.hidesSourceContent)
            return .derived(nextTo: original, outputs: [named])
        case .derived, .exported, .groupedDerived:
            if context.settings.outputMode == .replace { context.warn(.keptAsNewFileForFormat) }
            return result
        default:
            return result
        }
    }

    private func commit(
        _ result: ItemResult,
        newFileNaming: NewFileNaming?,
        fallbackNewFileNaming: NewFileNaming?,
        inputs: [URL],
        inputStamps: [URL: FileStamp],
        context: ItemContext,
        batch: Batch,
        tracker: BatchTracker,
        records: inout [CommitRecord]
    ) async throws -> (ItemOutcome, (String, TextDestination)?) {
        let settled = settleFallback(
            result, newFileNaming: newFileNaming ?? fallbackNewFileNaming, context: context)
        var outputs: [URL] = []
        switch settled {
        case .replace, .derived, .created, .exported, .groupedDerived: break
        default: context.phase(.saving)
        }
        switch settled {
        case .organize(let plan):
            let output = try await history.organize(plan, batch: batch)
            outputs.append(output)
        case .groupedDerived(let destination, let sources, let output):
            try await history.checkAcceptingCommits()
            let committed = try await committer.deriveGroup(
                output, destination: destination, sources: sources, attributeSource: inputs.first,
                phase: { context.phase($0) })
            records.append(.derived(output: committed.output.path, stamp: committed.stamp))
            outputs.append(committed.output)
            recordOutput(committed.output, stamp: committed.stamp, context: context)
        case .hatchExtraction:
            throw EngineError.unexpected("Durable extraction requires durable work")
        case .replace(let original, let output):
            try await history.checkAcceptingCommits()
            guard let expectedStamp = inputStamps[original] else {
                throw EngineError.commitFailed("Replacement original was not an input")
            }
            if let newFileNaming {
                let named = StagedFile(
                    url: output.url, name: newFileNaming.name(for: original, outputName: output.name),
                    check: output.check, hidesSourceContent: output.hidesSourceContent)
                let committed = try await committer.derive(
                    named, nextTo: original, expectedStamp: expectedStamp, phase: { context.phase($0) })
                records.append(.derived(output: committed.output.path, stamp: committed.stamp))
                outputs.append(committed.output)
                recordOutput(committed.output, stamp: committed.stamp, context: context)
                break
            }
            let cloneDirectory = try context.stagingDirectory(for: original)
            let replaced = try await committer.replace(
                original: original, with: output, cloneDirectory: cloneDirectory, expectedStamp: expectedStamp,
                phase: { context.phase($0) })
            if let trashed = replaced.trashed {
                records.append(
                    .replaced(
                        original: original.path, trashed: trashed.url.path, output: replaced.output.path,
                        stamp: replaced.stamp,
                        trashStamp: trashed.stamp)
                )
            } else {
                records.append(.derived(output: replaced.output.path, stamp: replaced.stamp))
            }
            if let warning = replaced.warning { context.warn(warning) }
            outputs.append(replaced.output)
            recordOutput(replaced.output, stamp: replaced.stamp, context: context)
        case .derived(let original, let staged):
            for file in staged {
                try await history.checkAcceptingCommits()
                let output = try await committer.derive(
                    file, nextTo: original, expectedStamp: inputStamps[original],
                    attributeSource: inputs.contains(original) ? original : nil, phase: { context.phase($0) })
                records.append(.derived(output: output.output.path, stamp: output.stamp))
                outputs.append(output.output)
                recordOutput(output.output, stamp: output.stamp, context: context)
                await recordCommits(&records, batch: batch, tracker: tracker)
            }
        case .created(let destination, let staged):
            try await history.checkAcceptingCommits()
            func recordCreated(_ output: FileCommitter.Committed) {
                records.append(.derived(output: output.output.path, stamp: output.stamp))
                // Paths can be reused after coordination.
                if let stamp = output.stamp, stamp.size != nil { context.recordOutput(output.output, stamp: stamp) }
            }
            let committed: [FileCommitter.Committed]
            do {
                committed = try await committer.create(
                    staged, in: destination, phase: { context.phase($0) }, progress: { context.progress($0) })
            } catch let failure as FileCommitter.CreationFailure {
                for output in failure.retained { recordCreated(output) }
                throw failure.reason
            }
            for output in committed {
                recordCreated(output)
                outputs.append(output.output)
            }
        case .exported(let source, let stamp, let destination, let staged, let preservingAttributes):
            for file in staged {
                try await history.checkAcceptingCommits()
                let output = try await committer.derive(
                    file, nextTo: destination, expectedStamp: stamp, attributeSource: source,
                    preservingAttributes: preservingAttributes, phase: { context.phase($0) })
                records.append(.derived(output: output.output.path, stamp: output.stamp))
                outputs.append(output.output)
                recordOutput(output.output, stamp: output.stamp, context: context)
                await recordCommits(&records, batch: batch, tracker: tracker)
            }
        case .sequentialRename(let plans):
            context.recordInputs(
                Dictionary(plans.map { ($0.source, $0.sourceStamp) }, uniquingKeysWith: { first, _ in first }))
            let committed = try await history.sequentialRename(plans, batch: batch)
            for renamed in committed {
                outputs.append(renamed.output)
                if let stamp = renamed.stamp { context.recordOutput(renamed.output, stamp: stamp) }
            }
        case .rename(let plans):
            try FileCommitter.validateRenameTargets(plans.map(\.url))
            for plan in plans {
                try Task.checkCancellation()
                guard AvailableName.checkedName(plan.newName) else {
                    throw EngineError.invalidInput(.malformed(plan.newName))
                }
                guard plan.newName != plan.url.lastPathComponent else { continue }
                try await history.checkAcceptingCommits()
                let renamed = try committer.rename(
                    plan.url, to: plan.newName, requiresExactName: batch.operation == .folderRename,
                    sourceStamp: plan.sourceStamp)
                records.append(
                    .renamed(
                        from: plan.url.path, to: renamed.output.path,
                        stamp: renamed.stamp))
                outputs.append(renamed.output)
                recordOutput(renamed.output, stamp: renamed.stamp, context: context)
                await recordCommits(&records, batch: batch, tracker: tracker)
            }
        case .trash(let urls, let permanently, let condition):
            for url in urls {
                try await history.checkAcceptingCommits()
                if let trashed = try committer.remove(url, permanently: permanently, condition: condition) {
                    records.append(.removed(original: url.path, trashed: trashed.url.path, trashStamp: trashed.stamp))
                    await recordCommits(&records, batch: batch, tracker: tracker)
                }
            }
        case .trashDuplicates(let removals):
            for removal in removals {
                for url in removal.removed {
                    try await history.checkAcceptingCommits()
                    if let trashed = try committer.remove(
                        url, permanently: false, condition: .duplicate(of: removal.kept))
                    {
                        records.append(
                            .removed(original: url.path, trashed: trashed.url.path, trashStamp: trashed.stamp))
                        await recordCommits(&records, batch: batch, tracker: tracker)
                    }
                }
            }
        case .text(let text, let destination):
            return (.succeeded(outputs: [], warnings: context.warnings), (text, destination))
        case .skipped(let reason):
            return (.skipped(reason), nil)
        }
        return (.succeeded(outputs: outputs, warnings: context.warnings), nil)
    }

    /// Coordination downloads dataless cloud files.
    static func downloadIfNeeded(_ urls: [URL]) throws {
        for url in urls {
            var metadata = stat()
            guard stat(url.path, &metadata) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard metadata.st_mode & S_IFMT == S_IFREG || metadata.st_mode & S_IFMT == S_IFDIR else {
                throw EngineError.invalidInput(.unsupportedFileType)
            }
            let path = url.path
            let mayBeCloud =
                (metadata.st_flags & UInt32(SF_DATALESS)) != 0
                || path.contains("/Mobile Documents/") || path.contains("/CloudStorage/")
            guard mayBeCloud else { continue }
            let values = try url.resourceValues(forKeys: [.isUbiquitousItemKey])
            guard values.isUbiquitousItem == true else { continue }
            var coordinationError: NSError?
            NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError)
            {
                _ in
            }
            if let coordinationError { throw coordinationError }
        }
    }
}

private final class BatchTracker: Sendable {
    private struct State {
        var phases: [ItemPhase]
        var outcomes: [ItemOutcome?]
        var downloadStamps: [Int: [URL: FileStamp]] = [:]
        var downloadCommits: [CommitRecord] = []
        var fractions: [Double?]
        var current: Int?
        var firstUnfinished = 0
        var completed = 0
        var sequence: UInt64 = 0
        var throttle = ProgressThrottle()
        var failedHistory = false

        mutating func setPhase(_ phase: ItemPhase, at index: Int) {
            fractions[index] = nil
            let previous = phases[index]
            guard previous != phase else { return }
            phases[index] = phase
            if phase == .finished {
                completed += 1
                if index == firstUnfinished {
                    while firstUnfinished < phases.count, phases[firstUnfinished] == .finished {
                        firstUnfinished += 1
                    }
                }
            }
            if previous == .finished {
                completed -= 1
                if index < firstUnfinished { firstUnfinished = index }
            }
            if current == index {
                if phase == .finished || phase == .queued {
                    var active: Int?
                    if firstUnfinished < phases.count {
                        for i in firstUnfinished..<phases.count {
                            let p = phases[i]
                            if p != .queued && p != .finished {
                                active = i
                                break
                            }
                        }
                    }
                    current = active ?? (firstUnfinished < phases.count ? firstUnfinished : nil)
                }
            } else if phase != .finished {
                guard let selected = current else {
                    current = index
                    return
                }
                let queued = phase == .queued
                let selectedQueued = phases[selected] == .queued
                if (selectedQueued && !queued) || (queued == selectedQueued && index < selected) { current = index }
            }
        }
    }
    private let state: Mutex<State>
    private let reporting: BatchProgressReporting
    private let started = Date()

    init(itemCount: Int, reporting: BatchProgressReporting) {
        self.reporting = reporting
        state = Mutex(
            State(
                phases: Array(repeating: .queued, count: itemCount), outcomes: Array(repeating: nil, count: itemCount),
                fractions: Array(repeating: nil, count: itemCount), current: itemCount == 0 ? nil : 0)
        )
    }

    func phase(_ index: Int, phase: ItemPhase, report: (BatchProgress) -> Void) {
        state.withLock {
            $0.setPhase(phase, at: index)
            snapshot(&$0, report: report)
        }
    }

    func finish(
        _ index: Int, outcome: ItemOutcome, downloadStamps: [URL: FileStamp], report: (BatchProgress) -> Void
    ) {
        state.withLock {
            $0.outcomes[index] = outcome
            if !downloadStamps.isEmpty { $0.downloadStamps[index] = downloadStamps }
            $0.setPhase(.finished, at: index)
            snapshot(&$0, report: report)
        }
    }

    func update(_ index: Int, fraction: Double?, report: (BatchProgress) -> Void) {
        state.withLock {
            if let fraction, fraction.isFinite, $0.phases[index] != .searching, $0.phases[index] != .finished {
                $0.fractions[index] = min(max(fraction, 0), 1)
            }
            snapshot(&$0, report: report)
        }
    }

    private func snapshot(_ state: inout State, report: (BatchProgress) -> Void) {
        state.sequence += 1
        let phases: [ItemPhase]
        let fractions: [Double?]
        let outcomes: [ItemOutcome?]
        switch reporting {
        case .everyUpdate:
            phases = state.phases
            fractions = state.fractions
            outcomes = state.outcomes
        case .activity:
            let current = state.current ?? -1
            let phaseCode = state.current.map { state.phases[$0].rawValue } ?? 0
            let milestone = (state.completed &* 1_000_003) &+ ((current + 1) &* 31) &+ phaseCode
            let fraction = state.current.flatMap { state.fractions[$0] } ?? -1
            guard state.throttle.accepts(fraction, milestone: milestone) else { return }
            // Keep discarded updates free of copy-on-write.
            phases = state.phases.withUnsafeBufferPointer { Array($0) }
            fractions = state.fractions.withUnsafeBufferPointer { Array($0) }
            outcomes = state.outcomes.withUnsafeBufferPointer { Array($0) }
        }
        let elapsed = Date().timeIntervalSince(started)
        report(
            BatchProgress(
                fraction: state.phases.isEmpty ? 1 : Double(state.completed) / Double(state.phases.count),
                sequence: state.sequence, stageFractions: fractions,
                completedItems: state.completed, currentItem: state.current, itemPhases: phases,
                itemOutcomes: outcomes, downloadStamps: state.downloadStamps,
                elapsedSeconds: Array(repeating: elapsed, count: state.phases.count)))
    }

    func markHistoryFailed() { state.withLock { $0.failedHistory = true } }
    var historyFailed: Bool { state.withLock { $0.failedHistory } }
    func trackDownloads(_ commits: [CommitRecord]) { state.withLock { $0.downloadCommits += commits } }
    var downloadCommits: [CommitRecord] { state.withLock { $0.downloadCommits } }
}
