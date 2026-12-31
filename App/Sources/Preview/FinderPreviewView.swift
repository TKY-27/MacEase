import AppKit
import Engine
import Observation
import Quartz
import SwiftUI
import os

@MainActor
@Observable
final class FinderPreviewState {
    enum Mode {
        case automatic, collapsed, expanded
    }

    enum Notice {
        case accessibility, automation, unavailable, timedOut
    }

    struct Shown: Equatable {
        let url: URL
        let kind: PreviewKind
        let trust: PreviewTrust
        let detected: DetectedContent?
        let generation: UInt64
    }

    var generation: UInt64 = 0
    var urls: [URL] = [] {
        didSet { if urls.isEmpty { shown = nil } }
    }
    var selectedIndex = 0
    var notice: Notice?
    var kind: PreviewKind? {
        didSet { showIfReady() }
    }
    var trust: PreviewTrust? {
        didSet { showIfReady() }
    }
    var detected: DetectedContent? {
        didSet { showIfReady() }
    }
    // Script consent for this session.
    var scriptConsent: Set<PreviewScriptConsentKey> = []
    var fileFailure: String? {
        didSet { if fileFailure != nil { shown = nil } }
    }
    var dock: FinderPreviewGeometry.Dock = .right
    var docked = true
    var mode = Mode.automatic
    var showsTab = false
    // Kept until the next file is ready.
    private(set) var shown: Shown?

    var selectedURL: URL? { urls.indices.contains(selectedIndex) ? urls[selectedIndex] : nil }

    var isLoading: Bool { selectedURL != nil && (kind == nil || trust == nil) && fileFailure == nil }

    /// Nil while the previous file still shows.
    var actionURL: URL? { isLoading ? nil : selectedURL }

    var showsLoadingIndicator: Bool { isLoading && loadingIndicatorGeneration == generation }

    // Per generation, so late delays can't flash.
    private var loadingIndicatorGeneration: UInt64?

    func revealLoadingIndicator(for generation: UInt64) {
        loadingIndicatorGeneration = generation
    }

    private func showIfReady() {
        guard let url = selectedURL, let kind, let trust else { return }
        shown = Shown(url: url, kind: kind, trust: trust, detected: detected, generation: generation)
    }
}

extension EnvironmentValues {
    // Content still shows the previous selection.
    @Entry var previewSelectionPending = false
}

struct FinderPreviewView: View {
    let state: FinderPreviewState
    let settings: SettingsStore
    let staging: StagingArea
    let close: () -> Void
    let retry: () -> Void
    let select: (Int) -> Void
    let resize: (CGFloat) -> Void
    let tuck: (Bool) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var layoutDirection
    private static let resizeEdgeWidth: CGFloat = 5
    private static let keyboardResizeStep: CGFloat = 20
    // Fast inspections never show a spinner.
    private static let progressDelay = Duration.milliseconds(200)
    private static let pendingOpacity = 0.4

    var body: some View {
        if state.docked {
            dockedContent
                .modifier(
                    FinderPreviewSurface(
                        dock: state.dock == .inset && !state.showsTab ? .right : state.dock,
                        glass: state.showsTab && !reduceTransparency, contrast: contrast))
        } else {
            panel.background(Color(nsColor: .windowBackgroundColor))
        }
    }

    @ViewBuilder private var dockedContent: some View {
        if state.showsTab {
            Button {
                tuck(false)
            } label: {
                Image(systemName: state.dock.chevron(expanding: true)).font(.system(size: 13, weight: .semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .buttonStyle(PreviewButtonStyle(cornerRadius: 0, restingOpacity: 0))
            .help(Text("Expand Preview"))
            .accessibilityLabel(Text("Expand Preview"))
        } else {
            panel
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            if state.docked || state.selectedURL != nil {
                FinderPreviewHeader(state: state, close: close, select: select, tuck: tuck)
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if state.docked { readingSurface.allowsHitTesting(false) }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: state.generation) {
            let generation = state.generation
            guard state.isLoading else { return }
            do {
                try await Task.sleep(for: Self.progressDelay)
            } catch {
                return
            }
            state.revealLoadingIndicator(for: generation)
        }
        .task(id: state.shown?.url) {
            if voiceOverEnabled, let url = state.shown?.url { await announce(url) }
        }
        .previewShortcut(.previousFile) { step(by: -1) }
        .previewShortcut(.nextFile) { step(by: 1) }
        .overlay(alignment: layoutDirection.physicalEdge(left: state.dock.resizesLeftEdge)) {
            if state.docked { resizeEdge }
        }
    }

    private var readingSurface: some View {
        Color(nsColor: .textBackgroundColor)
            .opacity(reduceTransparency || contrast == .increased ? 1 : 0.86)
            .padding(.top, state.shown != nil && state.notice == nil ? PreviewLayout.barHeight : 0)
    }

    private func step(by offset: Int) -> Bool {
        let index = state.selectedIndex + offset
        guard state.docked, state.urls.indices.contains(index) else { return false }
        select(index)
        return true
    }

    // Once per file, queued after Finder.
    private func announce(_ url: URL) async {
        let message: String
        do {
            message = try await offMain { try Self.spokenDescription(of: url) }
        } catch is CancellationError {
            return
        } catch {
            Logger(category: "finder-preview").notice(
                "Preview kind unavailable: \(error.localizedDescription, privacy: .private)")
            message = url.lastPathComponent
        }
        guard !Task.isCancelled else { return }
        var announcement = AttributedString(message)
        announcement.accessibilitySpeechAnnouncementPriority = .default
        AccessibilityNotification.Announcement(announcement).post()
    }

    // Folders may carry document extensions.
    nonisolated static func spokenDescription(of url: URL) throws -> String {
        let name = url.lastPathComponent
        guard let kind = try url.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription
        else { return name }
        return String(localized: "\(name), \(kind)")
    }

    private var resizeEdge: some View {
        PreviewResizeEdge(left: state.dock.resizesLeftEdge, resize: resize)
            .frame(width: Self.resizeEdgeWidth)
            .accessibilityLabel(Text("Preview Width"))
            .accessibilityAdjustableAction { direction in
                let growth = direction == .increment ? Self.keyboardResizeStep : -Self.keyboardResizeStep
                resize(state.dock.resizesLeftEdge ? -growth : growth)
            }
    }

    @ViewBuilder private var content: some View {
        if let notice = state.notice {
            barred {
                switch notice {
                case .accessibility: PreviewPermissions(accessibilityAllowed: false, retry: retry)
                case .automation: PreviewPermissions(accessibilityAllowed: true, retry: retry)
                case .unavailable: failureMessage(Text("Finder Preview is unavailable. Try again."))
                case .timedOut: failureMessage(Text("Finder did not respond in time. Try again."))
                }
            }
        } else if let failure = state.fileFailure {
            barred { PreviewMessage(symbol: "exclamationmark.triangle", message: Text(failure)) { EmptyView() } }
        } else if state.selectedURL != nil {
            if let shown = state.shown {
                @Bindable var state = state
                let pending = state.showsLoadingIndicator
                PreviewContent(
                    url: shown.url, kind: shown.kind, trust: shown.trust, detected: shown.detected,
                    settings: settings.finderPreview, staging: staging, scriptConsent: $state.scriptConsent
                )
                .id(shown.generation)
                .environment(\.previewSelectionPending, state.isLoading)
                // The outgoing file takes no more actions.
                .disabled(state.isLoading)
                .allowsHitTesting(!state.isLoading)
                .opacity(pending ? Self.pendingOpacity : 1)
                .overlay {
                    if pending { loadingIndicator }
                }
            } else {
                barred {
                    if state.showsLoadingIndicator { loadingIndicator }
                }
            }
        } else {
            barred {
                PreviewMessage(
                    symbol: "doc.viewfinder", title: Text("No Selection"),
                    message: Text("Select a file in Finder to preview it.")
                ) { EmptyView() }
            }
        }
    }

    private var loadingIndicator: some View {
        ProgressView().controlSize(.small).accessibilityLabel(Text("Loading"))
    }

    private func failureMessage(_ message: Text) -> some View {
        PreviewMessage(symbol: "exclamationmark.triangle", message: message) {
            Button("Try Again", action: retry)
        }
    }

    private func barred(@ViewBuilder _ body: () -> some View) -> some View {
        body().frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension LayoutDirection {
    // Finder's side does not mirror.
    func physicalEdge(left: Bool) -> Alignment {
        left == (self == .leftToRight) ? .leading : .trailing
    }
}

struct FinderPreviewSurface: ViewModifier {
    let dock: FinderPreviewGeometry.Dock
    let glass: Bool
    let contrast: ColorSchemeContrast
    @Environment(\.layoutDirection) private var direction
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let outer = direction.physicalEdge(left: dock.resizesLeftEdge)
        let radius = FinderPreviewPanel.finderCornerRadius
        let leading = outer == .leading ? radius : 0
        let trailing = outer == .trailing ? radius : 0
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: leading, bottomLeadingRadius: leading,
            bottomTrailingRadius: trailing, topTrailingRadius: trailing, style: .continuous)
        let pixel = 1 / displayScale
        content
            .background {
                if glass {
                    Color.clear.glassEffect(.regular, in: shape).allowsHitTesting(false)
                } else {
                    shape.fill(Color(nsColor: .windowBackgroundColor)).allowsHitTesting(false)
                }
            }
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary.opacity(0.32), lineWidth: pixel).allowsHitTesting(false)
                }
            }
            .overlay(alignment: direction.physicalEdge(left: !dock.resizesLeftEdge)) {
                Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: pixel)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

// Steps follow the order macOS asks.
private struct PreviewPermissions: View {
    let accessibilityAllowed: Bool
    let retry: () -> Void
    private static let maximumWidth: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: PreviewLayout.margin) {
            Text("Finder Preview needs permission").font(.headline).accessibilityAddTraits(.isHeader)
            step(
                1, title: Text("Accessibility"), detail: Text("Places the preview beside Finder windows."),
                allowed: accessibilityAllowed
            ) {
                Button("Open Accessibility Settings") { SystemSettingsPane.open(SystemSettingsPane.accessibility) }
                    .buttonStyle(.borderedProminent)
            }
            step(
                2, title: Text("Automation"), detail: Text("Lets the preview follow the selection in Finder."),
                allowed: false
            ) {
                if accessibilityAllowed {
                    Button("Open Automation Settings") { SystemSettingsPane.open(SystemSettingsPane.automation) }
                        .buttonStyle(.borderedProminent)
                    Button("Try Again", action: retry)
                } else {
                    Text("MacEase asks for this next.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: Self.maximumWidth, alignment: .leading)
        .padding(PreviewLayout.margin * 2)
    }

    private func step(
        _ number: Int, title: Text, detail: Text, allowed: Bool, @ViewBuilder actions: () -> some View
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: allowed ? "checkmark.circle.fill" : "\(number).circle")
                .font(.title3).foregroundStyle(allowed ? Color.green : Color.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                title.font(.body.weight(.semibold))
                detail.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if allowed {
                    Text("Allowed").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 8) { actions() }.padding(.top, 4)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private struct PreviewMessage<Actions: View>: View {
    let symbol: String
    var title: Text?
    let message: Text
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28)).foregroundStyle(.tertiary).accessibilityHidden(true)
                .padding(.bottom, 4)
            if let title { title.font(.headline) }
            message.font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            VStack(spacing: 8) { actions }.padding(.top, 8)
        }
        .padding(PreviewLayout.margin * 2)
    }
}

struct PreviewButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    let restingOpacity: Double

    func makeBody(configuration: Configuration) -> some View {
        HoverLabel(configuration: configuration, cornerRadius: cornerRadius, restingOpacity: restingOpacity)
    }

    private struct HoverLabel: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let restingOpacity: Double
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast
        private static let contrastStrokeOpacity = 0.5
        private static let contrastFillScale = 2.0

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            configuration.label
                .foregroundStyle(contrast == .increased ? .primary : .secondary)
                .background(Color.primary.opacity(fill), in: shape)
                .overlay {
                    if contrast == .increased && restingOpacity > 0 {
                        shape.strokeBorder(Color.primary.opacity(Self.contrastStrokeOpacity), lineWidth: 1)
                    }
                }
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
        }

        private var fill: Double {
            let scale = contrast == .increased ? Self.contrastFillScale : 1
            guard isEnabled else { return restingOpacity * scale }
            if configuration.isPressed { return 0.14 * scale }
            return (hovering ? 0.08 : restingOpacity) * scale
        }
    }
}

struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            Logger(category: "finder-preview").error("Quick Look preview view could not be created")
            return NSTextField(labelWithString: String(localized: "This preview could not be displayed."))
        }
        view.autostarts = false
        view.shouldCloseWithWindow = false
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let preview = nsView as? QLPreviewView else { return }
        if preview.previewItem?.previewItemURL != url { preview.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        guard let preview = nsView as? QLPreviewView else { return }
        preview.previewItem = nil
        preview.close()
    }
}
