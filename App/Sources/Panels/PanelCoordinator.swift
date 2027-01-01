import AppKit
import Engine
import Foundation
import MenuCatalog
import SwiftUI
import UniformTypeIdentifiers
import os

@MainActor
final class PanelCoordinator {
    private let host = PanelHost()
    private let featureHost = FeatureWindowHost()
    private var downloadWindows: [UUID: (window: NSWindow, model: MediaDownloadModel)] = [:]
    private let jobs: JobCenter
    private let store: SettingsStore
    private let organization: OrganizationController
    private let logger = Logger(category: "panels")

    init(jobs: JobCenter, store: SettingsStore, organization: OrganizationController) {
        self.jobs = jobs
        self.store = store
        self.organization = organization
    }

    func present(_ entry: MenuEntry, inputs: [URL]) {
        let op = entry.op
        if op == .folderRename {
            guard !inputs.isEmpty else { return }
            showRename(op, scope: RenameScope(selection: inputs))
            return
        }
        if op == .folderDownloadMedia {
            guard MenuLayout.isApplicable(entry, selection: inputs), let destination = inputs.first else { return }
            showMediaDownload(destination)
            return
        }
        let inputs = inputs.filter { url in
            let kind = FileKind(fileURL: url)
            return op.kind == .any ? kind != .folder : kind == op.kind
        }
        guard !inputs.isEmpty else {
            logger.error("No \(op.kind.rawValue, privacy: .public) inputs for \(op.rawValue, privacy: .public)")
            return
        }
        guard inputs.count >= op.minimumSelection,
            op.maximumSelection.map({ inputs.count <= $0 }) ?? true,
            entry.preset != "choose-frame" || inputs.count == 1
        else {
            logger.error("Invalid selection count for \(op.rawValue, privacy: .public)")
            return
        }
        switch op {
        case .imageEnhance: showImageEnhancement(inputs[0])
        case .audioEnhance: showAudioEnhancement(inputs[0])
        case .anyProtect: showFileProtection(inputs[0])
        case .anyShare: showFileShare(inputs)
        case .anyFindRelated: showRelatedFiles(inputs[0])
        case .imageEdit: showMediaEditor(inputs, isVideo: false)
        case .archiveBrowse: showArchiveBrowser(inputs[0])
        case .imageResize, .videoResize: showSize(op, inputs)
        case .imageCompress, .videoCompress, .audioCompress: showTargetSize(entry, inputs)
        case .videoEdit: showMediaEditor(inputs, isVideo: true)
        case .videoSpeed: showSpeed(inputs)
        case .audioTrim: presentAudioTrim(file: inputs[0])
        case .videoThumbnail where entry.preset == "choose-frame": showFramePicker(op, file: inputs[0])
        case .imageToPDF, .pdfMerge: showPageOrder(op, inputs)
        case .pdfExtractPages: showPageSelect(op, file: inputs[0])
        case .pdfEditPages: showPDFEditor(inputs[0])
        case .pdfPassword: showPDFPassword(inputs[0])
        case .pdfWatermark:
            host.show(title: MenuStrings.operationName(.pdfWatermark)) { close in
                PDFWatermarkPanel(close: close) { text in
                    close()
                    self.launch(.pdfWatermark, .pdf(.watermark(text: text)), inputs)
                }
            }
        case .folderOrganize: organization.open(roots: inputs)
        case .imageAIRename, .pdfAIRename, .folderAIRename: showAIRename(op, inputs)
        case .folderRemoveDuplicates: showDuplicates(op, inputs)
        case .folderRemoveEmpty: showEmptyFolders(op, inputs)
        case .folderAnalyze: showAnalysis(op, inputs)
        default:
            logger.error("No panel for \(op.rawValue, privacy: .public)")
        }
    }

    private func showImageEnhancement(_ source: URL) {
        let model = ImageEnhancementModel(source: source) { [jobs] batch in jobs.run(batch: batch) }
        host.show(title: MenuStrings.operationName(.imageEnhance)) { close in
            ImageEnhancementPanel(model: model, close: close)
        }
    }

    private func showAudioEnhancement(_ source: URL) {
        let model = AudioEnhancementModel(source: source) { [jobs] batch in jobs.run(batch: batch) }
        host.show(title: MenuStrings.operationName(.audioEnhance)) { close in
            AudioEnhancementPanel(model: model, close: close)
        }
    }

    private func showFileProtection(_ source: URL) {
        let model = FileProtectionModel(source: source) { [jobs] batch in jobs.run(batch: batch) }
        host.show(title: MenuStrings.operationName(.anyProtect)) { close in
            FileProtectionPanel(model: model, close: close)
        }
    }

    private func showFileShare(_ inputs: [URL]) {
        let model = FileShareModel(inputs: inputs)
        featureHost.show(
            title: MenuStrings.operationName(.anyShare), minimumSize: NSSize(width: 460, height: 560),
            onClose: { model.stop() }
        ) { close in FileSharePanel(model: model, close: close) }
    }

    private func showRelatedFiles(_ source: URL) {
        let model = RelatedFilesModel(source: source)
        featureHost.show(
            title: MenuStrings.operationName(.anyFindRelated), minimumSize: NSSize(width: 700, height: 480),
            onClose: { model.close() }
        ) { close in RelatedFilesPanel(model: model, close: close) }
    }

    @discardableResult
    func showMediaDownload(_ destination: URL, tools: MediaDownloadTools? = nil) -> MediaDownloadModel {
        if let existing = downloadWindows.values.first(where: {
            $0.window.contentViewController != nil && $0.window.attachedSheet == nil
                && $0.model.destination.standardizedFileURL.path == destination.standardizedFileURL.path
        }) {
            HostConfiguration.current.present(existing.window)
            existing.model.urlFocusRequest += 1
            return existing.model
        }
        let model = MediaDownloadModel(destination: destination, tools: tools, settings: store)
        let windowID = UUID()
        jobs.downloadRenames[windowID] = { [weak model] mapping in model?.applyRenamedURLs(mapping) }
        model.onRequestRename = { [weak self] targets in
            self?.showRename(.folderRename, scope: .downloadedItems(targets))
        }
        model.onRetryFromBatch = { [jobs, weak model] request, batchID, indices in
            try jobs.runDownload(
                request, tools: tools, model: model,
                retryOrigin: JobCenter.RetryOrigin(parentBatchID: batchID, itemIndices: indices))
        }
        let window = featureHost.show(
            title: String(localized: "yt-dlp"), minimumSize: NSSize(width: 640, height: 520),
            initialSize: NSSize(width: 820, height: 640),
            onClose: { [weak self, jobs] in
                self?.downloadWindows[windowID] = nil
                jobs.downloadRenames[windowID] = nil
                await model.close()
            }
        ) { close in
            MediaDownloadView(
                model: model, close: close, start: { try self.jobs.runDownload($0, tools: tools, model: model) },
                progress: { id in self.jobs.active.first { $0.batchID == id } })
        }
        downloadWindows[windowID] = (window, model)
        return model
    }

    private func showMediaEditor(
        _ inputs: [URL], isVideo: Bool, range: ClosedRange<Double>? = nil,
        then next: (op: OperationID, options: OperationOptions)? = nil, retryOrigin: JobCenter.RetryOrigin? = nil
    ) {
        let ordered = inputs.sorted {
            let comparison = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return comparison == .orderedSame ? $0.path < $1.path : comparison == .orderedAscending
        }
        let model = MediaEditorModel(
            urls: ordered, isVideo: isVideo, settings: store.planning, staging: jobs.engine.staging)
        model.initialVideoRange = range
        let run = { (batch: Batch, settings: Engine.Settings) -> Task<BatchOutcome?, Never> in
            let edit = self.jobs.run(batch: batch, settings: settings, editorID: model.saveSessionID)
            guard let next else { return edit }
            Task {
                guard let outcome = await edit.value, !outcome.wasCancelled else { return }
                let edited = Self.continuing(outcome)
                if !edited.isEmpty { self.launch(next.op, next.options, edited, retryOrigin: retryOrigin) }
            }
            return edit
        }
        let frameSaveSessionID = UUID()
        let runFrame = { (batch: Batch, settings: Engine.Settings) in
            self.jobs.run(batch: batch, settings: settings, editorID: frameSaveSessionID)
        }
        let session = model.editingSession(
            fileName: ordered.count == 1 ? ordered[0].displayName : nil, run: run, runFrame: runFrame)
        featureHost.show(
            title: session.fileName ?? MenuStrings.operationName(isVideo ? .videoEdit : .imageEdit),
            minimumSize: NSSize(width: 960, height: 600),
            initialSize: NSSize(width: 1280, height: 720), session: session, onClose: { await model.close() }
        ) { close in
            MediaEditorView(
                model: model, close: close, save: run,
                runFrame: runFrame,
                progress: { id in self.jobs.active.first { $0.batchID == id } }, cancelSave: self.jobs.cancel)
        }
    }

    private func showPDFEditor(_ source: URL) {
        Task {
            do {
                let session = try await offMain { try PDFPageEditSession.open(source) }
                featureHost.show(title: source.lastPathComponent, onClose: {}) { close in
                    PDFPageEditor(source: source, session: session, cancel: close) { order, stamp in
                        self.launch(.pdfEditPages, .pdf(.editPages(order: order, sourceStamp: stamp)), [source])
                        close()
                    }
                }
            } catch {
                showFailure(.pdfEditPages, error, file: source)
            }
        }
    }

    private func showPDFPassword(_ source: URL) {
        Task {
            do {
                let session = try await offMain { try PDFPasswordSession.open(source) }
                host.show(title: MenuStrings.operationName(.pdfPassword)) { close in
                    PDFPasswordPanel(session: session, close: close) { password in
                        let settings = self.store.planning
                        let batch = try await offMain { try session.batch(password: password, settings: settings) }
                        try Task.checkCancellation()
                        self.jobs.run(batch: batch, settings: settings)
                    }
                }
            } catch {
                showFailure(.pdfPassword, error, file: source)
            }
        }
    }

    private func showSpeed(_ inputs: [URL]) {
        host.show(title: MenuStrings.operationName(.videoSpeed)) { close in
            SpeedPanel(store: store, cancel: close) { speed in
                close()
                self.launch(.videoSpeed, .video(.speed(speed)), inputs)
            }
        }
    }

    /// Answers at once; edited editors refuse.
    func editorsAllowQuit() -> Bool {
        featureHost.allowsQuit()
    }

    func closeFeatureWindows() async {
        await featureHost.closeAll()
    }

    private func showArchiveBrowser(_ source: URL) {
        let model = ArchiveBrowserPanelModel(source: source, staging: jobs.engine.staging) { [jobs] batch in
            jobs.run(batch: batch)
        }
        featureHost.show(title: source.lastPathComponent, onClose: { await model.close() }) {
            ArchiveBrowserPanel(model: model, close: $0)
        }
    }

    func presentReport(_ text: String, operation op: OperationID) {
        host.show(title: MenuStrings.operationName(op)) { close in
            TextResultPanel(text: text, close: close) {
                self.saveReport(text, suggestedName: "\(MenuStrings.operationName(op)).txt", operation: op)
            }
        }
    }

    private func saveReport(
        _ text: String, suggestedName: String, operation: OperationID, contentType: UTType = .plainText
    ) {
        guard let destination = NewFileSavePanel(suggestedName: suggestedName, contentType: contentType).run() else {
            return
        }
        Task {
            let outcome = await jobs.engine.saveReport(text, to: destination, operation: operation)
            await jobs.refreshRecent()
            var messages: [String] = []
            for result in outcome.outcomes {
                switch result {
                case .succeeded(let outputs, _):
                    for output in outputs where output.lastPathComponent != destination.lastPathComponent {
                        messages.append(
                            String(
                                localized: "Saved as “\(output.lastPathComponent)”.",
                                comment: "Reports final saved name"))
                    }
                case .failed(let error):
                    messages.append(UserMessages.describe(error, file: destination.lastPathComponent))
                case .skipped(let reason):
                    messages.append(UserMessages.describe(reason, file: destination.lastPathComponent))
                }
            }
            if outcome.historyFailed {
                messages.append(
                    String(
                        localized: "Undo is unavailable because the history could not be saved.",
                        comment: "Explains missing undo history"))
            }
            guard !messages.isEmpty else { return }
            let alert = NSAlert()
            alert.messageText = MenuStrings.operationName(operation)
            alert.informativeText = messages.joined(separator: "\n")
            alert.runModal()
        }
    }

    /// Engine answers that need the user first.
    func askAgain(_ request: OperationRequest, files: [URL], reason: InvalidInput) -> Bool {
        let retryOrigin = jobs.promptOrigin
        switch (request.options, reason) {
        case (.archive(let operation), .passwordRequired), (.archive(let operation), .wrongPassword):
            showPassword(
                request.op, files, operation: operation, wasWrong: reason == .wrongPassword, retryOrigin: retryOrigin)
        case (.text(.encoding(let target, _)), .textEncodingUndetected):
            for (index, file) in files.enumerated() {
                showEncoding(request.op, file: file, retryOrigin: retryOrigin?.subset(index...index)) {
                    .encoding(target, source: $0)
                }
            }
        case (.text(.convert(let conversion, _)), .textEncodingUndetected):
            for (index, file) in files.enumerated() {
                showEncoding(request.op, file: file, retryOrigin: retryOrigin?.subset(index...index)) {
                    .convert(conversion, source: $0)
                }
            }
        case (.video(.compress), .tooLong(let limit)):
            let prefill = 0...max(limit - Self.trimHeadroomSeconds, 0)
            for (index, file) in files.enumerated() {
                showMediaEditor(
                    [file], isVideo: true, range: prefill, then: (request.op, request.options),
                    retryOrigin: retryOrigin?.subset(index...index))
            }
        default:
            return false
        }
        return true
    }

    /// Trims can overshoot the end slightly.
    private static let trimHeadroomSeconds = 1.0

    private func presentAudioTrim(file: URL) {
        let model = AudioTrimModel(url: file, staging: jobs.engine.staging, prefill: nil)
        featureHost.show(
            title: file.displayName, minimumSize: NSSize(width: 720, height: 300),
            initialSize: NSSize(width: 960, height: 320), onClose: { await model.close() }
        ) { close in
            AudioTrimPanel(model: model, cancel: close) { request in
                close()
                self.jobs.run(request)
            }
        }
    }

    private func launch(
        _ op: OperationID, _ options: OperationOptions, _ inputs: [URL], retryOrigin: JobCenter.RetryOrigin? = nil
    ) {
        jobs.run(OperationRequest(op: op, options: options, inputs: inputs), retryOrigin: retryOrigin)
    }

    private func finish<Choice: Codable>(
        _ op: OperationID, _ choice: Choice, _ options: OperationOptions, _ inputs: [URL], close: () -> Void,
        retryOrigin: JobCenter.RetryOrigin? = nil
    ) {
        store.remember(choice, for: op)
        close()
        launch(op, options, inputs, retryOrigin: retryOrigin)
    }

    private func showSize(_ op: OperationID, _ inputs: [URL]) {
        let isVideo = op == .videoResize
        let choice = store.panelValue(for: op, default: SizeChoice())
        host.show(title: MenuStrings.operationName(op)) { close in
            SizePanel(isVideo: isVideo, firstFile: inputs[0], choice: choice, cancel: close) { choice in
                guard let options = choice.options(isVideo: isVideo) else { return }
                self.finish(op, choice, options, inputs, close: close)
            }
        }
    }

    private func showTargetSize(_ entry: MenuEntry, _ inputs: [URL]) {
        let op = entry.op
        let choice = store.panelValue(for: op, default: TargetSizeChoice())
        host.show(title: MenuStrings.operationName(op)) { close in
            TargetSizePanel(
                op: op, inputs: inputs, readSettings: { self.store.settings }, staging: self.jobs.engine.staging,
                choice: choice, cancel: close
            ) {
                choice, options, previews in
                self.store.remember(choice, for: op)
                close()
                self.jobs.run(
                    OperationRequest(op: op, options: options, inputs: inputs), imagePreviews: previews,
                    sourceEntry: entry)
            }
        }
    }

    private func showFramePicker(_ op: OperationID, file: URL) {
        host.show(title: MenuStrings.operationName(op)) { close in
            FramePickerPanel(url: file, close: close) { seconds in
                close()
                self.launch(op, .video(.still(.at(seconds: seconds))), [file])
            }
        }
    }

    private func showPageOrder(_ op: OperationID, _ inputs: [URL]) {
        let isPDF = op == .pdfMerge
        let sorted = inputs.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        Task {
            let entries: [PageEntry]
            do {
                entries = try await offMain { try PageEntry.entries(for: sorted, splitsPages: isPDF) }
            } catch {
                showFailure(op, error, file: sorted[0])
                return
            }
            let actionTitle =
                isPDF
                ? String(localized: "Merge", comment: "Page order action for PDFs")
                : String(localized: "Create PDF", comment: "Page order action for images")
            host.show(title: MenuStrings.operationName(op)) { close in
                PageOrderPanel(actionTitle: actionTitle, pages: entries, cancel: close) { pages in
                    close()
                    var files: [URL] = []
                    for page in pages where !files.contains(page.file) { files.append(page.file) }
                    guard isPDF else { return self.launch(op, .image(.toPDF), files) }
                    let references = pages.compactMap { page in
                        page.pageIndex.map { PDFPageReference(file: page.file, pageIndex: $0) }
                    }
                    self.launch(op, .pdf(.merge(pages: references)), sorted)
                }
            }
        }
    }

    private func showPageSelect(_ op: OperationID, file: URL) {
        Task {
            let entries: [PageEntry]
            do {
                entries = try await offMain { try PageEntry.entries(for: [file], splitsPages: true) }
            } catch {
                showFailure(op, error, file: file)
                return
            }
            host.show(title: MenuStrings.operationName(op)) { close in
                PageSelectPanel(pages: entries, cancel: close) { pages in
                    close()
                    self.launch(op, .pdf(.extractPages(pages)), [file])
                }
            }
        }
    }

    private func showRename(_ op: OperationID, scope: RenameScope) {
        let settings = store.settings.folder
        let choice = store.panelValue(for: op, default: RenameChoice(settings: settings))
        let model = RenamePanelModel(scope: scope, settings: settings, choice: choice)
        host.show(title: MenuStrings.operationName(op)) { close in
            RenamePanel(model: model, cancel: close) { preview in
                if model.usesSequentialCommit {
                    if model.options.mode == nil { self.store.remember(model.options.choice, for: op) }
                    close()
                    self.launch(op, .sequentialRename(preview.changes), preview.changes.map(\.source))
                } else {
                    self.finish(
                        op, model.options.choice, .rename(preview.plans), preview.plans.map(\.url), close: close)
                }
            }
        }
    }

    private func showAIRename(_ op: OperationID, _ inputs: [URL]) {
        Task {
            let files: [URL]
            do {
                files =
                    op == .folderAIRename
                    ? try await offMain { try inputs.flatMap(AINaming.candidates(in:)) } : inputs
            } catch {
                showFailure(op, error, file: inputs[0])
                return
            }
            host.show(title: MenuStrings.operationName(op)) { close in
                AIRenamePanel(files: files, cancel: close) { plans in
                    close()
                    self.launch(op, .rename(plans), plans.map(\.url))
                }
            }
        }
    }

    /// Scans show in Activity, not a panel.
    private func scan<Result: Sendable>(
        _ op: OperationID, _ folders: [URL],
        _ work: @escaping @Sendable (_ progress: @escaping @Sendable (Double) -> Void) throws -> Result,
        then present: @escaping (Result) -> Void
    ) {
        Task {
            do {
                present(try await jobs.scan(op, folders: folders, work))
            } catch is CancellationError {
                return
            } catch {
                showFailure(op, error, file: folders[0])
            }
        }
    }

    private func showDuplicates(_ op: OperationID, _ inputs: [URL]) {
        let settings = store.settings
        scan(op, inputs) { progress in
            try DuplicateScanner.groups(in: inputs, settings: settings.folder, progress: progress)
        } then: { groups in
            self.host.show(title: MenuStrings.operationName(op)) { close in
                DuplicatesPanel(
                    groups: groups, roots: inputs, allowsPermanentDelete: settings.permanentDelete, cancel: close
                ) { removals, permanently in
                    close()
                    self.launch(op, .folder(.removeDuplicates(removals, permanently: permanently)), inputs)
                }
            }
        }
    }

    private func showEmptyFolders(_ op: OperationID, _ inputs: [URL]) {
        let settings = store.settings.folder
        scan(op, inputs) { progress in
            try EmptyFolderScanner.folders(in: inputs, settings: settings, progress: progress)
        } then: { folders in
            guard !folders.isEmpty else {
                self.host.show(title: MenuStrings.operationName(op)) { close in
                    NothingFound(
                        message: String(localized: "No empty folders found.", comment: "Empty folders panel"),
                        close: close)
                }
                return
            }
            guard let permanently = self.confirmEmptyRemoval(folders, roots: inputs) else { return }
            self.launch(op, .folder(.removeEmpty(folders, permanently: permanently)), inputs)
        }
    }

    private static let listedEmptyFolders = 12

    /// `nil` when cancelled.
    private func confirmEmptyRemoval(_ folders: [URL], roots: [URL]) -> Bool? {
        let listed = folders.prefix(Self.listedEmptyFolders).map { relativePath($0, roots: roots) }
        var lines = listed
        if folders.count > listed.count {
            lines.append(
                String(
                    localized: "…and \(folders.count - listed.count) more",
                    comment: "Remaining count after the listed empty folders"))
        }
        let alert = NSAlert()
        alert.messageText = String(
            AttributedString(
                localized: "Move ^[\(folders.count) empty folder](inflect: true) to the Trash?",
                comment: "Remove Empty Folders confirmation"
            ).characters)
        alert.informativeText = lines.joined(separator: "\n")
        alert.addButton(withTitle: String(localized: "Move to Trash", comment: "Empty folders panel action"))
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Panel button"))
        if store.settings.permanentDelete {
            alert.addButton(withTitle: String(localized: "Delete Permanently…")).hasDestructiveAction = true
        }
        HostConfiguration.current.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return false
        case .alertThirdButtonReturn: return confirmPermanentDelete(folders.count) ? true : nil
        default: return nil
        }
    }

    private func confirmPermanentDelete(_ count: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = String(localized: "Delete \(count) folders permanently?")
        alert.informativeText = String(localized: "Permanently deleted folders cannot be restored.")
        alert.addButton(withTitle: String(localized: "Cancel", comment: "Panel button"))
        alert.addButton(withTitle: String(localized: "Delete Permanently")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func showAnalysis(_ op: OperationID, _ folders: [URL]) {
        let settings = store.settings.folder
        scan(op, folders) { progress in
            try FolderAnalysis.scan(folders, settings: settings, progress: progress)
        } then: { analysis in
            let names = analysis.roots.map(\.requested.lastPathComponent).formatted(.list(type: .and))
            self.host.show(title: "\(MenuStrings.operationName(op)): \(names)") { close in
                AnalyzePanel(analysis: analysis, format: settings.analysisExportFormat, close: close) { format in
                    self.export(analysis, as: format, operation: op)
                }
            }
        }
    }

    private func export(_ analysis: FolderAnalysis, as format: AnalysisExportFormat, operation op: OperationID) {
        let report: String
        do {
            report = try analysis.serialized(as: format)
        } catch {
            showFailure(op, error, file: analysis.folder)
            return
        }
        guard let contentType = UTType(filenameExtension: format.pathExtension, conformingTo: .text) else {
            showFailure(op, EngineError.commitFailed("\(format.rawValue) type unavailable"), file: analysis.folder)
            return
        }
        saveReport(
            report, suggestedName: "\(analysis.folder.lastPathComponent) analysis.\(format.pathExtension)",
            operation: op, contentType: contentType)
    }

    /// Files the next chained step consumes.
    private static func continuing(_ outcome: BatchOutcome) -> [URL] {
        zip(outcome.inputs, outcome.outcomes).flatMap { inputs, result -> [URL] in
            switch result {
            case .succeeded(let outputs, _): outputs
            case .skipped: inputs
            case .failed: []
            }
        }
    }

    private func showPassword(
        _ op: OperationID, _ archives: [URL], operation: ArchiveOperation, wasWrong: Bool,
        retryOrigin: JobCenter.RetryOrigin?
    ) {
        host.show(title: MenuStrings.operationName(op)) { close in
            PasswordPanel(archives: archives, wasWrong: wasWrong, cancel: close) { password, forAll in
                close()
                let now = forAll ? archives : [archives[0]]
                let unlocked: ArchiveOperation
                if case .hatchExtract(_, let sessionID) = operation {
                    unlocked = .hatchExtract(password: password, sessionID: sessionID)
                } else {
                    unlocked = .extract(password: password)
                }
                self.launch(op, .archive(unlocked), now, retryOrigin: retryOrigin?.subset(now.indices))
                let later = Array(archives.dropFirst(now.count))
                if !later.isEmpty {
                    self.showPassword(
                        op, later, operation: operation, wasWrong: false,
                        retryOrigin: retryOrigin?.subset(now.count...))
                }
            }
        }
    }

    private func showEncoding(
        _ op: OperationID, file: URL, retryOrigin: JobCenter.RetryOrigin?,
        operation: @escaping (SourceTextEncoding) -> TextOperation
    ) {
        let encoding = store.panelValue(for: op, default: SourceTextEncoding.cp932)
        host.show(title: MenuStrings.operationName(op)) { close in
            EncodingPanel(file: file, encoding: encoding, cancel: close) { source in
                self.finish(op, source, .text(operation(source)), [file], close: close, retryOrigin: retryOrigin)
            }
        }
    }

    private func showFailure(_ op: OperationID, _ error: any Error, file: URL) {
        let engineError = EngineError.wrapping(error, path: file.path)
        showFailure(
            op, message: UserMessages.describe(engineError, file: file.lastPathComponent),
            context: IssueFailureContext(error: engineError, operation: op))
    }

    func showFailure(_ op: OperationID, message: String, context: IssueFailureContext? = nil) {
        showFailure(
            title: MenuStrings.operationName(op), message: message,
            context: context ?? IssueFailureContext(area: IssueArea(operation: op), operation: op, category: .none))
    }

    func showFailure(title: String, message: String, context: IssueFailureContext? = nil) {
        host.show(title: title) { close in
            PanelFailure(message: message, close: close, reportContext: context, reportIssue: jobs.onReportIssue)
        }
    }
}

extension JobCenter.RetryOrigin {
    fileprivate func subset(_ positions: some RangeExpression<Int>) -> Self {
        Self(parentBatchID: parentBatchID, itemIndices: Array(itemIndices[positions]))
    }
}
