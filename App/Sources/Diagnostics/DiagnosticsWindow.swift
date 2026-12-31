import AppKit
import OSLog
import SwiftUI

@MainActor
final class DiagnosticsWindow {
    private let presenter: SingleWindowPresenter
    private let request: IssueRequest

    init(
        snapshot: @escaping @MainActor () async -> DiagnosticsSnapshot,
        opener: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        let request = IssueRequest()
        self.request = request
        presenter = SingleWindowPresenter {
            let window = NSWindow(
                contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false)
            let minimum = NSRect(x: 0, y: 0, width: 700, height: 480)
            let bounds = window.contentRect(forFrameRect: minimum)
            let view = DiagnosticsView(request: request, capture: snapshot, opener: opener)
                .frame(minWidth: bounds.width, minHeight: bounds.height)
            let controller = NSHostingController(rootView: view)
            controller.sizingOptions = [.minSize]
            window.contentViewController = controller
            window.title = String(localized: "Diagnostics & Logs")
            window.minSize = minimum.size
            window.setContentSize(NSSize(width: 820, height: 620))
            window.setFrameAutosaveName("Diagnostics")
            return window
        }
    }

    func show() { presenter.show(followsFinder: false) }
    func close() { presenter.close() }

    func reportIssue(_ context: IssueFailureContext? = nil) {
        show()
        request.context = context ?? IssueRequest.general
    }
}

@MainActor
@Observable
private final class IssueRequest {
    static let general = IssueFailureContext(area: .general, operation: nil, category: .none)
    var context: IssueFailureContext?
}

private struct DiagnosticsView: View {
    @Bindable var request: IssueRequest
    let capture: @MainActor () async -> DiagnosticsSnapshot
    let opener: @MainActor (URL) -> Bool

    @State private var snapshot: DiagnosticsSnapshot?
    @State private var showsLogs = false
    @State private var refresh = 0
    @State private var copied = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Diagnostics", selection: $showsLogs) {
                Text("Status").tag(false)
                Text("Local Logs").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 12)
            if showsLogs {
                DiagnosticsLogs(refresh: refresh)
            } else if let snapshot {
                DiagnosticsStatus(snapshot: snapshot)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Button("Refresh") { refresh += 1 }.keyboardShortcut("r")
                Button("Open Console") {
                    if !Diagnostics.openConsole() { failure = String(localized: "Console can’t be found.") }
                }
                Spacer()
                if copied { Text("Copied").foregroundStyle(.secondary) }
                Button("Copy Diagnostics") {
                    if let snapshot {
                        copied = snapshot.diagnostics.copy()
                        if !copied { failure = String(localized: "The clipboard could not be updated. Try again.") }
                    }
                }
                .disabled(snapshot == nil)
                .help("Copies versions and health indicators to this Mac only. Logs are excluded.")
                Button("Report Issue…") { request.context = IssueRequest.general }
            }
            .padding()
        }
        .task(id: refresh) {
            let updated = await capture()
            if !Task.isCancelled { snapshot = updated }
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
        .sheet(isPresented: isPresent($request.context)) {
            if let context = request.context, let snapshot {
                IssueReportView(
                    draft: IssueReportDraft(
                        area: context.area, operation: context.operation, category: context.category,
                        environment: snapshot.environment),
                    opener: opener
                )
                .id(context)
            } else {
                ProgressView().padding()
            }
        }
        .alert("The action couldn’t be completed.", isPresented: isPresent($failure), presenting: failure) { _ in
            Button("OK") {}
        } message: { text in
            Text(text)
        }
    }
}

private struct DiagnosticsStatus: View {
    let snapshot: DiagnosticsSnapshot

    var body: some View {
        Form {
            Section("App & Finder Extension") {
                let environment = snapshot.environment
                LabeledContent("MacEase", value: environment.appVersion)
                LabeledContent("macOS", value: "\(environment.macOSVersion) (\(environment.architecture))")
                LabeledContent("Finder extension") { indicator(environment.finderExtensionEnabled, optional: true) }
                LabeledContent("Installed in Applications") { indicator(environment.installedInApplications) }
                LabeledContent("App Translocation") {
                    indicator(environment.isTranslocated, expected: false)
                }
                LabeledContent("Finder Menu") {
                    switch snapshot.menu {
                    case .valid(let count):
                        Label {
                            Text("\(count) entries")
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    case .missing: problem("Missing")
                    case .unreadable: problem("Unreadable")
                    case .invalid: problem("Invalid format")
                    }
                }
            }
            Section("Permissions & Finder Windows") {
                LabeledContent("Accessibility") {
                    Button("Open Privacy Settings") { SystemSettingsPane.open(SystemSettingsPane.accessibility) }
                    indicator(snapshot.environment.accessibilityTrusted, optional: true)
                }
                if let finder = snapshot.finder {
                    LabeledContent("Right-click gestures") {
                        switch finder.gestureStatus(trusted: snapshot.environment.accessibilityTrusted) {
                        case .off: Text("Off")
                        case .monitoring: Text("Monitoring")
                        case .stopped: problem("Monitoring stopped")
                        case .missingPermission: problem("Check Accessibility and Automation")
                        }
                    }
                    LabeledContent("Finder Preview") {
                        if finder.previewEnabled {
                            Text(finder.previewDocked ? String(localized: "Docked") : String(localized: "Not Docked"))
                        }
                        Text(finder.previewEnabled ? String(localized: "On") : String(localized: "Off"))
                    }
                    LabeledContent("Storage Bar") {
                        if finder.storageBarEnabled {
                            Text(finder.storageBarVisible ? String(localized: "Visible") : String(localized: "Hidden"))
                        }
                        Text(finder.storageBarEnabled ? String(localized: "On") : String(localized: "Off"))
                    }
                }
                LabeledContent("Folder Access") {
                    let access = snapshot.folderAccess
                    Text(
                        "\(access.readable) readable, \(access.unavailable) unavailable, \(access.unchecked) not checked"
                    )
                }
            }
            Section("Bundled Tools") {
                ForEach(DiagnosticsSnapshot.Tool.allCases, id: \.self) { tool in
                    LabeledContent {
                        if snapshot.tools.contains(tool) {
                            Label {
                                Text("Ready")
                            } icon: {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            }
                        } else {
                            problem("Unavailable")
                        }
                    } label: {
                        if tool == .audio { Text("AI Audio") } else { Text(verbatim: tool.rawValue) }
                    }
                }
                if let category = snapshot.recentDownloadFailure {
                    LabeledContent("Last Download Failure") { Text(LocalizedStringKey(category.rawValue)) }
                }
            }
            Section("Organization & History") {
                LabeledContent("Active Watchers") { count(snapshot.organization?.watchers) }
                LabeledContent("Held Items") { count(snapshot.organization?.held) }
                LabeledContent("History Records") { count(snapshot.historyRecords) }
                LabeledContent("History Set Aside") {
                    indicator(snapshot.historySetAside, expected: false)
                }
                LabeledContent("Accepting Work") { indicator(snapshot.acceptingWork) }
                LabeledContent("History Healthy") { indicator(snapshot.environment.historyHealthy) }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func count(_ value: Int?) -> some View {
        if let value { Text(value, format: .number).monospacedDigit() } else { Text("Not checked") }
    }

    private func problem(_ title: LocalizedStringKey) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    private func indicator(_ value: Bool, expected: Bool = true, optional: Bool = false) -> some View {
        let healthy = value == expected
        let symbol = healthy ? "checkmark.circle.fill" : (optional ? "minus.circle.fill" : "xmark.circle.fill")
        return Label {
            Text(value ? String(localized: "Yes") : String(localized: "No"))
        } icon: {
            Image(systemName: symbol).foregroundStyle(healthy ? Color.green : (optional ? Color.orange : Color.red))
        }
    }
}

private struct DiagnosticsLogs: View {
    let refresh: Int
    @State private var entries: [DiagnosticsLogReader.Entry] = []
    @State private var category: String?
    @State private var level: OSLogEntryLog.Level?
    @State private var paused = false
    @State private var failed = false
    @State private var loaded = false

    private var filtered: [DiagnosticsLogReader.Entry] {
        entries.filter { (category == nil || $0.category == category) && (level == nil || $0.level == level) }
    }

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("Category", selection: $category) {
                    Text("All Categories").tag(String?.none)
                    ForEach(Set(entries.map(\.category)).sorted(), id: \.self) { name in
                        Text(verbatim: name).tag(name)
                    }
                }
                Picker("Level", selection: $level) {
                    Text("All Levels").tag(OSLogEntryLog.Level?.none)
                    ForEach([OSLogEntryLog.Level.debug, .info, .notice, .error, .fault, .undefined], id: \.self) {
                        severity in
                        Text(verbatim: levelName(severity)).tag(severity)
                    }
                }
                Button(paused ? String(localized: "Resume") : String(localized: "Pause")) { paused.toggle() }
            }
            Text("Paths and URLs are hidden locally. Logs are never sent or included in reports.")
                .foregroundStyle(.secondary)
            List(Array(filtered.enumerated()), id: \.offset) { _, entry in
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.date, style: .time)
                    Text(verbatim: "[\(entry.category)] \(levelName(entry.level))")
                        .foregroundStyle(.secondary)
                    Text(verbatim: entry.message)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(.callout, design: .monospaced))
                .accessibilityElement(children: .combine)
            }
            .overlay {
                if failed {
                    Text("Local logs couldn’t be read.")
                } else if !loaded {
                    ProgressView()
                } else if filtered.isEmpty {
                    Text("No matching logs in the last hour.")
                }
            }
        }
        .padding()
        .task(id: refresh) {
            repeat {
                do {
                    let latest = try await DiagnosticsLogReader.recent()
                    guard !Task.isCancelled else { return }
                    entries = latest
                    if let category, !latest.contains(where: { $0.category == category }) { self.category = nil }
                    failed = false
                } catch {
                    guard !Task.isCancelled else { return }
                    entries = []
                    failed = true
                }
                loaded = true
                repeat {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                } while paused
            } while !Task.isCancelled
        }
    }

    private func levelName(_ severity: OSLogEntryLog.Level) -> String {
        switch severity {
        case .debug: String(localized: "Debug")
        case .info: String(localized: "Info")
        case .notice: String(localized: "Notice")
        case .error: String(localized: "Error")
        case .fault: String(localized: "Fault")
        default: "—"
        }
    }
}
