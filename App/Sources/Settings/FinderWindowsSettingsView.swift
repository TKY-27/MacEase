import AppKit
import ApplicationServices
import SwiftUI

struct FinderWindowsSettingsView: View {
    @Bindable var store: SettingsStore
    @State private var accessibilityAllowed = AXIsProcessTrusted()
    @State private var automation: FinderPermissionStatus?
    @State private var finderShowsStatusBar = FinderStorageBarGeometry.finderShowsStatusBar()

    private static let sampleLines = 1...5

    var body: some View {
        Form {
            Section {
                Toggle("Show Finder Preview", isOn: $store.finderPreviewEnabled)
            } header: {
                Text("Finder Preview")
            } footer: {
                Text(
                    "The preview attaches to the right of the Finder window, or to the left when space is limited. Drag the outer edge to resize it."
                )
            }
            Section {
                Toggle("Show storage bar in Finder windows", isOn: $store.finderStorageBarEnabled)
            } header: {
                Text("Storage Bar")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        "Shows available space, the selection count and the combined size of selected files when available."
                    )
                    if store.finderStorageBarEnabled && !finderShowsStatusBar {
                        Text("To see it, choose View > Show Status Bar in Finder.")
                    }
                }
            }
            Section {
                gesturePicker("Double-click for MacEase Menu", selection: $store.doubleRightClick)
                if store.doubleRightClick != .off {
                    speedPicker("Double-click speed", selection: $store.finderGestures.doubleSpeed)
                }
                gesturePicker("Hold for Radial Menu", selection: $store.holdRightClick)
                if store.holdRightClick != .off {
                    speedPicker("Hold speed", selection: $store.finderGestures.holdSpeed)
                }
            } header: {
                Text("Finder Right-Click Gestures")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Choose Option if another app uses the same gesture. Requires Accessibility and Automation.")
                    if store.doubleRightClick != .off {
                        let delay = Int(store.finderGestures.doubleSpeed.doubleInterval * 1000)
                        Text("A single right-click waits up to \(delay) ms for a second click.")
                    }
                    if store.holdRightClick != .off {
                        let delay = Int(store.finderGestures.holdSpeed.holdInterval * 1000)
                        Text("Hold for \(delay) ms, then slide to an action. Release in the center to cancel.")
                    }
                }
            }
            if let file = store.currentMenuFile {
                Section("Radial Menu") {
                    Picker("Menu size", selection: $store.finderGestures.size) {
                        Text("Small").tag(FinderGestureSettings.Size.small)
                        Text("Standard").tag(FinderGestureSettings.Size.standard)
                        Text("Large").tag(FinderGestureSettings.Size.large)
                    }
                    DisclosureGroup("Customize and Try…") {
                        FinderGestureEditor(file: file, settings: $store.finderGestures)
                    }
                }
            }
            Section("Permissions") {
                permissionRow(
                    title: Text("Accessibility"),
                    detail: Text("Positions Finder panels and identifies the file you right-click."),
                    status: accessibilityAllowed ? .allowed : .denied,
                    open: SystemSettingsPane.accessibility, openLabel: Text("Open Accessibility Settings"))
                permissionRow(
                    title: Text("Automation"),
                    detail: Text(
                        "Reads your Finder selection for previews, the storage bar and gestures, and sets folder backgrounds."
                    ),
                    status: automation,
                    open: SystemSettingsPane.automation, openLabel: Text("Open Automation Settings"))
            }
            FinderBackgroundSettingsSection()
            Section {
                ForEach(FinderPreviewFileType.allCases) { type in
                    Toggle(type.title, isOn: enabled(type))
                }
            } header: {
                Text("File Types")
            } footer: {
                Text("Types that are off use the macOS preview.")
            }
            Section("Text") {
                Picker("Code font", selection: $store.finderPreview.codeFontFamily) {
                    Text("System Monospaced").tag("")
                    if !PreviewCodeFont.families.contains(store.finderPreview.codeFontFamily),
                        !store.finderPreview.codeFontFamily.isEmpty
                    {
                        Text(verbatim: store.finderPreview.codeFontFamily).tag(store.finderPreview.codeFontFamily)
                    }
                    ForEach(PreviewCodeFont.families, id: \.self) { family in
                        Text(verbatim: family).tag(family)
                    }
                }
                NumberField(
                    title: Text("Code font size"), value: $store.finderPreview.codeFontSize,
                    range: FinderPreviewSettings.codeFontSizeRange)
                Toggle("Wrap long lines to the panel width", isOn: $store.finderPreview.wrapLines)
            }
            Section("Fonts") {
                TextField(
                    "Font sample text", text: $store.finderPreview.fontSampleText,
                    prompt: Text("Built-in sample"), axis: .vertical
                )
                .lineLimit(Self.sampleLines)
            }
            Section {
                if store.finderPreview.trustedFolders.isEmpty {
                    Text("No trusted folders").foregroundStyle(.secondary)
                }
                ForEach(store.finderPreview.trustedFolders, id: \.self) { path in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Label(URL(fileURLWithPath: path).lastPathComponent, systemImage: "folder")
                            Text(verbatim: path).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        }
                        Spacer()
                        Button("Remove") { store.finderPreview.removeTrustedFolder(path) }
                    }
                }
                Button("Add Folder…", action: addTrustedFolders)
            } header: {
                Text("Trusted Folders")
            } footer: {
                Text(
                    "HTML files in these folders open in Preview with scripts and network access enabled. Files from the internet stay restricted."
                )
            }
        }
        .task { await refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshPermissions() }
        }
    }

    private func speedPicker(_ title: LocalizedStringKey, selection: Binding<FinderGestureSettings.Speed>) -> some View
    {
        Picker(title, selection: selection) {
            Text("Fast").tag(FinderGestureSettings.Speed.fast)
            Text("Standard").tag(FinderGestureSettings.Speed.standard)
            Text("Slow").tag(FinderGestureSettings.Speed.slow)
        }
    }

    private func gesturePicker(_ title: LocalizedStringKey, selection: Binding<FinderMenuTrigger>) -> some View {
        Picker(title, selection: selection) {
            Text("Off").tag(FinderMenuTrigger.off)
            Text("Right-Click").tag(FinderMenuTrigger.plain)
            Text("⌥ Option + Right-Click").tag(FinderMenuTrigger.option)
        }
        .onChange(of: selection.wrappedValue) { _, trigger in
            guard trigger != .off else { return }
            accessibilityAllowed = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            Task { await refreshPermissions(asking: true) }
        }
    }

    private func permissionRow(
        title: Text, detail: Text, status: FinderPermissionStatus?, open: URL?, openLabel: Text
    ) -> some View {
        LabeledContent {
            HStack(spacing: 8) {
                if let status {
                    Text(status.title).foregroundStyle(.secondary)
                }
                if status != .allowed {
                    Button("Open Settings…") { SystemSettingsPane.open(open) }
                        .accessibilityLabel(openLabel)
                }
            }
        } label: {
            title
            detail
        }
    }

    private func enabled(_ type: FinderPreviewFileType) -> Binding<Bool> {
        Binding {
            !store.finderPreview.disabledKinds.contains(type)
        } set: { on in
            if on {
                store.finderPreview.disabledKinds.remove(type)
            } else {
                store.finderPreview.disabledKinds.insert(type)
            }
        }
    }

    private func addTrustedFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Trust")
        panel.message = String(
            localized: "HTML in the chosen folders opens with scripts and network access enabled.")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls { store.finderPreview.addTrustedFolder(url) }
    }

    private func refreshPermissions(asking: Bool = false) async {
        accessibilityAllowed = AXIsProcessTrusted()
        finderShowsStatusBar = FinderStorageBarGeometry.finderShowsStatusBar()
        let status = await Task.detached(priority: .utility) {
            FinderSelectionReader.automationPermission(asking: asking)
        }.value
        automation = FinderPermissionStatus(automation: status)
    }
}

enum FinderPermissionStatus: Equatable {
    case allowed, notAsked, denied, unknown

    init(automation status: OSStatus) {
        switch Int(status) {
        case Int(noErr): self = .allowed
        case Int(errAEEventWouldRequireUserConsent): self = .notAsked
        case Int(errAEEventNotPermitted): self = .denied
        default: self = .unknown
        }
    }

    var title: String {
        switch self {
        case .allowed: String(localized: "Allowed")
        case .notAsked: String(localized: "Not Set Up", comment: "Permission status")
        case .denied: String(localized: "Not Allowed", comment: "Permission status")
        case .unknown: String(localized: "Unknown", comment: "Permission status")
        }
    }
}

extension FinderPreviewFileType {
    var title: String {
        switch self {
        case .text: String(localized: "Source code and text")
        case .html: "HTML"
        case .markdown: "Markdown"
        case .svg: "SVG"
        case .pdf: "PDF"
        case .font: String(localized: "Fonts")
        case .image: String(localized: "Images")
        case .video: String(localized: "Video")
        case .audio: String(localized: "Audio")
        case .archive: String(localized: "Archives")
        }
    }
}
