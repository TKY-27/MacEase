import AppKit
import Engine
import MenuCatalog
import Observation
import Synchronization
import os

@MainActor
@Observable
final class JobCenter {
    /// Parent indices follow the child request order.
    struct RetryOrigin: Sendable, Equatable {
        let parentBatchID: UUID
        let itemIndices: [Int]
    }

    struct ActiveBatch: Identifiable {
        let id: UUID
        let batchID: UUID
        let operation: OperationID
        let fileNames: [String]
        var extractionSessionIDs: Set<UUID> = []
        var isScan = false
        var progress = 0.0
        var scanFraction: Double?
        var currentFileFraction: Double?
        var stageFractions: [Double?] = []
        var progressSequence: UInt64 = 0
        var completedItems = 0
        var currentItem: Int?
        var itemPhases: [ItemPhase] = []
        var itemOutcomes: [ItemOutcome?] = []
        var downloadStamps: [Int: [URL: FileStamp]] = [:]
        var elapsedSeconds: [Double] = []

        var canPauseArchiveExtraction: Bool {
            operation == .archiveHatchExtract && itemPhases.contains(.extractingInPlace)
                && !itemPhases.contains(.decoding)
        }

        var itemCount: Int { fileNames.count }
        var currentFileName: String? { currentItem.map { fileNames[$0] } }
    }

    struct CompletedBatch {
        let date: Date
        let operation: OperationID
        let summary: BatchSummary
        let hasFailures: Bool
    }

    struct DownloadSession {
        let request: MediaDownloadRequest
        let tools: MediaDownloadTools?
        weak var model: MediaDownloadModel?
        let outcome: BatchOutcome
        var pending: Set<Int>
        var approved = Set<Int>()

        var failedIndices: [Int] {
            outcome.outcomes.indices.filter { Self.canRetry(outcome, at: $0) }
        }

        static func canRetry(_ outcome: BatchOutcome, at index: Int) -> Bool {
            outcome.outcomes.indices.contains(index) && outcome.details.indices.contains(index)
                && outcome.details[index].outputStamps.isEmpty && canRetry(outcome.outcomes[index])
        }

        static func canRetry(_ result: ItemOutcome?) -> Bool {
            guard case .failed(let error) = result, error != .cancelled else { return false }
            if case .invalidInput(.unpreservedStreams) = error { return false }
            return true
        }
    }

    private struct RunningJob {
        let cancel: @MainActor () -> Void
        let waitForCompletion: @MainActor () async -> Void
    }

    private static let recentCount = 10
    @ObservationIgnored private var repeatActions: [UUID: (action: QuickAction, defaults: RepeatDefaults?)] = [:]
    private static let terminationCleanupTimeout: TimeInterval = 5

    private(set) var active: [ActiveBatch] = []
    private(set) var recent: [BatchRecord] = []
    private(set) var recentDownloadFailure: IssueFailureCategory?
    @ObservationIgnored var downloadRenames: [UUID: @MainActor ([URL: URL]) -> Void] = [:]
    private(set) var hatchSessions: [HatchExtractionSession] = []
    private(set) var completed: [CompletedBatch] = []
    private(set) var sessions: [UUID: ActivitySession] = [:]
    private var failedEdits: [UUID: (editorID: UUID, outcome: BatchOutcome)] = [:]
    private(set) var downloadSessions: [UUID: DownloadSession] = [:]
    private var retryingDownloads: [UUID: Set<Int>] = [:]
    @ObservationIgnored private var pendingDownloadItems: [UUID: [Int: WorkItem]] = [:]
    private var validatingRetries: Set<UUID> = []
    @ObservationIgnored private var activeRetries: [UUID: UUID] = [:]
    private(set) var resolvedIndices: [UUID: Set<Int>] = [:]
    private var questionsOnly = Set<UUID>()
    @ObservationIgnored private let comparisonHost = FeatureWindowHost()
    @ObservationIgnored private let retryHost = PanelHost()
    private(set) var terminating = false
    private var undoTasks: [UUID: Task<[UndoOutcome], Error>] = [:]
    @ObservationIgnored private var lastUndoTask: Task<[UndoOutcome], Error>?

    @ObservationIgnored let engine: JobEngine
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let notifier: BatchNotifier
    @ObservationIgnored private var runningJobs: [UUID: RunningJob] = [:]
    @ObservationIgnored var presentReport: ((String, OperationID) -> Void)?
    @ObservationIgnored var presentPanel: ((MenuEntry, [URL]) -> Void)?
    /// `false` when no panel can answer it.
    @ObservationIgnored var askAgain: ((OperationRequest, [URL], InvalidInput) -> Bool)?
    /// Capture during askAgain, before returning.
    @ObservationIgnored private(set) var promptOrigin: RetryOrigin?
    @ObservationIgnored var presentFailure: ((OperationID, String, IssueFailureContext?) -> Void)?
    @ObservationIgnored var onReportIssue: ((IssueFailureContext) -> Void)?
    @ObservationIgnored var onStart: ((ActiveBatch) -> Void)?
    @ObservationIgnored var onScanEnd: ((UUID) -> Void)?
    @ObservationIgnored var onResolved: ((BatchOutcome) -> Void)?
    @ObservationIgnored var hasRetainedRows: (() -> Bool)?
    /// `true` when Activity keeps the result visible.
    @ObservationIgnored var showsFinished: ((ActiveBatch, BatchOutcome) -> Bool)?
    @ObservationIgnored private let logger = Logger(category: "jobs")

    init(engine: JobEngine, settings: SettingsStore, notifier: BatchNotifier) {
        self.engine = engine
        self.settings = settings
        self.notifier = notifier
    }

    var isBusy: Bool { !active.isEmpty }

    var hasActivity: Bool {
        isBusy || !pausedExtractions.isEmpty || !sessions.isEmpty || !downloadSessions.isEmpty || !failedEdits.isEmpty
            || hasRetainedRows?() == true
    }

    var pausedExtractions: [HatchExtractionSession] {
        let running = active.reduce(into: Set<UUID>()) { $0.formUnion($1.extractionSessionIDs) }
        return hatchSessions.filter { $0.state != "finished" && !running.contains($0.id) }
    }

    func resume(_ session: HatchExtractionSession) {
        run(
            OperationRequest(
                op: .archiveHatchExtract, options: .archive(.hatchExtract(password: nil, sessionID: session.id)),
                inputs: [session.input]))
    }

    func revealExtraction(_ session: HatchExtractionSession) {
        NSWorkspace.shared.activateFileViewerSelecting([session.output])
    }

    func start(entry: MenuEntry, inputs: [URL]) {
        guard !terminating else { return }
        if entry.op == .folderDownloadMedia {
            guard MenuLayout.isApplicable(entry, selection: inputs), inputs.count == 1 else { return }
            do {
                try OperationPlanner.validateInput(inputs[0])
                let attributes = try inputs[0].resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                guard attributes.isDirectory == true, attributes.isPackage != true else {
                    presentFailure?(entry.op, String(localized: "Choose one destination folder."), nil)
                    return
                }
                presentPanel?(entry, inputs)
            } catch {
                let failure = EngineError.wrapping(error, path: inputs[0].path)
                presentFailure?(
                    entry.op, UserMessages.describe(failure, file: inputs[0].lastPathComponent),
                    IssueFailureContext(error: failure, operation: entry.op))
            }
            return
        }
        guard MenuLayout.isApplicable(entry, selection: inputs) else {
            logger.error("Selection no longer permits \(entry.op.rawValue, privacy: .public)")
            return
        }
        if entry.op == .folderRename {
            if let presentPanel {
                presentPanel(entry, inputs)
            } else {
                logger.error("No panel for \(entry.op.rawValue, privacy: .public)")
            }
            return
        }
        let inputs = entry.matchingInputs(inputs)
        let preset = entry.isCustom ? nil : entry.preset
        // Finder selection order is unreliable.
        let ordersPages = [OperationID.imageToPDF, .pdfMerge].contains(entry.op) && inputs.count > 1
        let options = OperationPlanner.options(for: entry.op, preset: preset, settings: settings.planning)
        if !ordersPages, options == nil, preset != nil, preset != "choose-frame" {
            let alert = NSAlert()
            alert.messageText = MenuStrings.operationName(entry.op)
            alert.informativeText = String(
                localized: "The saved values for this operation aren’t valid. Check them in Settings.",
                comment: "Explains rejected saved parameters")
            alert.runModal()
            return
        }
        guard !ordersPages, let options else {
            var failures: [String] = []
            let inputs = inputs.filter { input in
                do {
                    try OperationPlanner.validateInput(input)
                    return true
                } catch {
                    failures.append(
                        UserMessages.describe(
                            EngineError.wrapping(error, path: input.path), file: input.lastPathComponent))
                    return false
                }
            }
            let failureText = failures.joined(separator: "\n")
            guard !inputs.isEmpty else {
                presentFailure?(entry.op, failureText, nil)
                return
            }
            if !failures.isEmpty { notifier.notify(title: MenuStrings.operationName(entry.op), body: failureText) }
            if let presentPanel {
                presentPanel(entry, inputs)
            } else {
                logger.error("No panel for \(entry.op.rawValue, privacy: .public)")
            }
            return
        }
        run(OperationRequest(op: entry.op, options: options, inputs: inputs), sourceEntry: entry)
    }

    func runWorkflow(_ workflow: SavedWorkflow, inputs: [URL]) {
        guard !terminating, let first = inputs.first else { return }
        if let plan = workflow.mediaPlan(inputs: inputs, settings: settings.planning) {
            let defaults = RepeatDefaults(workflow, settings: plan.settings)
            remember(workflow, defaults: defaults, after: run(plan.request, settings: plan.settings))
            return
        }
        guard workflow.output == .organize, workflow.accepts(inputs) else {
            presentFailure?(
                workflow.output == .organize
                    ? .folderOrganize : (workflow.output.isVideo ? .videoCompress : .imageCompress),
                String(localized: "Select files that match this workflow."), nil)
            return
        }
        Task {
            do {
                let plans = try await scan(.folderOrganize, folders: inputs) { progress in
                    try workflow.organizationPlans(inputs: inputs, progress: progress)
                }
                guard !terminating else { return }
                retryHost.show(title: workflow.name) { close in
                    WorkflowMovePreview(plans: plans, cancel: close) {
                        close()
                        self.remember(workflow, after: self.run(batch: SavedWorkflow.organizationBatch(plans)))
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                let failure = EngineError.wrapping(error, path: first.path)
                presentFailure?(
                    .folderOrganize, UserMessages.describe(failure, file: first.lastPathComponent),
                    IssueFailureContext(error: failure, operation: .folderOrganize))
            }
        }
    }

    /// Await the task to chain batches.
    @discardableResult
    func run(
        _ request: OperationRequest, settings suppliedSettings: Settings? = nil, retryOrigin: RetryOrigin? = nil,
        imagePreviews: [URL: CompressionPreview.ImageHint] = [:], sourceEntry: MenuEntry? = nil
    ) -> Task<BatchOutcome?, Never> {
        let snapshot = suppliedSettings ?? settings.planning
        let request = OperationRequest(
            op: request.op, options: request.options, inputs: request.inputs,
            omittedStreams: request.omittedStreams, inputStamps: request.inputStamps,
            unpreservedStreams: snapshot.unpreservedStreams)
        return run(settings: snapshot, request: request, retryOrigin: retryOrigin, sourceEntry: sourceEntry) {
            await Task.detached {
                OperationPlanner.batch(for: request, settings: snapshot, imagePreviews: imagePreviews)
            }.value
        }
    }

    @discardableResult
    func run(batch: Batch, settings suppliedSettings: Settings? = nil, editorID: UUID? = nil) -> Task<
        BatchOutcome?, Never
    > {
        run(settings: suppliedSettings ?? settings.planning, request: nil, editorID: editorID) { batch }
    }

    @discardableResult
    func runDownload(
        _ request: MediaDownloadRequest, tools: MediaDownloadTools? = nil, model: MediaDownloadModel? = nil,
        retryOrigin: RetryOrigin? = nil
    ) throws -> (
        batchID: UUID, task: Task<BatchOutcome?, Never>
    ) {
        if let retryOrigin,
            retryingDownloads[retryOrigin.parentBatchID]?.isDisjoint(with: retryOrigin.itemIndices) == false
        {
            throw ActivityAvailability.unavailable
        }
        let pending = Mutex<[Int: WorkItem]>([:])
        let batch = try MediaDownloader(tools: tools).makeBatch(request) { index, work in
            pending.withLock { $0[index] = work }
        }
        let task = run(
            settings: settings.planning, request: nil, downloadRequest: request, tools: tools, model: model,
            retryOrigin: retryOrigin,
            decisions: {
                pending.withLock { held in
                    defer { held.removeAll() }
                    return held
                }
            }, preparing: { batch })
        return (batch.id, task)
    }

    private func run(
        settings snapshot: Settings, request: OperationRequest?, downloadRequest: MediaDownloadRequest? = nil,
        tools: MediaDownloadTools? = nil, model: MediaDownloadModel? = nil, retryOrigin: RetryOrigin? = nil,
        editorID: UUID? = nil, id: UUID = UUID(), sourceEntry: MenuEntry? = nil,
        decisions: @Sendable @escaping () -> [Int: WorkItem] = { [:] },
        preparing makeBatch: @escaping @Sendable () async -> Batch
    ) -> Task<BatchOutcome?, Never> {
        guard !terminating else { return Task { nil } }
        if downloadRequest != nil, let retryOrigin {
            retryingDownloads[retryOrigin.parentBatchID, default: []].formUnion(retryOrigin.itemIndices)
        }
        let engine = engine
        let repeatable = request.flatMap { request -> QuickAction? in
            guard let file = settings.currentMenuFile, retryOrigin == nil || snapshot == settings.planning else {
                return nil
            }
            return QuickAction.repeatable(request, entries: file.entries, settings: snapshot, sourceEntry: sourceEntry)
        }
        let task = Task { [weak model] () -> BatchOutcome? in
            let batch = await makeBatch()
            guard !self.terminating, !Task.isCancelled, !batch.items.isEmpty else {
                self.forget(id)
                if let retryOrigin { self.finishRetry(retryOrigin, jobID: id, outcome: nil) }
                return nil
            }
            let started = ActiveBatch(
                id: id, batchID: batch.id, operation: batch.operation,
                fileNames: downloadRequest?.selections.map { $0.source.title }
                    ?? batch.items.map { $0.inputs.first?.lastPathComponent ?? "" },
                extractionSessionIDs: Set(batch.items.compactMap(\.extractionSessionID)))
            self.active.append(started)
            self.onStart?(started)
            let outcome = await engine.run(batch, settings: snapshot, reporting: .activity) { progress in
                Task { @MainActor in self.update(id, progress: progress) }
            }
            if let downloadRequest {
                let held = decisions().filter { self.resolvedIndices[outcome.batchID]?.contains($0.key) != true }
                if !held.isEmpty { self.pendingDownloadItems[outcome.batchID] = held }
                self.downloadSessions[outcome.batchID] = DownloadSession(
                    request: downloadRequest, tools: tools, model: model, outcome: outcome, pending: Set(held.keys))
            }
            if let retryOrigin { self.finishRetry(retryOrigin, jobID: id, outcome: outcome) }
            if let record = outcome.record, let repeatable, case .configured(_, let options) = repeatable {
                self.repeatActions[record.id] = (repeatable, RepeatDefaults(options, settings: snapshot))
            }
            self.finish(outcome, request: request, settings: snapshot, activeID: id, editorID: editorID)
            return outcome
        }
        runningJobs[id] = RunningJob(cancel: task.cancel, waitForCompletion: { _ = await task.value })
        return task
    }

    /// Activity shows scans; Stop cancels them.
    func scan<Result: Sendable>(
        _ op: OperationID, folders: [URL],
        _ work: @escaping @Sendable (_ progress: @escaping @Sendable (Double) -> Void) throws -> Result
    ) async throws -> Result {
        guard !terminating else { throw CancellationError() }
        let id = UUID()
        let started = ActiveBatch(
            id: id, batchID: id, operation: op, fileNames: folders.map(\.lastPathComponent), isScan: true)
        active.append(started)
        onStart?(started)
        let reporter = ProgressReporter { fraction in
            guard let index = self.active.firstIndex(where: { $0.id == id }) else { return }
            self.active[index].progress = max(self.active[index].progress, fraction)
            if fraction > 0 { self.active[index].scanFraction = self.active[index].progress }
        }
        let task = Task.detached { try work(reporter.report) }
        runningJobs[id] = RunningJob(cancel: task.cancel, waitForCompletion: { _ = await task.result })
        defer {
            forget(id)
            onScanEnd?(id)
        }
        let result = try await task.value
        // Stop can arrive after the final check.
        if task.isCancelled { throw CancellationError() }
        return result
    }

    func cancel(_ id: UUID) {
        runningJobs[id]?.cancel()
    }

    func canUndo(_ id: UUID) -> Bool {
        guard !terminating, !active.contains(where: { $0.batchID == id }), undoTasks[id] == nil else { return false }
        guard let record = recent.first(where: { $0.id == id }) else { return true }
        return record.canUndo && !record.undone
    }

    func prepareForTermination() async throws {
        terminating = true
        let pendingJobs = Array(runningJobs.values)
        for job in pendingJobs { job.cancel() }
        let pendingUndos = Array(undoTasks.values)
        await waitForCleanup(of: pendingJobs)
        for task in pendingUndos { _ = await task.result }
        do {
            try await engine.prepareForTermination()
        } catch {
            terminating = false
            throw error
        }
    }

    private func waitForCleanup(of jobs: [RunningJob]) async {
        guard !jobs.isEmpty else { return }
        let completion = AsyncStream<Bool>.makeStream()
        let waiter = Task {
            for job in jobs { await job.waitForCompletion() }
            completion.continuation.yield(true)
            completion.continuation.finish()
        }
        let timeout = DispatchWorkItem {
            completion.continuation.yield(false)
            completion.continuation.finish()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.terminationCleanupTimeout, execute: timeout)
        defer {
            waiter.cancel()
            timeout.cancel()
            completion.continuation.finish()
        }
        for await finished in completion.stream {
            if !finished {
                logger.warning("Job cleanup timed out during termination; remaining staging will be retried at launch")
            }
            break
        }
    }

    private func syncDownloadRenames(_ record: BatchRecord?, undo: [UndoOutcome]? = nil) {
        guard !downloadRenames.isEmpty, let record, record.operation == .folderRename else { return }
        var mapping: [URL: URL] = [:]
        // Undo visits commits in reverse order.
        for (index, entry) in record.items.reversed().enumerated() {
            guard case .renamed(let from, let to, _) = entry else { continue }
            if let undo, !undo.indices.contains(index) || undo[index] != .restored { continue }
            let source = URL(fileURLWithPath: from, isDirectory: false)
            let destination = URL(fileURLWithPath: to, isDirectory: false)
            if undo == nil { mapping[source] = destination } else { mapping[destination] = source }
        }
        guard !mapping.isEmpty else { return }
        for apply in downloadRenames.values { apply(mapping) }
    }

    func undoBatch(_ id: UUID) async throws -> [UndoOutcome] {
        guard !terminating else { throw CancellationError() }
        if let pending = undoTasks[id] { return try await pending.value }
        return try await enqueueUndo(id, notify: false).value
    }

    private func performUndo(_ id: UUID) async throws -> [UndoOutcome] {
        let record = await engine.history.records.first { $0.id == id }
        let outcomes: [UndoOutcome]
        do {
            outcomes = try await engine.undo(id)
        } catch {
            if case UndoFailure.historySaveFailedAfterRestore(let restored) = error {
                syncDownloadRenames(record, undo: restored)
            }
            await refreshRecent()
            throw error
        }
        syncDownloadRenames(record, undo: outcomes)
        await refreshRecent()
        return outcomes
    }

    func undo(_ id: UUID) {
        guard !terminating, undoTasks[id] == nil else { return }
        _ = enqueueUndo(id, notify: true)
    }

    private func enqueueUndo(_ id: UUID, notify: Bool) -> Task<[UndoOutcome], Error> {
        let task = Task { [lastUndoTask] in
            // Sync intermediate paths before subsequent restores.
            _ = await lastUndoTask?.result
            defer {
                undoTasks[id] = nil
                if undoTasks.isEmpty { self.lastUndoTask = nil }
            }
            do {
                let outcomes = try await performUndo(id)
                guard notify, !outcomes.isEmpty else { return outcomes }
                let message = UserMessages.describeUndo(outcomes)
                if message.failed {
                    await notifyUndoFailure(id, body: message.body)
                } else {
                    notifier.notify(
                        title: String(localized: "Undo", comment: "Notification title after undo"),
                        body: message.body)
                }
                return outcomes
            } catch {
                guard notify else { throw error }
                if !(error is UndoFailure) {
                    let failure = error as NSError
                    logger.error(
                        "Undo history write failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
                    )
                }
                await notifyUndoFailure(id, body: UserMessages.describeHistoryError(error))
                throw error
            }
        }
        undoTasks[id] = task
        lastUndoTask = task
        return task
    }

    private func notifyUndoFailure(_ id: UUID, body: String) async {
        let title = String(localized: "Undo", comment: "Notification title after undo")
        guard !(await notifier.notifyFailure(title: title, body: body)) else { return }
        let operation =
            await engine.history.records.first { $0.id == id }?.operation
            ?? active.first { $0.batchID == id }?.operation
        let context = IssueFailureContext(
            area: IssueArea(operation: operation), operation: operation, category: .historyOrRecoveryFailed)
        if let operation, let presentFailure {
            presentFailure(operation, body, context)
        } else {
            retryHost.show(title: title) { close in
                PanelFailure(message: body, close: close, reportContext: context, reportIssue: onReportIssue)
            }
        }
    }

    func showOutputs(of id: UUID) {
        Task {
            guard let record = await engine.history.records.first(where: { $0.id == id }) else { return }
            let urls = record.outputPaths.map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        }
    }

    func dismissSession(_ id: UUID) {
        sessions.removeValue(forKey: id)
        activeRetries.removeValue(forKey: id)
        failedEdits.removeValue(forKey: id)
        if let session = downloadSessions.removeValue(forKey: id), !session.pending.isEmpty {
            session.model?.decline(id, indices: session.pending)
        }
        pendingDownloadItems.removeValue(forKey: id)
        resolvedIndices.removeValue(forKey: id)
        questionsOnly.remove(id)
    }

    func keepOnlyQuestions(_ id: UUID) {
        guard let outcome = sessions[id]?.outcome ?? downloadSessions[id]?.outcome else { return }
        let pending = downloadSessions[id]?.pending ?? Set(sessions[id]?.unpreservedStreamIndices ?? [])
        questionsOnly.insert(id)
        resolvedIndices[id, default: []].formUnion(outcome.outcomes.indices.filter { !pending.contains($0) })
        onResolved?(outcome)
    }

    private func finishEdit(_ editorID: UUID, outcome: BatchOutcome, hasFailures: Bool) {
        let targets = Set(
            outcome.inputs.indices.compactMap { index in
                outcome.outcomes[index] == .failed(.cancelled) ? nil : outcome.inputs[index].first
            })
        for (id, previous) in failedEdits where previous.editorID == editorID {
            let indices = remainingIndices(previous.outcome).filter { index in
                guard case .failed = previous.outcome.outcomes[index],
                    let target = previous.outcome.inputs[index].first
                else { return false }
                return targets.contains(target)
            }
            resolve(RetryOrigin(parentBatchID: id, itemIndices: indices))
        }
        if hasFailures { failedEdits[outcome.batchID] = (editorID, outcome) }
    }

    private func finishRetry(_ origin: RetryOrigin, jobID: UUID, outcome: BatchOutcome?) {
        let id = origin.parentBatchID
        let indices = origin.itemIndices
        if retryingDownloads[id] != nil {
            retryingDownloads[id]?.subtract(indices)
            if retryingDownloads[id]?.isEmpty == true { retryingDownloads[id] = nil }
            // Cancelled downloads are final too.
            return resolve(origin)
        }
        if activeRetries[id] == jobID {
            activeRetries[id] = nil
            sessions[id]?.endRetry()
        }
        guard !indices.allSatisfy({ resolvedIndices[id]?.contains($0) == true }) else { return }
        let failures = Set(retryableIndices(id))
        let running = active.contains { $0.batchID == id }
        // New failures belong to the child row.
        let results = outcome?.outcomes ?? Array(repeating: .failed(.cancelled), count: indices.count)
        let resolved = zip(indices, results).compactMap { index, result in
            result == .failed(.cancelled) && (running || failures.contains(index)) ? nil : index
        }
        resolve(RetryOrigin(parentBatchID: id, itemIndices: resolved))
    }

    private func resolve(_ origin: RetryOrigin) {
        let id = origin.parentBatchID
        let indices = origin.itemIndices
        guard !indices.isEmpty else { return }
        guard let outcome = sessions[id]?.outcome ?? downloadSessions[id]?.outcome ?? failedEdits[id]?.outcome else {
            // A retry can finish before its parent.
            if let parent = active.first(where: { $0.batchID == id }) {
                resolvedIndices[id, default: []].formUnion(indices.filter(parent.fileNames.indices.contains))
            }
            return
        }
        resolvedIndices[id, default: []].formUnion(indices.filter(outcome.outcomes.indices.contains))
        onResolved?(outcome)
        if onResolved == nil { dismissIfResolved(outcome) }
    }

    private func dismissIfResolved(_ outcome: BatchOutcome) {
        let result = activityResult(for: outcome)
        if !result.isFailure, !result.needsConfirmation { dismissSession(outcome.batchID) }
    }

    func remainingIndices(_ outcome: BatchOutcome) -> [Int] {
        let resolved = resolvedIndices[outcome.batchID] ?? []
        return outcome.outcomes.indices.filter { !resolved.contains($0) }
    }

    func activityResult(for outcome: BatchOutcome) -> ActivityResult {
        ActivityResult(
            outcome, fileNames: downloadSessions[outcome.batchID]?.request.selections.map(\.source.title),
            awaitingConsent: sessions[outcome.batchID], excluding: resolvedIndices[outcome.batchID] ?? [],
            questionsOnly: questionsOnly.contains(outcome.batchID))
    }

    func retryableIndices(_ id: UUID) -> [Int] {
        let failures = sessions[id]?.failedIndices ?? downloadSessions[id]?.failedIndices ?? []
        return failures.filter {
            resolvedIndices[id]?.contains($0) != true && retryingDownloads[id]?.contains($0) != true
        }
    }

    func compare(_ id: UUID) {
        guard let session = sessions[id] else { return }
        comparisonHost.show(title: String(localized: "Compare Results"), onClose: {}) { _ in
            ActivityComparisonPanel(session: session)
        }
    }

    func canRetry(_ id: UUID) -> Bool {
        !retryableIndices(id).isEmpty && (sessions[id]?.canRetry == true || downloadSessions[id] != nil)
            && !validatingRetries.contains(id)
    }

    func retry(_ id: UUID) {
        guard !terminating, canRetry(id) else { return }
        let indices = retryableIndices(id)
        if let session = downloadSessions[id] {
            guard session.request.selections.count == session.outcome.outcomes.count else { return }
            let request = MediaDownloadRequest(
                destination: session.request.destination, selections: indices.map { session.request.selections[$0] })
            do {
                let origin = RetryOrigin(parentBatchID: id, itemIndices: indices)
                let started = try runDownload(request, tools: session.tools, model: session.model, retryOrigin: origin)
                session.model?.followRetry(origin, request: request, started: started)
            } catch {
                presentFailure?(.folderDownloadMedia, UserMessages.describeDownloadRequestError(error), nil)
            }
            return
        }
        validateRetry(id, beginning: { try $0.beginRetry(indices: indices) }) { session, request in
            self.presentRetry(id, request: request, settings: session.settings)
        }
    }

    func resolveDownloads(_ id: UUID, indices: [Int], approve: Bool) {
        guard !terminating, var session = downloadSessions[id], !indices.isEmpty,
            Set(indices).count == indices.count, Set(indices).isSubset(of: session.pending)
        else { return }
        let work = indices.compactMap { pendingDownloadItems[id]?.removeValue(forKey: $0) }
        session.pending.subtract(indices)
        if session.pending.isEmpty { pendingDownloadItems.removeValue(forKey: id) }
        if approve { session.approved.formUnion(indices) }
        downloadSessions[id] = session
        let origin = RetryOrigin(parentBatchID: id, itemIndices: indices)
        guard approve else {
            session.model?.decline(id, indices: Set(indices))
            return resolve(origin)
        }
        let request = MediaDownloadRequest(
            destination: session.request.destination,
            selections: indices.map { session.request.selections[$0] })
        let batch = Batch(operation: .folderDownloadMedia, items: work)
        let task = run(
            settings: settings.planning, request: nil, downloadRequest: request, tools: session.tools,
            model: session.model, retryOrigin: origin
        ) { batch }
        session.model?.followRetry(origin, request: nil, started: (batch.id, task))
    }

    func canContinueWithoutStreams(_ id: UUID) -> Bool {
        sessions[id]?.canRetryOmittingStreams == true && !validatingRetries.contains(id)
    }

    func continueWithoutStreams(_ id: UUID) {
        guard !terminating, let session = sessions[id], canContinueWithoutStreams(id) else { return }
        let streams = Set(session.unpreservedStreams)
        let indices = session.unpreservedStreamIndices
        validateRetry(
            id, beginning: { try $0.beginRetry(omittingStreams: streams, indices: indices) }
        ) { _, request in
            self.launchRetry(id, request: request, indices: indices)
        }
    }

    private func validateRetry(
        _ id: UUID, beginning: @escaping @Sendable (inout ActivitySession) throws -> OperationRequest,
        then launch: @escaping (ActivitySession, OperationRequest) -> Void
    ) {
        guard let session = sessions[id] else { return }
        validatingRetries.insert(id)
        Task {
            defer { validatingRetries.remove(id) }
            do {
                let validated = try await Task.detached {
                    var snapshot = session
                    let request = try beginning(&snapshot)
                    return (snapshot, request)
                }.value
                guard !terminating, sessions[id] != nil else { return }
                sessions[id] = validated.0
                launch(validated.0, validated.1)
            } catch {
                presentFailure?(session.request.op, UserMessages.describeActivity(error), nil)
            }
        }
    }

    private func presentRetry(_ id: UUID, request: OperationRequest, settings: Settings) {
        if let bytes = Self.targetBytes(request.options) {
            retryHost.show(title: String(localized: "Retry Failed Files")) { close in
                RetryTargetPanel(
                    request: request, settings: settings, bytes: bytes,
                    cancel: {
                        self.sessions[id]?.endRetry(); close()
                    }
                ) { options in
                    self.launchRetry(
                        id,
                        request: OperationRequest(
                            op: request.op, options: options, inputs: request.inputs,
                            omittedStreams: request.omittedStreams,
                            unpreservedStreams: request.unpreservedStreams))
                    close()
                }
            }
        } else {
            launchRetry(id, request: request)
        }
    }

    private func launchRetry(_ id: UUID, request: OperationRequest, indices: [Int]? = nil) {
        guard let session = sessions[id] else { return }
        let origin = RetryOrigin(parentBatchID: id, itemIndices: indices ?? retryableIndices(id))
        let jobID = UUID()
        activeRetries[id] = jobID
        _ = run(settings: session.settings, request: request, retryOrigin: origin, id: jobID) {
            session.retryBatch(for: request)
        }
    }

    private static func targetBytes(_ options: OperationOptions) -> Int64? {
        switch options {
        case .image(.compress(let compression)):
            if case .bytes(let bytes) = compression.goal { return bytes }
        case .video(.compress(let compression)):
            if case .bytes(let bytes) = compression.goal { return bytes }
        case .audio(.compress(.targetBytes(let bytes))): return bytes
        default: break
        }
        return nil
    }

    func showResult(_ batch: CompletedBatch) {
        presentReport?(batch.summary.details, batch.operation)
    }

    private func remember(
        _ workflow: SavedWorkflow, defaults: RepeatDefaults? = nil, after task: Task<BatchOutcome?, Never>
    ) {
        Task {
            guard let record = await task.value?.record else { return }
            repeatActions[record.id] = (.workflow(workflow), defaults)
        }
    }

    func repeatAction(for id: UUID) -> QuickAction? {
        guard recent.contains(where: { $0.id == id }), let saved = repeatActions[id],
            let file = settings.currentMenuFile, file.hostAvailable
        else { return nil }
        switch saved.action {
        case .operation: return nil
        case .configured(let entry, let options):
            let active = settings.menuSettings
            guard let current = file.entries.first(where: entry.matchesRepeatSlot),
                saved.defaults == RepeatDefaults(options, settings: active)
            else { return nil }
            guard
                entry.isCustom
                    || OperationPlanner.options(for: current.op, preset: current.preset, settings: active) == options
            else { return nil }
            return saved.action
        case .workflow(let workflow):
            guard settings.workflows.contains(workflow),
                saved.defaults == RepeatDefaults(workflow, settings: settings.menuSettings)
            else { return nil }
            return saved.action
        }
    }

    func refreshRecent() async {
        recent = Array(await engine.history.records.suffix(Self.recentCount).reversed())
        repeatActions = repeatActions.filter { id, _ in recent.contains { $0.id == id } }
        refreshExtractions()
    }

    private func refreshExtractions() {
        do {
            hatchSessions = try engine.hatchExtractions.sessions()
        } catch {
            logger.error("Extraction recovery could not be read: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func update(_ id: UUID, progress: BatchProgress) {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        guard progress.sequence > active[index].progressSequence else { return }
        active[index].progressSequence = progress.sequence
        active[index].progress = progress.fraction
        active[index].currentFileFraction = progress.currentFileFraction
        active[index].stageFractions = progress.stageFractions
        active[index].completedItems = progress.completedItems
        active[index].currentItem = progress.currentItem
        active[index].itemPhases = progress.itemPhases
        active[index].itemOutcomes = progress.itemOutcomes
        active[index].downloadStamps = progress.downloadStamps
        active[index].elapsedSeconds = progress.elapsedSeconds
    }

    private func forget(_ id: UUID) {
        runningJobs[id] = nil
        active.removeAll { $0.id == id }
    }

    private func finish(
        _ outcome: BatchOutcome, request: OperationRequest?, settings: Settings, activeID: UUID, editorID: UUID?
    ) {
        if outcome.operation == .folderRename { syncDownloadRenames(outcome.record) }
        if outcome.operation == .folderDownloadMedia,
            case .failed(let error) = outcome.outcomes.first(where: { DownloadSession.canRetry($0) })
        {
            recentDownloadFailure = IssueFailureCategory(error: error, operation: outcome.operation)
        }
        if let request {
            let session = ActivitySession(request: request, settings: settings, outcome: outcome)
            sessions[outcome.batchID] = session
            if !terminating { offerPrompts(request, outcome: outcome) }
        }
        let batch = active.first { $0.id == activeID }
        forget(activeID)
        if outcome.operation == .archiveHatchExtract { refreshExtractions() }
        let excluded = resolvedIndices[outcome.batchID] ?? []
        let result = activityResult(for: outcome)
        if let editorID { finishEdit(editorID, outcome: outcome, hasFailures: result.isFailure) }
        let hasResults = result.itemCount > 0 || result.isFailure
        if hasResults {
            completed.insert(
                CompletedBatch(
                    date: Date(), operation: outcome.operation, summary: result.batchSummary,
                    hasFailures: result.isFailure),
                at: 0)
            completed = Array(completed.prefix(Self.recentCount))
        }
        if !terminating, let text = outcome.clipboardText {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        if !terminating, let report = outcome.reportText { presentReport?(report, outcome.operation) }
        let shownInActivity = batch.map { showsFinished?($0, outcome) ?? false } ?? false
        if !hasResults {
            dismissSession(outcome.batchID)
        } else if showsFinished == nil {
            dismissIfResolved(outcome)
        }
        if !terminating, !shownInActivity, hasResults {
            notifier.notify(outcome, summary: result.batchSummary, excluding: excluded)
        }
        Task { await refreshRecent() }
    }

    private func offerPrompts(_ request: OperationRequest, outcome: BatchOutcome) {
        guard let askAgain else { return }
        var questions = outcome.outcomes.indices.compactMap { index -> (index: Int, file: URL, reason: InvalidInput)? in
            guard case .failed(.invalidInput(let reason)) = outcome.outcomes[index], Self.asksUser(reason),
                let url = outcome.inputs[index].first
            else { return nil }
            return (index, url, reason)
        }
        let previous = promptOrigin
        defer { promptOrigin = previous }
        while !questions.isEmpty {
            let first = questions.removeFirst()
            let group = [first] + questions.filter { $0.reason == first.reason }
            questions.removeAll { $0.reason == first.reason }
            let indices = group.map(\.index)
            promptOrigin = RetryOrigin(parentBatchID: outcome.batchID, itemIndices: indices)
            if askAgain(request, group.map(\.file), first.reason) {
                // The dialog owns submission or cancellation.
                resolvedIndices[outcome.batchID, default: []].formUnion(indices)
            }
        }
    }

    private static func asksUser(_ reason: InvalidInput) -> Bool {
        switch reason {
        case .passwordRequired, .wrongPassword, .textEncodingUndetected, .tooLong: true
        default: false
        }
    }
}

/// Throttles progress hops to the main actor.
final class ProgressReporter: Sendable {
    private let throttle = Mutex(ProgressThrottle())
    private let deliver: @MainActor (Double) -> Void

    init(deliver: @escaping @MainActor (Double) -> Void) {
        self.deliver = deliver
    }

    func report(_ fraction: Double) {
        guard throttle.withLock({ $0.accepts(fraction) }) else { return }
        Task { @MainActor in deliver(fraction) }
    }
}
