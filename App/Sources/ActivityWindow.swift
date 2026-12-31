import AppKit
import Engine
import MenuCatalog
import Observation
import SwiftUI

@MainActor
final class ActivityWindow: NSObject, NSWindowDelegate {
    private static let frameName = "Activity"
    private static let topMargin: CGFloat = 96

    private let jobs: JobCenter
    private let notifier: BatchNotifier
    private let log = ActivityLog()
    private var panel: NSPanel?

    init(jobs: JobCenter, notifier: BatchNotifier) {
        self.jobs = jobs
        self.notifier = notifier
        super.init()
        jobs.onStart = { [weak self] in self?.started($0) }
        jobs.onScanEnd = { [weak self] in self?.scanEnded($0) }
        jobs.showsFinished = { [weak self] in self?.finished($0, outcome: $1) ?? false }
        jobs.onResolved = { [weak self] in self?.resolved($0) }
        jobs.hasRetainedRows = { [weak self] in self?.log.rows.isEmpty == false }
    }

    func started(_ batch: JobCenter.ActiveBatch) {
        log.rows.append(
            ActivityRow(id: batch.id, batchID: batch.batchID, operation: batch.operation, itemCount: batch.itemCount))
    }

    static func isPresented(_ panel: NSWindow?) -> Bool {
        panel?.isVisible == true && panel?.isOnActiveSpace == true
    }

    /// Visible results need no duplicate banner.
    func finished(_ batch: JobCenter.ActiveBatch, outcome: BatchOutcome) -> Bool {
        guard let index = log.rows.firstIndex(where: { $0.id == batch.id }) else { return false }
        let wasVisible = Self.isPresented(panel)
        let result = jobs.activityResult(for: outcome)
        let pending = jobs.downloadSessions[batch.batchID]?.pending.isEmpty == false
        let paused = outcome.details.contains { $0.pausedArchiveSessionID != nil } && !jobs.pausedExtractions.isEmpty
        var row = log.rows.remove(at: index)
        if result.needsConfirmation || pending || result.isFailure {
            row.result = result
            log.rows.append(row)
            trimCompleted()
            if !jobs.terminating { present(activating: false) }
        } else {
            jobs.dismissSession(batch.batchID)
            hideIfEmpty()
        }
        guard !jobs.terminating, result.itemCount > 0 || result.isFailure else { return false }
        if paused {
            AccessibilityNotification.Announcement(String(localized: "Paused.")).post()
        } else if wasVisible || Self.isPresented(panel) {
            let operation = MenuStrings.operationName(batch.operation)
            AccessibilityNotification.Announcement(
                String(localized: "\(operation): \(result.summary)", comment: "VoiceOver batch completion")
            ).post()
        }
        return Self.isPresented(panel) && (paused || log.rows.contains { $0.id == batch.id })
    }

    private func trimCompleted() {
        let finished = log.rows.filter { $0.result != nil && !awaitsAnswer($0) }
        for old in finished.dropLast(20) { dismiss(old.id) }
    }

    private func resolved(_ outcome: BatchOutcome) {
        guard let index = log.rows.firstIndex(where: { $0.batchID == outcome.batchID }) else { return }
        let remaining = jobs.activityResult(for: outcome)
        if remaining.needsConfirmation || remaining.isFailure {
            log.rows[index].result = remaining
        } else {
            dismiss(log.rows[index].id)
        }
        trimCompleted()
    }

    private func awaitsAnswer(_ row: ActivityRow) -> Bool {
        if let download = jobs.downloadSessions[row.batchID] { return !download.pending.isEmpty }
        return row.result?.needsConfirmation == true && jobs.sessions[row.batchID]?.approvedStreamOmission != true
    }

    func scanEnded(_ id: UUID) {
        log.rows.removeAll { $0.id == id }
        hideIfEmpty()
    }

    func show(activating: Bool = true) {
        guard !log.rows.isEmpty || !jobs.pausedExtractions.isEmpty else { return }
        log.showsProgress = true
        present(activating: activating)
    }

    private func present(activating: Bool) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        HostConfiguration.current.present(panel, activating: activating, followsFinder: false)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        log.showsProgress = false
        for row in log.rows where row.result != nil {
            if awaitsAnswer(row) {
                jobs.keepOnlyQuestions(row.batchID)
                if row.result?.isFailure == true { notifier.dismiss(batchID: row.batchID) }
            } else {
                dismiss(row.id)
            }
        }
        sender.orderOut(nil)
        return false
    }

    func dismiss(_ id: UUID) {
        guard let index = log.rows.firstIndex(where: { $0.id == id }), log.rows[index].result != nil else { return }
        let row = log.rows.remove(at: index)
        jobs.dismissSession(row.batchID)
        notifier.dismiss(batchID: row.batchID)
        hideIfEmpty()
    }

    func dismissBatch(_ batchID: UUID) {
        guard let row = log.rows.first(where: { $0.batchID == batchID && $0.result != nil }) else { return }
        dismiss(row.id)
    }

    private func hideIfEmpty() {
        if log.visibleRows.isEmpty && jobs.pausedExtractions.isEmpty {
            log.showsProgress = false
            panel?.orderOut(nil)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered,
            defer: true)
        panel.title = String(localized: "MacEase Activity", comment: "Activity window title")
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        // Finder may be in full screen.
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.delegate = self
        let view = ActivityView(log: log, jobs: jobs, dismiss: { [weak self] in self?.dismiss($0) })
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.preferredContentSize]
        panel.contentViewController = controller
        panel.setContentSize(controller.view.fittingSize)
        if !panel.setFrameUsingName(Self.frameName) { placeAtTop(panel) }
        panel.setFrameAutosaveName(Self.frameName)
        return panel
    }

    private func placeAtTop(_ panel: NSPanel) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(
            NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - Self.topMargin - size.height))
    }
}

@MainActor
@Observable
private final class ActivityLog {
    var rows: [ActivityRow] = []
    var showsProgress = false
    var visibleRows: [ActivityRow] { showsProgress ? rows : rows.filter { $0.result != nil } }
}

private struct ActivityRow: Identifiable {
    let id: UUID
    let batchID: UUID
    let operation: OperationID
    let itemCount: Int
    var result: ActivityResult?
}

struct ActivityProblem {
    let message: String
    let isFailure: Bool
    var technicalDetail: String?
    var permissionLocation: PermissionLocation?

    var reportContext: IssueFailureContext?

    init(message: String, isFailure: Bool, reportContext: IssueFailureContext? = nil) {
        self.reportContext = reportContext
        self.message = message
        self.isFailure = isFailure
    }

    init(_ error: EngineError, file: String, download: Bool = false, operation: OperationID? = nil) {
        let source = operation ?? (download ? .folderDownloadMedia : nil)
        reportContext = IssueFailureContext(error: error, operation: source)
        if source == .folderDownloadMedia, case .decodeFailed = error {
            message = UserMessages.describeDownloadFailure(error, title: file)
            isFailure = true
            return
        }
        message = UserMessages.describeResult(error, file: file)
        isFailure = error != .cancelled
        technicalDetail = UserMessages.technicalDetail(error)
        if case .permissionDenied(let location) = error { permissionLocation = location }
    }
}

struct ActivityWarning {
    let message: String
    let file: String
    var count: Int

    var summary: String {
        count == 1
            ? String(localized: "“\(file)”: \(message)", comment: "File warning in batch results")
            : String(localized: "\(count) files: \(message)", comment: "Grouped file warning in Activity")
    }
}

/// A question, not a failure.
struct ActivityConfirmation {
    let index: Int
    let file: String
    let streams: [UnpreservedStream]
}

struct ActivityResult {
    enum Status {
        case done
        case problems
        case cancelled
        case failed
        case awaitingConfirmation
    }

    let status: Status
    let itemCount: Int
    /// Includes skips, which are not problems.
    let problems: [ActivityProblem]
    let confirmations: [ActivityConfirmation]
    let operation: OperationID
    let replacesOriginals: Bool
    let warnings: [ActivityWarning]
    let skipped: Int
    let batchSummary: BatchSummary
    var details: String { batchSummary.details }
    let hasHistory: Bool

    init(
        _ outcome: BatchOutcome, fileNames: [String]? = nil, awaitingConsent session: ActivitySession? = nil,
        excluding resolved: Set<Int> = [], questionsOnly: Bool = false
    ) {
        var problems: [ActivityProblem] = []
        var aborted: [ActivityProblem] = []
        var confirmations: [ActivityConfirmation] = []
        var warnings: [ActivityWarning] = []
        var warningDetails: [String] = []
        var succeeded = 0
        var failed = 0
        var skipped = 0
        var cancelled = false
        let questions = session?.unpreservedStreamsByItem ?? [:]
        let names = fileNames?.count == outcome.inputs.count ? fileNames : nil
        itemCount = outcome.outcomes.count - resolved.intersection(outcome.outcomes.indices).count
        for index in outcome.outcomes.indices where !resolved.contains(index) {
            let result = outcome.outcomes[index]
            let file = names?[index] ?? outcome.inputs[index].first?.lastPathComponent ?? ""
            if outcome.operation == .folderDownloadMedia,
                case .failed(.invalidInput(.unpreservedStreams(let streams))) = result
            {
                confirmations.append(ActivityConfirmation(index: index, file: file, streams: streams))
                continue
            }
            if let streams = questions[index] {
                confirmations.append(ActivityConfirmation(index: index, file: file, streams: streams))
                continue
            }
            switch result {
            case .succeeded(_, let itemWarnings):
                succeeded += 1
                var itemMessages: [String] = []
                for warning in itemWarnings {
                    let message = UserMessages.describe(warning)
                    guard !itemMessages.contains(message) else { continue }
                    itemMessages.append(message)
                    if !resolved.isEmpty { warningDetails.append(String(localized: "“\(file)”: \(message)")) }
                    if let index = warnings.firstIndex(where: { $0.message == message }) {
                        warnings[index].count += 1
                    } else {
                        warnings.append(ActivityWarning(message: message, file: file, count: 1))
                    }
                }
            case .skipped(let reason):
                skipped += 1
                problems.append(ActivityProblem(message: UserMessages.describe(reason, file: file), isFailure: false))
            case .failed(.cancelled):
                cancelled = true
            case .failed(.renameGroupAborted):
                failed += 1
                aborted.append(ActivityProblem(.renameGroupAborted, file: file, operation: outcome.operation))
            case .failed(let error):
                failed += 1
                problems.append(ActivityProblem(error, file: file, operation: outcome.operation))
            }
        }
        problems += aborted
        if outcome.historyFailed && !questionsOnly {
            problems.append(
                ActivityProblem(
                    message: String(localized: "Undo is unavailable because the history could not be saved."),
                    isFailure: true,
                    reportContext: IssueFailureContext(error: .historyPersistenceFailed, operation: outcome.operation)))
        }
        if cancelled {
            status = .cancelled
        } else if succeeded + failed + skipped == 0, !confirmations.isEmpty {
            status = .awaitingConfirmation
        } else if succeeded == 0, failed > 0, confirmations.isEmpty {
            status = .failed
        } else {
            status = problems.isEmpty ? .done : .problems
        }
        self.problems = problems
        self.confirmations = confirmations
        operation = outcome.operation
        replacesOriginals = session?.replacesOriginals ?? false
        self.warnings = warnings
        self.skipped = skipped
        if resolved.isEmpty && !questionsOnly {
            batchSummary = BatchSummary(outcome, fileNames: fileNames, awaitingConsent: questions)
        } else {
            batchSummary = BatchSummary(
                outcome: outcome, succeeded: succeeded, failed: failed, skipped: skipped, problems: problems,
                confirmations: confirmations, warningDetails: warningDetails, questionsOnly: questionsOnly)
        }
        hasHistory = !questionsOnly && outcome.record != nil
    }

    var needsConfirmation: Bool { !confirmations.isEmpty || status == .awaitingConfirmation }
    var noteCount: Int { warnings.reduce(0) { $0 + $1.count } }
    var hasCondensedWarnings: Bool { warnings.contains { $0.count > 1 } }
    var isFailure: Bool { problems.contains(where: \.isFailure) }

    var systemImage: String {
        if isFailure { return "xmark.octagon.fill" }
        return status == .done ? "checkmark.circle.fill" : "info.circle"
    }

    var confirmationStreams: [UnpreservedStream] {
        UnpreservedStream.allCases.filter { kind in confirmations.contains { $0.streams.contains(kind) } }
    }

    /// Status and pending question together.
    var summary: String {
        guard !confirmations.isEmpty, status != .awaitingConfirmation else { return statusText }
        return [statusText, UserMessages.confirmationCount(confirmations.count)].joined(separator: " ")
    }

    var statusText: String {
        switch status {
        case .awaitingConfirmation: UserMessages.confirmationCount(confirmations.count)
        case .done: String(localized: "Done.", comment: "Activity status")
        case .cancelled: String(localized: "Cancelled.", comment: "Activity status")
        case .failed: String(localized: "Failed.", comment: "Activity status")
        case .problems where skipped == problems.count:
            String(localized: "Finished — \(skipped) skipped.", comment: "Activity status without problems")
        case .problems where skipped > 0:
            String(
                AttributedString(
                    localized:
                        "Finished with ^[\(problems.count - skipped) problem](inflect: true), \(skipped) skipped.",
                    comment: "Activity status"
                ).characters)
        case .problems:
            String(
                AttributedString(
                    localized: "Finished with ^[\(problems.count) problem](inflect: true).",
                    comment: "Activity status"
                ).characters)
        }
    }
}

private extension BatchSummary {
    init(
        outcome: BatchOutcome, succeeded: Int, failed: Int, skipped: Int, problems: [ActivityProblem],
        confirmations: [ActivityConfirmation], warningDetails: [String], questionsOnly: Bool
    ) {
        let name = MenuStrings.operationName(outcome.operation)
        title = succeeded == 0 && failed > 0 ? String(localized: "\(name) failed") : name
        var counts = [String(localized: "\(succeeded) done")]
        if skipped > 0 { counts.append(String(localized: "\(skipped) skipped")) }
        if failed > 0 { counts.append(String(localized: "\(failed) failed")) }
        if !warningDetails.isEmpty { counts.append(UserMessages.noteCount(warningDetails.count)) }
        let summary = counts.formatted(.list(type: .and))
        let questions = confirmations.map { UserMessages.streamsStatement(file: $0.file, streams: $0.streams) }
        let historyNote = outcome.historyFailed && !questionsOnly ? problems.last?.message : nil
        let firstProblem = failed + skipped > 0 ? problems.first?.message : questions.first
        body = [summary, firstProblem, historyNote].compactMap { $0 }.joined(separator: "\n")
        let reasons = problems.map { problem in
            [problem.message, problem.technicalDetail].compactMap { $0 }.joined(separator: " ")
        }
        var lines = [summary] + reasons + questions + warningDetails
        if let report = outcome.reportText { lines.append(report) }
        details = lines.joined(separator: "\n")
    }
}

private struct ActivityProblemView: View {
    let problem: ActivityProblem
    let reportIssue: ((IssueFailureContext) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(problem.message, systemImage: problem.isFailure ? "xmark.octagon.fill" : "info.circle")
                .foregroundStyle(problem.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
            if let location = problem.permissionLocation {
                Button("Open Privacy Settings") {
                    SystemSettingsPane.open(SystemSettingsPane.permissionAccess(location))
                }
                .controlSize(.small)
            }
            if problem.isFailure, let context = problem.reportContext, let reportIssue {
                Button("Report Issue…") { reportIssue(context) }
                    .buttonStyle(.link)
                    .controlSize(.small)
            }
            if let detail = problem.technicalDetail {
                DisclosureGroup(String(localized: "Details")) {
                    Text(verbatim: detail)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}

private struct StreamOmissionOffer: View {
    let confirmations: [ActivityConfirmation]
    let streams: [UnpreservedStream]
    let operation: OperationID
    let replacesOriginals: Bool
    let enabled: Bool
    var decline: (() -> Void)? = nil
    let proceed: () -> Void

    private static let spacing: CGFloat = 6
    private static let fileColumnWidth: CGFloat = 180

    var body: some View {
        GroupBox {
            content(streams)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Self.spacing / 2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(.callout)
    }

    private func content(_ streams: [UnpreservedStream]) -> some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            if let only = confirmations.first, confirmations.count == 1 {
                Text(UserMessages.streamsStatement(file: only.file, streams: only.streams))
            } else {
                Text(UserMessages.streamsListIntroduction)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Self.spacing * 2, verticalSpacing: 2) {
                    ForEach(Array(confirmations.enumerated()), id: \.offset) { _, confirmation in
                        GridRow {
                            Text(verbatim: confirmation.file)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: Self.fileColumnWidth, alignment: .leading)
                            Text(UserMessages.unpreservedStreams(confirmation.streams))
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(streams, id: \.self) { Text(UserMessages.consequence(of: $0, operation: operation)) }
            }
            .foregroundStyle(.secondary)
            if operation == .folderDownloadMedia {
                Text("If you decline, nothing is saved for the listed downloads.").foregroundStyle(.secondary)
            } else {
                Text(
                    UserMessages.streamOmissionConsequence(
                        files: confirmations.map(\.file), replacesOriginals: replacesOriginals)
                )
                .foregroundStyle(.secondary)
            }
            HStack {
                Button(UserMessages.continueWithout(streams), action: proceed)
                    .buttonStyle(.borderedProminent)
                    .disabled(!enabled)
                if let decline { Button("Discard Download", action: decline) }
            }
            .controlSize(.small)
        }
    }
}

private struct ActivityView: View {
    let log: ActivityLog
    let jobs: JobCenter
    let dismiss: (UUID) -> Void

    @State private var contentHeight: CGFloat = 0

    private static let width: CGFloat = 420
    private static let maximumHeight: CGFloat = 480
    private static let rowSpacing: CGFloat = 14

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                ForEach(jobs.pausedExtractions) { session in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(MenuStrings.operationName(.archiveHatchExtract)).font(.headline)
                        Text(session.input.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text(String(localized: "Paused.")).foregroundStyle(.secondary)
                        HStack {
                            Button(String(localized: "Resume")) { jobs.resume(session) }
                            Spacer()
                            Button(String(localized: "Show in Finder")) { jobs.revealExtraction(session) }
                        }
                        .controlSize(.small)
                    }
                    Divider()
                }
                ForEach(Array(log.visibleRows.enumerated()), id: \.element.id) { position, row in
                    if position > 0 { Divider() }
                    ActivityRowView(
                        row: row, running: jobs.active.first { $0.id == row.id }, jobs: jobs,
                        dismiss: { dismiss(row.id) })
                }
            }
            .padding()
            .onGeometryChange(for: CGFloat.self) {
                $0.size.height
            } action: {
                contentHeight = $0
            }
        }
        .frame(width: Self.width, height: min(contentHeight, Self.maximumHeight))
    }
}

private struct ActivityRowView: View {
    let row: ActivityRow
    let running: JobCenter.ActiveBatch?
    let jobs: JobCenter
    let dismiss: () -> Void

    private static let lineSpacing: CGFloat = 6
    private static let visibleNotices = 5

    var body: some View {
        VStack(alignment: .leading, spacing: Self.lineSpacing) {
            if let running {
                progress(running)
            } else if let result = row.result {
                finished(result)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var operationName: String { MenuStrings.operationName(row.operation) }

    private var title: some View {
        let count = row.result?.itemCount ?? row.itemCount
        return Text(verbatim: count > 1 ? "\(operationName) (\(count))" : operationName)
            .font(.headline)
    }

    private func progress(_ batch: JobCenter.ActiveBatch) -> some View {
        let pausesExtraction = batch.canPauseArchiveExtraction
        let stopTitle = pausesExtraction ? String(localized: "Pause") : String(localized: "Stop")
        return HStack(spacing: Self.lineSpacing * 2) {
            VStack(alignment: .leading, spacing: Self.lineSpacing) {
                title
                if batch.isScan, batch.scanFraction == nil {
                    ProgressView()
                        .progressViewStyle(.linear)
                } else if let fraction = batch.isScan ? batch.scanFraction : batch.currentFileFraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                if !batch.isScan {
                    Text(
                        String(
                            localized: "\(batch.completedItems) of \(batch.itemCount) completed",
                            comment: "Activity completed item count")
                    )
                    .monospacedDigit()
                }
                if let status = runningStatus(batch) {
                    Text(status)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            Button {
                jobs.cancel(batch.id)
            } label: {
                Label(stopTitle, systemImage: pausesExtraction ? "pause.circle.fill" : "xmark.circle.fill")
                    .labelStyle(.iconOnly)
                    .imageScale(.large)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(stopTitle)
            .accessibilityLabel(
                pausesExtraction
                    ? Text("Pause \(operationName)", comment: "Activity pause button for VoiceOver")
                    : Text("Stop \(operationName)", comment: "Activity stop button for VoiceOver"))
        }
    }

    private func runningStatus(_ batch: JobCenter.ActiveBatch) -> String? {
        if batch.isScan {
            return String(
                localized: "Scanning \(batch.fileNames.formatted(.list(type: .and)))…",
                comment: "Activity status while scanning folders")
        }
        guard let file = batch.currentFileName, let index = batch.currentItem else { return nil }
        let phase = batch.itemPhases.indices.contains(index) ? UserMessages.describe(batch.itemPhases[index]) : ""
        return phase.isEmpty ? file : "\(file) · \(phase)"
    }

    @ViewBuilder private func fileStatus(
        _ outcome: ItemOutcome, file: String, question: [UnpreservedStream]? = nil
    ) -> some View {
        if let question {
            confirmationStatus(question, pending: UserMessages.streamsStatement(file: file, streams: question))
        } else {
            itemStatus(outcome, file: file)
        }
    }

    @ViewBuilder private func itemStatus(_ outcome: ItemOutcome, file: String) -> some View {
        switch outcome {
        case .succeeded(_, let warnings):
            if [OperationID.imageCompress, .videoCompress, .audioCompress, .pdfCompress].contains(row.operation) {
                Label("Compression complete.", systemImage: "checkmark.circle.fill")
            } else if [OperationID.imageConvert, .videoConvert, .audioConvert].contains(row.operation) {
                Label("Conversion complete.", systemImage: "checkmark.circle.fill")
            } else {
                Label("Done.", systemImage: "checkmark.circle.fill")
            }
            let messages = warnings.map { UserMessages.describe($0) }
            var seen = Set<String>()
            let unique = messages.filter { seen.insert($0).inserted }
            notes(unique, count: unique.count)
        case .skipped(let reason): Text(UserMessages.describe(reason, file: file)).foregroundStyle(.secondary)
        case .failed(let error):
            ActivityProblemView(
                problem: ActivityProblem(error, file: file, operation: row.operation), reportIssue: jobs.onReportIssue)
        }
    }

    @ViewBuilder private func confirmationStatus(_ streams: [UnpreservedStream], pending: String) -> some View {
        if jobs.sessions[row.batchID]?.approvedStreamOmission == true {
            Label(UserMessages.continuedWithout(streams), systemImage: "arrow.down.circle")
                .foregroundStyle(.secondary)
        } else {
            Label {
                Text(pending)
            } icon: {
                Image(systemName: "questionmark.circle.fill").foregroundStyle(.tint)
            }
        }
    }

    @ViewBuilder private func notes(_ messages: [String], count: Int) -> some View {
        if count > 0 {
            DisclosureGroup {
                ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                    Text(message).fixedSize(horizontal: false, vertical: true)
                }
            } label: {
                Label(UserMessages.noteCount(count), systemImage: "info.circle")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    private func fileResult(_ session: ActivitySession, index: Int) -> some View {
        let outcome = session.outcome
        let details = outcome.details[index]
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: outcome.inputs[index].first?.lastPathComponent ?? "")
                .lineLimit(1).truncationMode(.middle)
            fileStatus(
                outcome.outcomes[index], file: outcome.inputs[index].first?.lastPathComponent ?? "",
                question: row.result?.confirmations.first { $0.index == index }?.streams)
            Text("\(details.elapsedSeconds.formatted(.number.precision(.fractionLength(1)))) sec")
                .monospacedDigit().foregroundStyle(.secondary)
            if details.outputBytes > 0 {
                Text(verbatim: "\(details.originalBytes.fileSize) → \(details.outputBytes.fileSize)")
                    .monospacedDigit()
                if details.originalBytes > 0 {
                    Text(UserMessages.sizeChange(original: details.originalBytes, output: details.outputBytes))
                        .foregroundStyle(.secondary)
                }
            }
            if let image = details.image {
                if image.reducedDimensions { Text("Dimensions reduced").foregroundStyle(.secondary) }
                if image.quantized {
                    if let colors = image.paletteColors {
                        Text("Palette: up to \(colors) colors").foregroundStyle(.secondary)
                    } else {
                        Text("Colors reduced").foregroundStyle(.secondary)
                    }
                }
                if image.frameCount > 1 || image.isMultiPage {
                    Text("Animated and multipage images cannot be compared.").foregroundStyle(.secondary)
                }
                Text(
                    verbatim:
                        "\(image.originalWidth) × \(image.originalHeight) → \(image.outputWidth) × \(image.outputHeight)"
                )
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func downloadResult(_ session: JobCenter.DownloadSession, index: Int) -> some View {
        let name = session.request.selections[index].source.title
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
            if case .failed(.invalidInput(.unpreservedStreams(let streams))) = session.outcome.outcomes[index] {
                if session.pending.contains(index) {
                    confirmationStatus(streams, pending: UserMessages.streamsStatement(file: name, streams: streams))
                } else if session.approved.contains(index) {
                    Text(UserMessages.continuedWithout(streams))
                } else {
                    Text("Nothing was saved for this download.")
                }
            } else {
                fileStatus(session.outcome.outcomes[index], file: name)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private func finished(_ result: ActivityResult) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: Self.lineSpacing) {
                title
                if result.status != .awaitingConfirmation {
                    Label(result.statusText, systemImage: result.systemImage)
                        .font(.subheadline)
                        .foregroundStyle(result.isFailure ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                }
                if let session = jobs.downloadSessions[row.batchID], !result.confirmations.isEmpty {
                    if !session.pending.isEmpty {
                        Label(UserMessages.confirmationCount(session.pending.count), systemImage: "questionmark.circle")
                    } else {
                        Text("Download decisions recorded.")
                    }
                } else if !result.confirmations.isEmpty {
                    confirmationStatus(
                        result.confirmationStreams, pending: UserMessages.confirmationCount(result.confirmations.count)
                    )
                    .font(.subheadline)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(String(localized: "Dismiss", comment: "Remove a completed Activity result"))
            .accessibilityLabel(Text("Dismiss", comment: "Remove a completed Activity result"))
        }
        ForEach(Array(result.problems.prefix(Self.visibleNotices).enumerated()), id: \.offset) { _, problem in
            ActivityProblemView(problem: problem, reportIssue: jobs.onReportIssue)
        }
        if result.problems.count > Self.visibleNotices {
            DisclosureGroup(String(localized: "More Results")) {
                ForEach(Array(result.problems.dropFirst(Self.visibleNotices).enumerated()), id: \.offset) {
                    _, problem in
                    ActivityProblemView(problem: problem, reportIssue: jobs.onReportIssue)
                }
            }
            .font(.callout)
        }
        if let session = jobs.downloadSessions[row.batchID] {
            let groups = Dictionary(
                grouping: result.confirmations.filter { session.pending.contains($0.index) }, by: \.streams
            )
            .values.sorted { ($0.first?.index ?? 0) < ($1.first?.index ?? 0) }
            ForEach(groups, id: \.first?.index) { group in
                let indices = group.map(\.index)
                StreamOmissionOffer(
                    confirmations: group, streams: group.first?.streams ?? [], operation: result.operation,
                    replacesOriginals: false, enabled: true,
                    decline: {
                        jobs.resolveDownloads(row.batchID, indices: indices, approve: false)
                    }, proceed: { jobs.resolveDownloads(row.batchID, indices: indices, approve: true) })
            }
        } else if !result.confirmations.isEmpty, !(jobs.sessions[row.batchID]?.approvedStreamOmission == true) {
            StreamOmissionOffer(
                confirmations: result.confirmations, streams: result.confirmationStreams, operation: result.operation,
                replacesOriginals: result.replacesOriginals, enabled: jobs.canContinueWithoutStreams(row.batchID)
            ) {
                jobs.continueWithoutStreams(row.batchID)
            }
        }
        notes(result.warnings.map(\.summary), count: result.noteCount)
        if let session = jobs.sessions[row.batchID] {
            DisclosureGroup(String(localized: "File Results")) {
                ForEach(jobs.remainingIndices(session.outcome), id: \.self) { index in
                    fileResult(session, index: index)
                }
            }
            .font(.callout)
        } else if let session = jobs.downloadSessions[row.batchID] {
            DisclosureGroup(String(localized: "File Results")) {
                ForEach(jobs.remainingIndices(session.outcome), id: \.self) { index in
                    downloadResult(session, index: index)
                }
            }
            .font(.callout)
        }
        HStack {
            if let session = jobs.sessions[row.batchID] {
                if session.supportsComparison,
                    session.outcome.outcomes.contains(where: {
                        if case .succeeded = $0 { return true }; return false
                    })
                {
                    Button(String(localized: "Compare…")) { jobs.compare(row.batchID) }
                        .disabled(session.comparisonIndices.isEmpty)
                        .help(
                            session.comparisonIndices.isEmpty
                                ? String(localized: "Animated and multipage images cannot be compared.")
                                : String(localized: "Compare original and output images."))
                }
            }
            if !jobs.retryableIndices(row.batchID).isEmpty {
                Button(String(localized: "Retry Failed…")) { jobs.retry(row.batchID) }
                    .disabled(!jobs.canRetry(row.batchID))
            }
            if result.problems.count > Self.visibleNotices || result.hasCondensedWarnings {
                Button(String(localized: "Show All…", comment: "Activity button listing every result detail")) {
                    jobs.presentReport?(result.details, row.operation)
                }
            }
            Spacer()
            if result.hasHistory, jobs.canUndo(row.batchID) {
                Button(String(localized: "Undo", comment: "Activity button")) { jobs.undo(row.batchID) }
                    .accessibilityLabel(Text("Undo \(operationName)", comment: "Activity undo button for VoiceOver"))
            }
            if result.hasHistory {
                Button(String(localized: "Show in Finder", comment: "Activity button")) {
                    jobs.showOutputs(of: row.batchID)
                }
                .accessibilityLabel(
                    Text("Show \(operationName) results in Finder", comment: "Activity reveal button for VoiceOver"))
            }
        }
        .controlSize(.small)
    }
}
