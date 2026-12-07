import AppKit
import SwiftUI

private final class FeatureWindow: NSWindow {
    /// Editors keep Escape for their tools.
    var closesOnEscape = true
    override func cancelOperation(_ sender: Any?) { if closesOnEscape { performClose(sender) } }
}

@MainActor
final class FeatureWindowHost: NSObject, NSWindowDelegate {
    /// A window whose edits closing could lose.
    struct EditingSession {
        /// Nil for a session of several files.
        let fileName: String?
        let hasUnsavedEdits: @MainActor () -> Bool
        let isSaving: @MainActor () -> Bool
        /// `true` once everything was saved.
        let save: @MainActor () async -> Bool
        /// Answers the editor's menu commands.
        let commands: NSResponder
    }

    enum CloseDecision: Equatable { case close, confirm }

    /// A running save already keeps the edits.
    static func closeDecision(hasUnsavedEdits: Bool, isSaving: Bool) -> CloseDecision {
        hasUnsavedEdits && !isSaving ? .confirm : .close
    }

    private struct OwnedWindow {
        let window: NSWindow
        let session: EditingSession?
        let cleanup: @MainActor () async -> Void
    }

    private var windows: [ObjectIdentifier: OwnedWindow] = [:]
    private var closing: [UUID: Task<Void, Never>] = [:]

    @discardableResult
    func show<Content: View>(
        title: String, minimumSize: NSSize = NSSize(width: 850, height: 560),
        initialSize: NSSize? = nil, session: EditingSession? = nil,
        onClose: @escaping @MainActor () async -> Void,
        content: (_ close: @escaping () -> Void) -> Content
    ) -> NSWindow {
        let window = FeatureWindow(
            contentRect: NSRect(origin: .zero, size: minimumSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = title
        window.closesOnEscape = session == nil
        window.toolbarStyle = .unified
        window.contentMinSize = minimumSize
        window.isReleasedWhenClosed = false
        window.delegate = self
        let hosting = NSHostingController(
            rootView: content { [weak window] in
                window?.performClose(nil)
            })
        hosting.sceneBridgingOptions = [.toolbars]
        window.contentViewController = hosting
        if let commands = session?.commands {
            commands.nextResponder = hosting.nextResponder
            hosting.nextResponder = commands
            // Agents lack a menu bar.
            NSApp.setActivationPolicy(.regular)
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let available = screen?.visibleFrame.size ?? initialSize ?? minimumSize
        let requested = initialSize ?? minimumSize
        window.setContentSize(
            NSSize(width: min(requested.width, available.width), height: min(requested.height, available.height - 40)))
        windows[ObjectIdentifier(window)] = OwnedWindow(window: window, session: session, cleanup: onClose)
        if let session { trackEdits(window, session) }
        if let screen {
            let frame = screen.visibleFrame
            window.setFrameOrigin(
                NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        } else {
            window.center()
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let session = windows[ObjectIdentifier(sender)]?.session,
            Self.closeDecision(hasUnsavedEdits: session.hasUnsavedEdits(), isSaving: session.isSaving()) == .confirm
        else {
            beginClose(sender)
            return false
        }
        guard sender.attachedSheet == nil else { return false }
        Task { if await confirmClose(sender, session) { beginClose(sender) } }
        return false
    }

    /// Asks about each edited window; `false` cancels.
    func confirmClosingEditedWindows() async -> Bool {
        for owned in Array(windows.values) {
            guard let session = owned.session,
                Self.closeDecision(hasUnsavedEdits: session.hasUnsavedEdits(), isSaving: session.isSaving())
                    == .confirm
            else { continue }
            guard owned.window.attachedSheet == nil else {
                owned.window.makeKeyAndOrderFront(nil)
                return false
            }
            owned.window.makeKeyAndOrderFront(nil)
            guard await confirmClose(owned.window, session) else { return false }
            beginClose(owned.window)
        }
        return true
    }

    func closeAll() async {
        for owned in Array(windows.values) { beginClose(owned.window) }
        for task in Array(closing.values) { await task.value }
    }

    /// `true` when the window may close.
    private func confirmClose(_ window: NSWindow, _ session: EditingSession) async -> Bool {
        let alert = NSAlert()
        alert.messageText =
            if let name = session.fileName {
                String(
                    localized: "Do you want to save your edits to “\(name)”?",
                    comment: "Asks before closing an edited file")
            } else {
                String(localized: "Do you want to save your edits?", comment: "Asks before closing edited files")
            }
        alert.informativeText = String(
            localized: "Your edits will be lost if you don’t save them.", comment: "Explains closing without saving")
        alert.addButton(withTitle: String(localized: "Save", comment: "Saves edits before closing"))
        let cancel = alert.addButton(withTitle: String(localized: "Cancel", comment: "Keeps the editor open"))
        cancel.keyEquivalent = "\u{1b}"
        let discard = alert.addButton(
            withTitle: String(localized: "Don’t Save", comment: "Closes the editor without saving"))
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn: return await session.save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    /// Mirrors unsaved edits in the close button.
    private func trackEdits(_ window: NSWindow, _ session: EditingSession) {
        guard windows[ObjectIdentifier(window)] != nil else { return }
        window.isDocumentEdited = withObservationTracking {
            session.hasUnsavedEdits()
        } onChange: { [weak self, weak window] in
            Task { @MainActor in
                guard let window else { return }
                self?.trackEdits(window, session)
            }
        }
    }

    private func beginClose(_ window: NSWindow) {
        guard let owned = windows.removeValue(forKey: ObjectIdentifier(window)) else { return }
        if owned.session != nil, !windows.values.contains(where: { $0.session != nil }) {
            NSApp.setActivationPolicy(.accessory)
        }
        window.orderOut(nil)
        window.contentViewController = nil
        let id = UUID()
        let task = Task { [weak self] in
            await owned.cleanup()
            owned.window.delegate = nil
            owned.window.close()
            self?.closing.removeValue(forKey: id)
        }
        closing[id] = task
    }
}
