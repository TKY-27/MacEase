import AppKit
import MenuCatalog
import SwiftUI
import os

extension FinderPreviewGeometry.Dock {
    func chevron(expanding: Bool) -> String {
        let pointsLeft = expanding ? resizesLeftEdge : !resizesLeftEdge
        return pointsLeft ? "chevron.left" : "chevron.right"
    }
}

/// Name, file actions and panel controls.
struct FinderPreviewHeader: View {
    let state: FinderPreviewState
    let close: () -> Void
    let select: (Int) -> Void
    let tuck: (Bool) -> Void
    @Environment(\.presentPanel) private var presentPanel
    @State private var actions: FileActions?
    private static let height: CGFloat = 36
    private static let minimumNameWidth: CGFloat = 60

    /// What the selected file offers.
    struct FileActions: Equatable {
        let url: URL
        let application: URL?
        let editor: OperationID?

        static func of(_ url: URL) throws -> FileActions {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            let isFolder = values.isDirectory == true && values.isPackage != true
            let editor = [OperationID.imageEdit, .videoEdit].first {
                MenuLayout.isApplicable(MenuEntry(op: $0, preset: nil, path: []), selection: [url])
            }
            return FileActions(
                url: url, application: isFolder ? nil : NSWorkspace.shared.urlForApplication(toOpen: url),
                editor: editor)
        }

        var applicationName: String? {
            application.map { FileManager.default.displayName(atPath: $0.path) }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if state.docked {
                iconButton(state.dock.chevron(expanding: false), title: Text("Collapse Preview")) { tuck(true) }
            }
            if let url = state.selectedURL, state.notice == nil {
                Text(url.lastPathComponent)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(
                        minWidth: Self.minimumNameWidth, maxWidth: .infinity,
                        alignment: .leading
                    )
                    .help(url.lastPathComponent)
                    .accessibilityAddTraits(.isHeader)
                if let actions, actions.url == url {
                    fileButtons(actions).disabled(state.actionURL != url)
                }
            } else {
                Spacer(minLength: 0)
            }
            if state.docked {
                if state.urls.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        stepper(count: Text("\(state.selectedIndex + 1) of \(state.urls.count)"))
                        stepper(count: Text(verbatim: "\(state.selectedIndex + 1)/\(state.urls.count)"))
                        stepper(count: nil)
                    }
                    .layoutPriority(1)
                }
                iconButton("xmark", title: Text("Close Preview"), resting: 0.06, action: close)
            }
        }
        .padding(.horizontal, PreviewLayout.margin - 6)
        .frame(height: Self.height)
        .task(id: state.selectedURL) {
            guard let url = state.selectedURL else { return }
            do {
                actions = try await offMain { try FileActions.of(url) }
            } catch is CancellationError {
                return
            } catch {
                // Name only; the file may have gone.
                Logger(category: "finder-preview").notice(
                    "File actions unavailable: \(error.localizedDescription, privacy: .private)")
                actions = FileActions(url: url, application: nil, editor: nil)
            }
        }
    }

    @ViewBuilder private func fileButtons(_ actions: FileActions) -> some View {
        if let editor = actions.editor, let presentPanel {
            iconButton("slider.horizontal.3", title: Text("Edit in MacEase")) {
                presentPanel(MenuEntry(op: editor, preset: nil, path: []), [actions.url])
            }
        }
        if let application = actions.application {
            let title = Text("Open with \(actions.applicationName ?? application.lastPathComponent)")
            Button {
                open(actions.url)
            } label: {
                Image(nsImage: NSWorkspace.shared.icon(forFile: application.path))
                    .resizable()
                    .frame(width: 18, height: 18)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(PreviewButtonStyle(cornerRadius: 6, restingOpacity: 0))
            .help(title)
            .accessibilityLabel(title)
        }
    }

    private func open(_ url: URL) {
        Task {
            do {
                try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                Logger(category: "finder-preview").error(
                    "Open failed: \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    /// Only Close keeps its resting fill.
    private func iconButton(
        _ symbol: String, title: Text, resting: Double = 0, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: 24, height: 24)
        }
        .buttonStyle(PreviewButtonStyle(cornerRadius: resting > 0 ? 12 : 6, restingOpacity: resting))
        .help(title)
        .accessibilityLabel(title)
    }

    // VoiceOver still reads the hidden count.
    private func stepper(count: Text?) -> some View {
        let position = Text("\(state.selectedIndex + 1) of \(state.urls.count)")
        return HStack(spacing: 2) {
            Button {
                select(state.selectedIndex - 1)
            } label: {
                Image(systemName: "chevron.left").frame(width: 20, height: 22)
            }
            .disabled(state.selectedIndex == 0)
            .help(Text("Previous File (⌥⌘←)"))
            .accessibilityLabel(Text("Previous File"))
            if let count {
                count.font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).fixedSize()
                    .accessibilityLabel(position)
            }
            Button {
                select(state.selectedIndex + 1)
            } label: {
                Image(systemName: "chevron.right").frame(width: 20, height: 22)
            }
            .disabled(state.selectedIndex == state.urls.count - 1)
            .help(Text("Next File (⌥⌘→)"))
            .accessibilityLabel(Text("Next File"))
        }
        .buttonStyle(PreviewButtonStyle(cornerRadius: 6, restingOpacity: 0))
        .accessibilityElement(children: .contain)
        .accessibilityValue(position)
    }
}
