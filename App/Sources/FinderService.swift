import AppKit
import MenuCatalog
import SwiftUI
import os

@MainActor
final class FinderService: NSObject {
    private let host = PanelHost()
    private let settings: SettingsStore
    private let jobs: JobCenter
    private let logger = Logger(category: "services")

    init(settings: SettingsStore, jobs: JobCenter) {
        self.settings = settings
        self.jobs = jobs
    }

    @objc func processFiles(
        _ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        logger.info("Finder service requested")
        let urls = Self.fileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            logger.error(
                "Finder service received no file URLs; types: \(pasteboard.types?.map(\.rawValue).joined(separator: ",") ?? "none", privacy: .public)"
            )
            error.pointee = String(localized: "Select files or folders in Finder first.") as NSString
            return
        }
        if let failure = show(urls) { error.pointee = failure as NSString }
    }

    func searchFinder(repeating id: UUID? = nil) {
        FinderSelectionReader().read(asking: true, isCurrent: { true }) { [weak self] result in
            guard let self else { return }
            let failure: String?
            switch result {
            case .success(let selection) where selection.skipped == 0 && !selection.urls.isEmpty:
                failure = show(selection.urls, finder: selection, repeating: id)
            case .failure(.automationDenied):
                failure = String(localized: "Allow MacEase to control Finder in Privacy & Security → Automation.")
            case .failure(.timedOut):
                failure = String(localized: "Finder did not respond in time. Try again.")
            default:
                failure = String(localized: "Select files or folders in Finder first.")
            }
            if let failure {
                let alert = NSAlert()
                alert.messageText = String(localized: "Quick Search")
                alert.informativeText = failure
                HostConfiguration.current.activate()
                alert.runModal()
            }
        }
    }

    private func show(_ urls: [URL], finder: FinderSelectionReader.Selection? = nil, repeating id: UUID? = nil)
        -> String?
    {
        guard let file = settings.currentMenuFile, file.hostAvailable else {
            return String(localized: "MacEase is starting. Try the service again.")
        }
        let choices: [QuickAction]
        if let id {
            guard let action = jobs.repeatAction(for: id), action.accepts(urls) else {
                return String(localized: "This operation can’t be repeated on the selected files.")
            }
            choices = [action]
        } else {
            choices = QuickAction.choices(entries: file.entries, workflows: settings.workflows, inputs: urls)
        }
        guard !choices.isEmpty else { return String(localized: "No enabled operations match this selection.") }
        let title = id == nil ? String(localized: "Quick Search") : String(localized: "Repeat on Finder Selection…")
        host.show(title: title) { close in
            ServiceOperationPanel(choices: choices, inputs: urls, repeating: id != nil, cancel: close) { action in
                if let finder, !(await Self.selectionMatches(finder)) {
                    return String(localized: "The Finder selection changed or is unavailable. Open Quick Search again.")
                }
                guard !Task.isCancelled else { return nil }
                guard let current = self.settings.currentMenuFile, current.hostAvailable,
                    id.map({ self.jobs.repeatAction(for: $0) == action && action.accepts(urls) })
                        ?? QuickAction.choices(
                            entries: current.entries, workflows: self.settings.workflows, inputs: urls
                        ).contains(action)
                else { return String(localized: "The menu changed. Close this window and choose the service again.") }
                close()
                switch action {
                case .operation(let entry): self.jobs.start(entry: entry, inputs: urls)
                case .workflow(let workflow): self.jobs.runWorkflow(workflow, inputs: urls)
                case .configured(let entry, let options):
                    self.jobs.run(.init(op: entry.op, options: options, inputs: urls), sourceEntry: entry)
                }
                return nil
            }
        }
        return nil
    }

    private static func selectionMatches(_ original: FinderSelectionReader.Selection) async -> Bool {
        await withCheckedContinuation { continuation in
            FinderSelectionReader().read(asking: false, isCurrent: { true }) { result in
                guard case .success(let current) = result else { return continuation.resume(returning: false) }
                continuation.resume(
                    returning: current.windowID == original.windowID && current.skipped == 0
                        && current.urls == original.urls)
            }
        }
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
        {
            let normalized = urls.compactMap { RequestPath.fileURL(for: $0.path) }
            return normalized.count == urls.count ? normalized : []
        }
        let filenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        guard let paths = pasteboard.propertyList(forType: filenames) as? [String] else { return [] }
        let normalized = paths.compactMap(RequestPath.fileURL)
        return normalized.count == paths.count ? normalized : []
    }
}

struct ServiceOperationPanel: View {
    let choices: [QuickAction]
    let inputs: [URL]
    let repeating: Bool
    let cancel: () -> Void
    let run: (QuickAction) async -> String?
    @State private var search = ""
    @State private var filtered: [Int] = []
    @State private var targets: [URL] = []
    @State private var selected: Int?
    @State private var pending: Task<Void, Never>?
    @State private var failure: String?
    @State private var confirmExtraction = false
    @FocusState private var focused: Bool

    private func updateSearch(_ query: String) {
        search = query
        filtered = choices.indices.filter { choices[$0].matches(query) }
        selected = filtered.first
    }

    private var selectedEntry: MenuEntry? {
        guard let selected, case .operation(let entry) = choices[selected] else { return nil }
        return entry
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !repeating {
                TextField("Find an operation", text: Binding(get: { search }, set: { updateSearch($0) }))
                    .disabled(pending != nil)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(submit)
                    .onKeyPress(.upArrow) { move(-1) }
                    .onKeyPress(.downArrow) { move(1) }
            }
            HStack {
                if targets.count == inputs.count {
                    Text("\(inputs.count) selected")
                } else {
                    Text("Applies to \(targets.count) of \(inputs.count) selected")
                }
                if let first = targets.first {
                    Text(verbatim: first.lastPathComponent).truncationMode(.middle).lineLimit(1)
                }
            }
            .foregroundStyle(.secondary)
            .onChange(of: selectedEntry?.kind, initial: true) {
                targets = selectedEntry?.matchingInputs(inputs) ?? inputs
            }
            if repeating, let action = choices.first {
                Text(verbatim: action.title).font(.headline)
            } else {
                ScrollViewReader { proxy in
                    List(filtered, id: \.self, selection: $selected) { index in
                        Text(verbatim: choices[index].title).tag(index)
                    }
                    .disabled(pending != nil)
                    .onChange(of: selected) { if let selected { proxy.scrollTo(selected) } }
                }
                .frame(height: 300)
            }
            if let failure { ProblemLabel(text: failure) }
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Continue", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(pending != nil || selected.map { !filtered.contains($0) } ?? true)
            }
        }
        .padding()
        .frame(width: 520)
        .onAppear {
            updateSearch(search)
            focused = !repeating
        }
        .onDisappear { pending?.cancel() }
        .confirmationDialog(
            "HatchZip may remove the original archive. This can’t be undone.", isPresented: $confirmExtraction,
            presenting: selected
        ) { index in
            Button("Extract with HatchZip", role: .destructive) { submit(confirmed: index) }
        }
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        let indices = filtered
        guard !indices.isEmpty else { return .ignored }
        let position = selected.flatMap { indices.firstIndex(of: $0) } ?? 0
        selected = indices[min(indices.count - 1, max(0, position + delta))]
        return .handled
    }

    private func submit() { submit(confirmed: nil) }

    private func submit(confirmed: Int?) {
        guard pending == nil, let selected, filtered.contains(selected) else { return }
        if let confirmed, confirmed != selected { return }
        let action = choices[selected]
        if case .operation(let entry) = action, entry.op == .archiveHatchExtract, confirmed == nil {
            confirmExtraction = true
            return
        }
        pending = Task {
            failure = await run(action)
            pending = nil
        }
    }
}
