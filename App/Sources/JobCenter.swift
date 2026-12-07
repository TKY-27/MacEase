import AppKit
import Engine
import MenuCatalog
import Observation
import Synchronization
import os

@MainActor
@Observable
final class JobCenter {
    struct ActiveBatch: Identifiable {
        let id: UUID
        let batchID: UUID
        let operation: OperationID
        let fileNames: [String]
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
        let outcome: BatchOutcome
        var pending: Set<Int>
        var approved = Set<Int>()
        var retryStarted = false

        var failedIndices: [Int] {
            outcome.outcomes.indices.filter {
                if case .failed(let error) = outcome.outcomes[$0] {
                    if case .invalidInput(.unpreservedStreams) = error { return false }
                    return error != .cancelled && outcome.details[$0].outputStamps.isEmpty
                }
                return false
            }
        }

        var canRetry: Bool { !retryStarted && !failedIndices.isEmpty }
    }

    private struct RunningJob {
        let cancel: @MainActor () -> Void
        let waitForCompletion: @MainActor () async -> Void
    }

    private static let recentCount = 10
    private static let sessionCount = 20
    private static let terminationCleanupTimeout: TimeInterval = 5

    private(set) var active: [ActiveBatch] = []
    private(set) var recent: [BatchRecord] = []
    private(set) var hatchSessions: [HatchExtractionSession] = []
    private(set) var completed: [CompletedBatch] = []
    private(set) var sessions: [UUID: ActivitySession] = [:]
    private(set) var downloadSessions: [UUID: DownloadSession] = [:]
    @ObservationIgnored private var pendingDownloadItems: [UUID: [Int: WorkItem]] = [:]
    private var validatingRetries: Set<UUID> = []
    private var sessionOrder: [UUID] = []
    @ObservationIgnored private let comparisonHost = FeatureWindowHost()
    @ObservationIgnored private let retryHost = PanelHost()
    private var terminating = false
    private var undoTasks: [UUID: Task<Void, Never>] = [:]

    @ObservationIgnored let engine: JobEngine
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let notifier: BatchNotifier
    @ObservationIgnored private var runningJobs: [UUID: RunningJob] = [:]
    @ObservationIgnored var presentReport: ((String, OperationID) -> Void)?
    @ObservationIgnored var presentPanel: ((MenuEntry, [URL]) -> Void)?
    /// `false` when no panel can answer it.
    @ObservationIgnored var askAgain: ((OperationRequest, [URL], InvalidInput) -> Bool)?
    @ObservationIgnored var presentFailure: ((OperationID, String) -> Void)?
    @ObservationIgnored var onStart: ((ActiveBatch) -> Void)?
    @ObservationIgnored var onScanEnd: ((UUID) -> Void)?
    /// `true` when Activity keeps the result visible.
    @ObservationIgnored var showsFinished: ((ActiveBatch, BatchOutcome) -> Bool)?
    @ObservationIgnored private let logger = Logger(category: "jobs")

    init(engine: JobEngine, settings: SettingsStore, notifier: BatchNotifier) {
        self.engine = engine
        self.settings = settings
        self.notifier = notifier
    }

    var isBusy: Bool { !active.isEmpty }

    var pausedExtractions: [HatchExtractionSession] {
        hatchSessions.filter { session in
            session.state != "finished"
                && !active.contains {
                    $0.operation == .archiveHatchExtract && $0.fileNames.contains(session.input.lastPathComponent)
                }
        }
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
                    presentFailure?(entry.op, String(localized: "Choose one destination folder."))
                    return
                }
                presentPanel?(entry, inputs)
            } catch {
                presentFailure?(
                    entry.op,
                    UserMessages.describe(
                        EngineError.wrapping(error, path: inputs[0].path), file: inputs[0].lastPathComponent))
            }
            return
        }
        guard MenuLayout.isApplicable(entry, selection: inputs) else {
            logger.error("Selection no longer permits \(entry.op.rawValue, privacy: .public)")
            return
        }
        let inputs = inputs.filter { input in
            let kind = FileKind(fileURL: input)
            return entry.kind == .any ? kind != .folder : kind == entry.kind
        }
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
                presentFailure?(entry.op, failureText)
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
        run(OperationRequest(op: entry.op, options: options, inputs: inputs))
    }

    /// Await the task to chain batches.
    @discardableResult
    func run(_ request: OperationRequest, settings suppliedSettings: Settings? = nil) -> Task<BatchOutcome?, Never> {
        let snapshot = suppliedSettings ?? settings.planning
        let request = OperationRequest(
            op: request.op, options: request.options, inputs: request.inputs,
            omittedStreams: request.omittedStreams, inputStamps: request.inputStamps,
            unpreservedStreams: snapshot.unpreservedStreams)
        return run(settings: snapshot, request: request) {
            await Task.detached { OperationPlanner.batch(for: request, settings: snapshot) }.value
        }
    }

    @discardableResult
    func run(batch: Batch, settings suppliedSettings: Settings? = nil) -> Task<BatchOutcome?, Never> {
        run(settings: suppliedSettings ?? settings.planning, request: nil) { batch }
    }

    @discardableResult
    func runDownloads(_ request: MediaDownloadRequest, tools: MediaDownloadTools? = nil) throws -> (
        batchID: UUID, task: Task<BatchOutcome?, Never>
    ) {
        let pending = Mutex<[Int: WorkItem]>([:])
        let batch = try MediaDownloader(tools: tools).makeBatch(request) { index, work in
            pending.withLock { $0[index] = work }
        }
        let task = run(
            settings: settings.planning, request: nil, downloadRequest: request,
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
        decisions: @Sendable @escaping () -> [Int: WorkItem] = { [:] },
        preparing makeBatch: @escaping @Sendable () async -> Batch
    ) -> Task<BatchOutcome?, Never> {
        guard !terminating else { return Task { nil } }
        let engine = engine
        let id = UUID()
        let task = Task { () -> BatchOutcome? in
            let batch = await makeBatch()
            guard !self.terminating, !Task.isCancelled, !batch.items.isEmpty else {
                self.forget(id)
                return nil
            }
            let started = ActiveBatch(
                id: id, batchID: batch.id, operation: batch.operation,
                fileNames: downloadRequest?.selections.map { $0.source.title }
                    ?? batch.items.map { $0.inputs.first?.lastPathComponent ?? "" })
            self.active.append(started)
            self.onStart?(started)
            let outcome = await engine.run(batch, settings: snapshot, reporting: .activity) { progress in
                Task { @MainActor in self.update(id, progress: progress) }
            }
            if let downloadRequest {
                let held = decisions()
                if !held.isEmpty { self.pendingDownloadItems[outcome.batchID] = held }
                self.downloadSessions[outcome.batchID] = DownloadSession(
                    request: downloadRequest, outcome: outcome, pending: Set(held.keys))
                self.rememberSession(outcome.batchID)
            }
            self.finish(outcome, request: request, settings: snapshot, activeID: id)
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
        !terminating && !active.contains { $0.batchID == id } && undoTasks[id] == nil
            && recent.first(where: { $0.id == id })?.canUndo != false
    }

    func prepareForTermination() async throws {
        terminating = true
        let pendingJobs = Array(runningJobs.values)
        for job in pendingJobs { job.cancel() }
        let pendingUndos = Array(undoTasks.values)
        await waitForCleanup(of: pendingJobs)
        for task in pendingUndos { await task.value }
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

    func undoBatch(_ id: UUID) async throws -> [UndoOutcome] {
        let outcomes = try await engine.undo(id)
        await refreshRecent()
        return outcomes
    }

    func undo(_ id: UUID) {
        guard !terminating, undoTasks[id] == nil else { return }
        undoTasks[id] = Task {
            defer { undoTasks[id] = nil }
            do {
                let outcomes = try await engine.undo(id)
                if !outcomes.isEmpty { notifyUndo(outcomes) }
            } catch UndoFailure.batchRunning {
                notifier.notify(
                    title: String(localized: "Undo", comment: "Notification title after undo"),
                    body: String(
                        localized: "This operation is still running. Undo it after it finishes.",
                        comment: "Explains why running batches cannot undo"))
            } catch {
                let failure = error as NSError
                logger.error(
                    "Undo history write failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
                )
            }
            await refreshRecent()
        }
    }

    private func notifyUndo(_ outcomes: [UndoOutcome]) {
        let restored = outcomes.filter { $0 == .restored }.count
        let problem = outcomes.lazy.compactMap { outcome -> String? in
            switch outcome {
            case .restored: nil
            case .skipped(let reason, let path):
                UserMessages.describe(reason, file: URL(fileURLWithPath: path).lastPathComponent)
            case .failed(let error, let path):
                UserMessages.describe(error, file: URL(fileURLWithPath: path).lastPathComponent)
            }
        }.first
        let summary = String(localized: "\(restored) of \(outcomes.count) restored", comment: "Undo notification body")
        notifier.notify(
            title: String(localized: "Undo", comment: "Notification title after undo"),
            body: [summary, problem].compactMap { $0 }.joined(separator: "\n")
        )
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
        downloadSessions.removeValue(forKey: id)
        pendingDownloadItems.removeValue(forKey: id)
        sessionOrder.removeAll { $0 == id }
    }

    func compare(_ id: UUID) {
        guard let session = sessions[id] else { return }
        comparisonHost.show(title: String(localized: "Compare Results"), onClose: {}) { _ in
            ActivityComparisonPanel(session: session)
        }
    }

    func canRetry(_ id: UUID) -> Bool {
        (sessions[id]?.canRetry == true || downloadSessions[id]?.canRetry == true)
            && !validatingRetries.contains(id)
    }

    func retry(_ id: UUID) {
        if let session = downloadSessions[id] {
            guard !terminating, session.canRetry,
                let request = session.request.retryingFailed(session.outcome)
            else { return }
            do {
                try runDownloads(request)
                downloadSessions[id]?.retryStarted = true
            } catch {
                presentFailure?(.folderDownloadMedia, UserMessages.describeActivity(error))
            }
            return
        }
        guard !terminating, sessions[id] != nil, canRetry(id) else { return }
        validateRetry(id, beginning: { try $0.beginRetry() }) { session, request in
            self.presentRetry(id, request: request, settings: session.settings)
        }
    }

    func resolveDownloads(_ id: UUID, indices: [Int], approve: Bool) {
        guard !terminating, var session = downloadSessions[id], !indices.isEmpty,
            Set(indices).isSubset(of: session.pending)
        else { return }
        let work = indices.compactMap { pendingDownloadItems[id]?.removeValue(forKey: $0) }
        session.pending.subtract(indices)
        if session.pending.isEmpty { pendingDownloadItems.removeValue(forKey: id) }
        if approve { session.approved.formUnion(indices) }
        downloadSessions[id] = session
        guard approve else { return }
        let request = MediaDownloadRequest(
            destination: session.request.destination,
            selections: indices.map { session.request.selections[$0] })
        let batch = Batch(operation: .folderDownloadMedia, items: work)
        _ = run(settings: settings.planning, request: nil, downloadRequest: request) { batch }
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
            self.launchRetry(id, request: request)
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
                presentFailure?(session.request.op, UserMessages.describeActivity(error))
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

    private func launchRetry(_ id: UUID, request: OperationRequest) {
        guard let session = sessions[id] else { return }
        let task = run(settings: session.settings, request: request) {
            session.retryBatch(for: request)
        }
        Task {
            _ = await task.value
            self.sessions[id]?.endRetry()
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

    func refreshRecent() async {
        recent = Array(await engine.history.records.suffix(Self.recentCount).reversed())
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
        active[index].elapsedSeconds = progress.elapsedSeconds
    }

    private func forget(_ id: UUID) {
        runningJobs[id] = nil
        active.removeAll { $0.id == id }
    }

    private func finish(_ outcome: BatchOutcome, request: OperationRequest?, settings: Settings, activeID: UUID) {
        if let request {
            let session = ActivitySession(request: request, settings: settings, outcome: outcome)
            sessions[outcome.batchID] = session
            rememberSession(outcome.batchID)
        }
        let batch = active.first { $0.id == activeID }
        forget(activeID)
        guard !terminating else { return }
        if outcome.operation == .archiveHatchExtract { refreshExtractions() }
        completed.insert(
            CompletedBatch(
                date: Date(), operation: outcome.operation, summary: BatchSummary(outcome, fileNames: batch?.fileNames),
                hasFailures: Self.hasFailures(outcome)),
            at: 0)
        completed = Array(completed.prefix(Self.recentCount))
        if let text = outcome.clipboardText {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        if let report = outcome.reportText { presentReport?(report, outcome.operation) }
        let questions = zip(outcome.inputs, outcome.outcomes).compactMap { inputs, result -> (URL, InvalidInput)? in
            guard case .failed(.invalidInput(let reason)) = result, Self.asksUser(reason), let url = inputs.first
            else { return nil }
            return (url, reason)
        }
        let asked =
            request.flatMap { request in
                questions.first.map { askAgain?(request, questions.map(\.0), $0.1) ?? false }
            } ?? false
        let shownInActivity = batch.map { showsFinished?($0, outcome) ?? false } ?? false
        // Only the banner can open Privacy settings.
        let needsBanner = !shownInActivity || Self.deniedPermission(outcome)
        if needsBanner, !asked || questions.count < outcome.outcomes.count {
            notifier.notify(outcome, fileNames: batch?.fileNames)
        }
        Task { await refreshRecent() }
    }

    private func rememberSession(_ id: UUID) {
        sessionOrder.append(id)
        while sessionOrder.count > Self.sessionCount,
            let index = sessionOrder.firstIndex(where: { downloadSessions[$0]?.pending.isEmpty != false })
        {
            let expired = sessionOrder.remove(at: index)
            sessions.removeValue(forKey: expired)
            downloadSessions.removeValue(forKey: expired)
        }
    }

    // User cancellation is not a failure.
    private static func hasFailures(_ outcome: BatchOutcome) -> Bool {
        outcome.historyFailed
            || outcome.outcomes.contains { result in
                guard case .failed(let error) = result else { return false }
                if outcome.operation == .folderDownloadMedia, case .invalidInput(.unpreservedStreams) = error {
                    return false
                }
                return error != .cancelled
            }
    }

    private static func deniedPermission(_ outcome: BatchOutcome) -> Bool {
        outcome.outcomes.contains { result in
            guard case .failed(.permissionDenied) = result else { return false }
            return true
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
