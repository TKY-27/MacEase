import AppKit
import SwiftUI

@MainActor
final class FinderPreviewPanel: NSPanel {
    private static let widthKey = "finderPreviewWidth"
    // Measured from Finder windows on macOS 27.
    static let finderCornerRadius: CGFloat = 16
    private static let undockedSize = NSSize(width: FinderPreviewGeometry.defaultWidth, height: 600)
    private static let minimumSize = NSSize(width: FinderPreviewGeometry.minimumWidth, height: 420)
    private let defaults: UserDefaults
    private let container = NSView()
    private(set) var previewWidth: CGFloat
    private(set) var displayedWidth: CGFloat
    let isDocked: Bool
    private var dock = FinderPreviewGeometry.Dock.right
    private var orderedAbove: CGWindowID?
    var closeRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(content: NSView, docked: Bool, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isDocked = docked
        let saved = defaults.double(forKey: Self.widthKey)
        previewWidth = saved.isFinite && saved > 0 ? saved : FinderPreviewGeometry.defaultWidth
        displayedWidth = previewWidth
        super.init(
            contentRect: NSRect(origin: .zero, size: Self.undockedSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = String(localized: "Finder Preview")
        level = .normal
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isFloatingPanel = false
        animationBehavior = .none
        // Clicks leave Finder's keyboard focus alone.
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        container.wantsLayer = true
        container.layer?.cornerCurve = .continuous
        content.frame = container.bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)
        contentView = container
        if docked {
            isOpaque = false
            backgroundColor = .clear
            hasShadow = true
        } else {
            styleMask = [.titled, .closable, .resizable]
            contentMinSize = Self.minimumSize
            setContentSize(Self.undockedSize)
            center()
        }
    }

    func setPreviewWidth(_ width: CGFloat) {
        previewWidth = width
        defaults.set(previewWidth, forKey: Self.widthKey)
    }

    func dock(_ placement: FinderPreviewGeometry.Placement, above windowID: CGWindowID) {
        displayedWidth = placement.frame.width
        if placement.dock != dock || container.layer?.masksToBounds != true { roundOuterCorners(placement.dock) }
        if frame != placement.frame { setFrame(placement.frame, display: false) }
        if !isVisible || orderedAbove != windowID {
            order(.above, relativeTo: Int(windowID))
            orderedAbove = windowID
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // Caps Lock must not block Command-W.
        let closes =
            event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
            && event.charactersIgnoringModifiers?.lowercased() == "w"
        guard closes, let closeRequested else { return super.performKeyEquivalent(with: event) }
        closeRequested()
        return true
    }

    private func roundOuterCorners(_ dock: FinderPreviewGeometry.Dock) {
        self.dock = dock
        guard let layer = container.layer else { return }
        layer.cornerRadius = Self.finderCornerRadius
        layer.masksToBounds = true
        switch dock {
        case .right: layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case .left: layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case .inset:
            layer.maskedCorners = [
                .layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner,
            ]
        }
    }
}

extension NSWindow {
    // Ordering above new Finder windows can fail.
    func raiseAboveIfBehind(_ finderWindow: CGWindowID) {
        guard isVisible, let stack = NSWindow.windowNumbers(options: .allApplications),
            Self.isBehind(windowNumber, finderWindow, frontToBack: stack)
        else { return }
        order(.above, relativeTo: Int(finderWindow))
    }

    static func isBehind(_ window: Int, _ finderWindow: CGWindowID, frontToBack stack: [NSNumber]) -> Bool {
        guard let finderIndex = stack.firstIndex(of: NSNumber(value: finderWindow)),
            let index = stack.firstIndex(of: NSNumber(value: window))
        else { return false }
        return index > finderIndex
    }
}

struct PreviewResizeEdge: NSViewRepresentable {
    let leading: Bool
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> ResizeView { ResizeView(leading: leading, resize: resize) }

    func updateNSView(_ nsView: ResizeView, context: Context) {
        nsView.resize = resize
        nsView.leading = leading
    }

    @MainActor
    final class ResizeView: NSView {
        private static let gripSize = NSSize(width: 3, height: 36)
        private static let gripInset: CGFloat = 3
        var resize: (CGFloat) -> Void
        var leading: Bool {
            didSet { needsDisplay = true }
        }
        private var previousX: CGFloat = 0
        private var highlighted = false {
            didSet { needsDisplay = true }
        }

        init(leading: Bool, resize: @escaping (CGFloat) -> Void) {
            self.leading = leading
            self.resize = resize
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        private var cursor: NSCursor {
            NSCursor.frameResize(position: leading ? .left : .right, directions: .all)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            // Finder usually stays the active application.
            addTrackingArea(
                NSTrackingArea(
                    rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                    owner: self))
        }

        override func mouseEntered(with event: NSEvent) {
            highlighted = true
            cursor.set()
        }

        override func mouseMoved(with event: NSEvent) { cursor.set() }

        override func mouseExited(with event: NSEvent) {
            highlighted = false
            NSCursor.arrow.set()
        }

        override func mouseDown(with event: NSEvent) { previousX = NSEvent.mouseLocation.x }

        override func mouseDragged(with event: NSEvent) {
            let x = NSEvent.mouseLocation.x
            resize(x - previousX)
            previousX = x
            cursor.set()
        }

        override func draw(_ dirtyRect: NSRect) {
            guard highlighted else { return }
            let size = Self.gripSize
            let x = leading ? Self.gripInset : bounds.width - Self.gripInset - size.width
            let grip = NSRect(x: x, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(roundedRect: grip, xRadius: size.width / 2, yRadius: size.width / 2).fill()
        }
    }
}
