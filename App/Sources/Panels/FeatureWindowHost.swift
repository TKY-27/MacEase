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
    /// A window whose edits closing could lose.
    struct EditingSession {
        /// Nil for a session of several files.
        let fileName: String?
        let hasUnsavedEdits: @MainActor () -> Bool
        let isSaving: @MainActor () -> Bool
        /// Returns once a running save has settled.
        let finishSaving: @MainActor () async -> Void
        let save: @MainActor () async -> Void
        /// Answers the editor's menu commands.
        let commands: NSResponder
    }

    enum CloseDecision: Equatable { case close, confirm, waitForSave }

    /// Closing never interrupts a save.
    static func closeDecision(hasUnsavedEdits: Bool, isSaving: Bool) -> CloseDecision {
        if isSaving { return .waitForSave }
        return hasUnsavedEdits ? .confirm : .close
    }

    /// Where a window's close request stands.
    enum CloseState: Equatable { case idle, asking, saving, closing }

    private struct OwnedWindow {
        let window: NSWindow
        let session: EditingSession?
        let cleanup: @MainActor () async -> Void
        var closeState = CloseState.idle
        /// `true` once the window closed.
        var closeRequest: Task<Bool, Never>?
    }

    private var windows: [ObjectIdentifier: OwnedWindow] = [:]
    private var closing: [UUID: Task<Void, Never>] = [:]
    /// Closed editors whose cleanup is still running.
    private var closingEditors = 0

    /// Agents lack a menu bar.
    static func activationPolicy(openEditors: Int) -> NSApplication.ActivationPolicy {
        openEditors > 0 ? .regular : .accessory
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
        updateActivationPolicy()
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
        requestClose(ObjectIdentifier(sender))
        return false
    }

    /// False cancels quitting.
    func requestQuit() async -> Bool {
        // Re-checked each round for later edits.
        while let id = windows.first(where: { Self.needsAnswer($0.value) })?.key {
            windows[id]?.window.makeKeyAndOrderFront(nil)
            guard await requestClose(id).value else { return false }
        }
        for owned in Array(windows.values) { beginClose(owned.window) }
        return true
    }

    private static func needsAnswer(_ owned: OwnedWindow) -> Bool {
        guard let session = owned.session else { return false }
        return owned.closeState != .idle
            || closeDecision(hasUnsavedEdits: session.hasUnsavedEdits(), isSaving: session.isSaving()) != .close
    }

    func closeAll() async {
        for owned in Array(windows.values) { beginClose(owned.window) }
        for task in Array(closing.values) { await task.value }
    }

    /// Joins a running request for the window.
    @discardableResult
    private func requestClose(_ id: ObjectIdentifier) -> Task<Bool, Never> {
        if let running = windows[id]?.closeRequest {
            // An answered sheet resumes later.
            guard windows[id]?.closeState == .asking, windows[id]?.window.attachedSheet == nil else { return running }
            return Task { await running.value ? true : await requestClose(id).value }
        }
        guard windows[id] != nil else { return Task { true } }
        let request = Task { await runClose(id) }
        windows[id]?.closeRequest = request
        return request
    }

    private func runClose(_ id: ObjectIdentifier) async -> Bool {
        defer {
            windows[id]?.closeRequest = nil
            windows[id]?.closeState = .idle
        }
        guard let owned = windows[id] else { return true }
        guard let session = owned.session else {
            finishClose(id)
            return true
        }
        switch Self.closeDecision(hasUnsavedEdits: session.hasUnsavedEdits(), isSaving: session.isSaving()) {
        case .close: break
        case .waitForSave:
            windows[id]?.closeState = .saving
            await session.finishSaving()
        case .confirm:
            guard owned.window.attachedSheet == nil else {
                owned.window.makeKeyAndOrderFront(nil)
                return false
            }
            windows[id]?.closeState = .asking
            switch await ask(owned.window, session) {
            case .alertFirstButtonReturn:
                windows[id]?.closeState = .saving
                // Ends field editing so typed input commits.
                owned.window.makeFirstResponder(nil)
                await session.save()
            case .alertThirdButtonReturn:
                finishClose(id)
                return true
            default: return false
            }
        }
        // Decided again from the state now.
        guard windows[id] != nil else { return true }
        guard Self.closeDecision(hasUnsavedEdits: session.hasUnsavedEdits(), isSaving: session.isSaving()) == .close
        else { return false }
        finishClose(id)
        return true
    }

    private func ask(_ window: NSWindow, _ session: EditingSession) async -> NSApplication.ModalResponse {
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
        return await alert.beginSheetModal(for: window)
    }

    private func finishClose(_ id: ObjectIdentifier) {
        guard let owned = windows[id] else { return }
        windows[id]?.closeState = .closing
        beginClose(owned.window)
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
        if owned.session != nil { closingEditors += 1 }
        window.orderOut(nil)
        window.contentViewController = nil
        let id = UUID()
        let task = Task { [weak self] in
            await owned.cleanup()
            owned.window.delegate = nil
            owned.window.close()
            self?.closing.removeValue(forKey: id)
            if owned.session != nil {
                self?.closingEditors -= 1
                self?.updateActivationPolicy()
            }
        }
        closing[id] = task
    }

    /// Demotes after the last editor closes.
    private func updateActivationPolicy() {
        let editors = windows.values.filter { $0.session != nil }.count + closingEditors
        let wanted = Self.activationPolicy(openEditors: editors)
        guard NSApp.activationPolicy() != wanted else { return }
        guard NSApp.setActivationPolicy(wanted), NSApp.activationPolicy() == wanted else {
            Logger(category: "editor").error("Activation policy did not change to \(wanted.rawValue, privacy: .public)")
            return
        }
    }
}
