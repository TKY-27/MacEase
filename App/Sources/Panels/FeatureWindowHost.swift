import AppKit
import Engine
import SwiftUI
import os

private final class FeatureWindow: NSWindow {
    /// Editors keep Escape for their tools.
    var closesOnEscape = true
    override func cancelOperation(_ sender: Any?) { if closesOnEscape { performClose(sender) } }
}

@MainActor
final class FeatureWindowHost: NSObject, NSWindowDelegate {
    /// What closing a window now would lose.
    enum Readiness: Equatable { case closable, pending, needsSaving, saving }

    /// A window whose edits closing could lose.
    struct EditingSession {
        /// Nil for a session of several files.
        let fileName: String?
        let readiness: @MainActor () -> Readiness
        /// `true` once everything was written.
        let save: @MainActor () async -> Bool
        /// Answers the editor's menu commands.
        let commands: NSResponder
    }

    /// Where a window's close request stands.
    enum CloseState: Equatable { case idle, asking, saving }

    /// Editors that keep Quit from going ahead.
    struct QuitReview: Equatable {
        let editors: Int
        let saving: Bool
    }

    enum QuitAnswer { case review, discard, cancel }

    /// Async edits get this long to land.
    static let settleLimit = Duration.seconds(2)

    private struct OwnedWindow {
        let window: NSWindow
        let session: EditingSession?
        let cleanup: @MainActor () async -> Void
        var closeState = CloseState.idle
    }

    private var windows: [ObjectIdentifier: OwnedWindow] = [:]
    private var closing: [UUID: Task<Void, Never>] = [:]
    /// Activation belongs to the entire application.
    private static var editorCount = 0
    private var quitAlertShown = false

    /// Agents lack a menu bar.
    static func activationPolicy(openEditors: Int) -> NSApplication.ActivationPolicy {
        openEditors > 0 ? .regular : .accessory
    }

    isolated deinit {
        let remaining = windows.values.count { $0.session != nil }
        guard remaining > 0 else { return }
        Self.editorCount -= remaining
        updateActivationPolicy()
    }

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
        }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        let available = screen?.visibleFrame.size ?? initialSize ?? minimumSize
        let requested = initialSize ?? minimumSize
        window.setContentSize(
            NSSize(width: min(requested.width, available.width), height: min(requested.height, available.height - 40)))
        windows[ObjectIdentifier(window)] = OwnedWindow(window: window, session: session, cleanup: onClose)
        if let session {
            Self.editorCount += 1
            updateActivationPolicy()
            trackEdits(window, session)
        }
        if let screen {
            let frame = screen.visibleFrame
            window.setFrameOrigin(
                NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        } else {
            window.center()
        }
        HostConfiguration.current.present(window)
        return window
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose(ObjectIdentifier(sender))
        return false
    }

    func windowWillClose(_ notification: Notification) {
        // Direct close skips windowShouldClose.
        guard let window = notification.object as? NSWindow else { return }
        beginClose(window, alreadyClosing: true)
    }

    func closeAll() async {
        for owned in Array(windows.values) { beginClose(owned.window) }
        for task in Array(closing.values) { await task.value }
    }

    private func requestClose(_ id: ObjectIdentifier) {
        guard let owned = windows[id] else { return }
        guard let session = owned.session else { return beginClose(owned.window) }
        guard owned.closeState == .idle else { return owned.window.makeKeyAndOrderFront(nil) }
        switch readiness(of: owned) {
        case .closable: beginClose(owned.window)
        case .saving: owned.window.makeKeyAndOrderFront(nil)
        case .pending, .needsSaving:
            windows[id]?.closeState = .asking
            Task { await ask(id, session) }
        }
    }

    private func readiness(of owned: OwnedWindow) -> Readiness {
        guard let session = owned.session else { return .closable }
        // Accepts an input method's composition first.
        (owned.window.firstResponder as? NSTextView)?.unmarkText()
        return session.readiness()
    }

    private func ask(_ id: ObjectIdentifier, _ session: EditingSession) async {
        let deadline = ContinuousClock.now + Self.settleLimit
        while session.readiness() == .pending, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
        }
        guard let owned = windows[id] else { return }
        switch session.readiness() {
        case .closable: return beginClose(owned.window)
        case .saving:
            windows[id]?.closeState = .idle
            return
        case .pending, .needsSaving: break
        }
        // Handled in endSheet's turn, leaving no gap.
        closeAlert(owned.window, session).beginSheetModal(for: owned.window) { [weak self] response in
            MainActor.assumeIsolated { self?.answered(id, session, response) }
        }
    }

    private func answered(_ id: ObjectIdentifier, _ session: EditingSession, _ response: NSApplication.ModalResponse) {
        guard let owned = windows[id] else { return }
        switch response {
        case .alertFirstButtonReturn:
            windows[id]?.closeState = .saving
            Task {
                let saved = await session.save()
                guard windows[id] != nil else { return }
                if saved, session.readiness() == .closable { return beginClose(owned.window) }
                windows[id]?.closeState = .idle
            }
        case .alertThirdButtonReturn: beginClose(owned.window)
        default: windows[id]?.closeState = .idle
        }
    }

    private func closeAlert(_ window: NSWindow, _ session: EditingSession) -> NSAlert {
        let alert = NSAlert()
        // AppKit's own document wording.
        let name = session.fileName ?? window.title
        alert.messageText = String(
            localized: "Do you want to save the changes made to the document “\(name)”?",
            comment: "Asks before closing an edited window")
        alert.informativeText = String(
            localized: "Your changes will be lost if you don’t save them.", comment: "Explains closing without saving")
        alert.addButton(withTitle: String(localized: "Save", comment: "Saves edits before closing"))
        let cancel = alert.addButton(withTitle: String(localized: "Cancel", comment: "Keeps the editor open"))
        cancel.keyEquivalent = "\u{1b}"
        let discard = alert.addButton(
            withTitle: String(localized: "Don’t Save", comment: "Closes the editor without saving"))
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        return alert
    }

    private var editorsBlockingQuit: [OwnedWindow] {
        windows.values.filter { $0.session != nil && ($0.closeState != .idle || readiness(of: $0) != .closable) }
    }

    /// Nil when quitting loses nothing.
    func quitReview() -> QuitReview? {
        let blocking = editorsBlockingQuit
        guard !blocking.isEmpty else { return nil }
        return QuitReview(
            editors: blocking.count,
            saving: blocking.contains { $0.closeState == .saving || readiness(of: $0) == .saving })
    }

    /// Answers Quit at once; asks afterwards.
    func allowsQuit() -> Bool {
        guard let review = quitReview() else { return true }
        guard !quitAlertShown else { return false }
        quitAlertShown = true
        let alert = Self.quitAlert(review)
        Task {
            let response = alert.runModal()
            quitAlertShown = false
            let answer: QuitAnswer =
                switch response {
                case .alertFirstButtonReturn: .review
                case .alertThirdButtonReturn: .discard
                default: .cancel
                }
            if resolveQuit(answer) { NSApp.terminate(nil) }
        }
        return false
    }

    /// `true` when the app may terminate now.
    func resolveQuit(_ answer: QuitAnswer) -> Bool {
        switch answer {
        case .cancel: return false
        case .review:
            for owned in editorsBlockingQuit { owned.window.makeKeyAndOrderFront(nil) }
            return false
        case .discard:
            guard quitReview()?.saving != true else { return false }
            for owned in Array(windows.values) { beginClose(owned.window) }
            return true
        }
    }

    /// NSDocumentController's quit alert wording.
    static func quitAlert(_ review: QuitReview) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = String(
            localized:
                "You have \(review.editors) MacEase documents with unsaved changes. Do you want to review these changes before quitting?",
            comment: "Asks before quitting with edited editors")
        alert.informativeText =
            review.saving
            ? String(
                localized: "A save is in progress. Quit again when it finishes.",
                comment: "Explains why changes can’t be discarded now")
            : String(
                localized: "If you don’t review your documents, all your changes will be lost.",
                comment: "Explains discarding on quit")
        alert.addButton(withTitle: String(localized: "Review Changes…", comment: "Shows each edited editor"))
        let cancel = alert.addButton(withTitle: String(localized: "Cancel", comment: "Keeps MacEase open"))
        cancel.keyEquivalent = "\u{1b}"
        if !review.saving {
            let discard = alert.addButton(
                withTitle: String(localized: "Discard Changes", comment: "Closes every editor and quits"))
            discard.hasDestructiveAction = true
        }
        return alert
    }

    /// Mirrors unsaved edits in the close button.
    private func trackEdits(_ window: NSWindow, _ session: EditingSession) {
        guard windows[ObjectIdentifier(window)] != nil else { return }
        window.isDocumentEdited = withObservationTracking {
            session.readiness() != .closable
        } onChange: { [weak self, weak window] in
            Task { @MainActor in
                guard let window else { return }
                self?.trackEdits(window, session)
            }
        }
    }

    private func beginClose(_ window: NSWindow, alreadyClosing: Bool = false) {
        guard let owned = windows.removeValue(forKey: ObjectIdentifier(window)) else { return }
        // Ends a sheet whose window Discard closed.
        if let sheet = window.attachedSheet { window.endSheet(sheet, returnCode: .cancel) }
        if !alreadyClosing { window.orderOut(nil) }
        window.contentViewController = nil
        let id = UUID()
        let task = Task {
            await owned.cleanup()
            owned.window.delegate = nil
            if !alreadyClosing { owned.window.close() }
            closing.removeValue(forKey: id)
            if owned.session != nil {
                Self.editorCount -= 1
                updateActivationPolicy()
            }
        }
        closing[id] = task
    }

    /// Counts editors still cleaning up.
    var wantedActivationPolicy: NSApplication.ActivationPolicy {
        Self.activationPolicy(openEditors: Self.editorCount)
    }

    /// Demotes after the last editor closes.
    private func updateActivationPolicy() {
        let wanted = wantedActivationPolicy
        guard HostConfiguration.current.interactive, NSApp.activationPolicy() != wanted else { return }
        guard NSApp.setActivationPolicy(wanted), NSApp.activationPolicy() == wanted else {
            Logger(category: "editor").error("Activation policy did not change to \(wanted.rawValue, privacy: .public)")
            return
        }
    }
}
