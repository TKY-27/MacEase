import AppKit
import SwiftUI

/// Esc must close every panel.
final class InputPanel: NSPanel {
    init(title: String) {
        super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        self.title = title
        level = .normal
        hidesOnDeactivate = false
        collectionBehavior = [.fullScreenAuxiliary]
        isReleasedWhenClosed = false
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }
}

/// Centered on the screen under the pointer.
@MainActor
final class PanelHost: NSObject, NSWindowDelegate {
    private var panels: [NSWindow] = []

    func show<Content: View>(title: String, content: (_ close: @escaping () -> Void) -> Content) {
        let panel = InputPanel(title: title)
        panel.delegate = self
        let controller = NSHostingController(rootView: content { [weak panel] in panel?.close() })
        controller.sizingOptions = [.preferredContentSize]
        panel.contentViewController = controller
        panel.setContentSize(controller.view.fittingSize)
        panels.append(panel)
        center(panel)
        HostConfiguration.current.present(panel)
    }

    private func center(_ panel: NSWindow) {
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2))
    }

    /// Async content can grow a panel off-screen.
    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let visible = window.screen?.visibleFrame,
            !visible.contains(window.frame)
        else { return }
        center(window)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // Tearing down the view cancels its scans.
        window.contentViewController = nil
        panels.removeAll { $0 === window }
    }
}
