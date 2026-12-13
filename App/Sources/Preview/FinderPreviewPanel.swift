import AppKit
import SwiftUI

@MainActor
final class FinderPreviewPanel: NSPanel {
    private static let widthKey = "finderPreviewWidth"
    // Measured from Finder windows on macOS 27.
    static let finderCornerRadius: CGFloat = 16
    private static let undockedSize = NSSize(width: FinderPreviewGeometry.defaultWidth, height: 600)
    private static let minimumSize = NSSize(width: FinderPreviewGeometry.minimumWidth, height: 420)
    private static let frameEpsilon: CGFloat = 0.01
    private let defaults: UserDefaults
    private let container = ClippedBackgroundView()
    private(set) var previewWidth: CGFloat
    private(set) var displayedWidth: CGFloat
    let isDocked: Bool
    private var appliedDock: FinderPreviewGeometry.Dock?
    private var appliedFrame: CGRect?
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
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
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
        let cornersChanged = appliedDock != placement.dock || container.layer?.masksToBounds != true
        let frameChanged = appliedFrame != placement.frame
        let needsOrder = !isVisible || orderedAbove != windowID
        let sameSize =
            abs(frame.width - placement.frame.width) < Self.frameEpsilon
            && abs(frame.height - placement.frame.height) < Self.frameEpsilon

        if frameChanged && sameSize && !cornersChanged && !needsOrder {
            // Origin-only move avoids resize and redraw.
            setFrameOrigin(placement.frame.origin)
            appliedFrame = placement.frame
            return
        }

        if cornersChanged || frameChanged || needsOrder {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if cornersChanged { roundOuterCorners(placement.dock) }
            if frameChanged {
                if sameSize {
                    setFrameOrigin(placement.frame.origin)
                } else {
                    setFrame(placement.frame, display: false, animate: false)
                }
                appliedFrame = placement.frame
            }
            if needsOrder { layoutIfNeeded() }
            CATransaction.commit()
        }
        if needsOrder {
            order(.above, relativeTo: Int(windowID))
            orderedAbove = windowID
        }
    }

    override func orderOut(_ sender: Any?) {
        orderedAbove = nil
        super.orderOut(sender)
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
        appliedDock = dock
        guard let layer = container.layer else { return }
        hasShadow = dock != .preview
        layer.cornerRadius = dock == .preview ? 0 : Self.finderCornerRadius
        layer.masksToBounds = true
        switch dock {
        case .right: layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case .left: layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        case .preview: layer.maskedCorners = []
        case .inset:
            layer.maskedCorners = [
                .layerMinXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMinYCorner, .layerMaxXMaxYCorner,
            ]
        }
    }

    // Solid backing prevents transparent resize flashes.
    private final class ClippedBackgroundView: NSView {
        override var wantsUpdateLayer: Bool { true }

        override func updateLayer() {
            layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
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
    let left: Bool
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> ResizeView { ResizeView(left: left, resize: resize) }

    func updateNSView(_ nsView: ResizeView, context: Context) {
        nsView.resize = resize
        nsView.left = left
    }

    @MainActor
    final class ResizeView: NSView {
        private static let gripSize = NSSize(width: 3, height: 36)
        private static let gripInset: CGFloat = 3
        var resize: (CGFloat) -> Void
        var left: Bool {
            didSet { needsDisplay = true }
        }
        private var previousX: CGFloat = 0
        private var highlighted = false {
            didSet { needsDisplay = true }
        }

        init(left: Bool, resize: @escaping (CGFloat) -> Void) {
            self.left = left
            self.resize = resize
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        private var cursor: NSCursor {
            NSCursor.frameResize(position: left ? .left : .right, directions: .all)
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
            let x = left ? Self.gripInset : bounds.width - Self.gripInset - size.width
            let grip = NSRect(x: x, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
            NSColor.tertiaryLabelColor.setFill()
            NSBezierPath(roundedRect: grip, xRadius: size.width / 2, yRadius: size.width / 2).fill()
        }
    }
}
