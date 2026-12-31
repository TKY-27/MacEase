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
    private let container = NSView()
    private var corners: NSPanel?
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
            styleMask: docked ? [.borderless, .nonactivatingPanel] : [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        title = String(localized: "Finder Preview")
        level = .normal
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isFloatingPanel = false
        animationBehavior = .none
        container.wantsLayer = true
        container.layer?.cornerCurve = .continuous
        content.frame = container.bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)
        contentView = container
        if docked {
            // Clicks leave Finder's keyboard focus alone.
            becomesKeyOnlyIfNeeded = true
            collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications, .ignoresCycle]
            isOpaque = false
            backgroundColor = .clear
            hasShadow = false
        } else {
            backgroundColor = .windowBackgroundColor
            contentMinSize = Self.minimumSize
            setContentSize(Self.undockedSize)
            center()
        }
    }

    func setPreviewWidth(_ width: CGFloat) {
        previewWidth = width
        defaults.set(previewWidth, forKey: Self.widthKey)
    }

    func dock(_ placement: FinderPreviewGeometry.Placement, above windowID: CGWindowID, joining finder: CGRect? = nil) {
        displayedWidth = placement.frame.width
        let side = placement.dock == .inset && finder != nil ? .right : placement.dock
        let cornersChanged = appliedDock != side || container.layer?.masksToBounds != true
        let joinsFinder = placement.dock != .inset && placement.frame.height == finder?.height
        let jointChanged = joinsFinder != (corners != nil)
        let frameChanged = appliedFrame != placement.frame
        let needsOrder = !isVisible || orderedAbove != windowID
        let sameSize =
            abs(frame.width - placement.frame.width) < Self.frameEpsilon
            && abs(frame.height - placement.frame.height) < Self.frameEpsilon

        if frameChanged && sameSize && !cornersChanged && !needsOrder && !jointChanged {
            // Origin-only move avoids resize and redraw.
            setFrameOrigin(placement.frame.origin)
            appliedFrame = placement.frame
            return
        }

        if cornersChanged || frameChanged || needsOrder || jointChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if cornersChanged { roundOuterCorners(side) }
            if frameChanged {
                if sameSize {
                    setFrameOrigin(placement.frame.origin)
                } else {
                    setFrame(placement.frame, display: false, animate: false)
                }
                appliedFrame = placement.frame
            }
            if joinsFinder {
                fitCorners(left: side == .left)
            } else if let corners {
                removeChildWindow(corners)
                corners.close()
                self.corners = nil
            }
            if needsOrder { layoutIfNeeded() }
            CATransaction.commit()
        }
        if needsOrder {
            order(.above, relativeTo: Int(windowID))
            orderedAbove = windowID
        }
    }

    // Fill only Finder's transparent corner cutouts.
    private func fitCorners(left: Bool) {
        let width = Self.finderCornerRadius * 2
        let rect = CGRect(x: left ? frame.maxX : frame.minX - width, y: frame.minY, width: width, height: frame.height)
        let joint =
            corners
            ?? NSPanel(
                contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        if corners == nil {
            joint.isReleasedWhenClosed = false
            joint.hidesOnDeactivate = false
            joint.ignoresMouseEvents = true
            joint.hasShadow = false
            joint.backgroundColor = .clear
            joint.isOpaque = false
            joint.animationBehavior = .none
            joint.collectionBehavior = collectionBehavior
            joint.contentView = FinderCornerFill()
            corners = joint
            addChildWindow(joint, ordered: .below)
        }
        if joint.frame != rect { joint.setFrame(rect, display: false) }
        (joint.contentView as? FinderCornerFill)?.left = left
    }

    override func orderOut(_ sender: Any?) {
        orderedAbove = nil
        super.orderOut(sender)
    }

    func yieldKeyboardFocus() {
        guard isDocked, isVisible else { return }
        // AppKit releases nonactivating key status on hiding.
        super.orderOut(nil)
        order(.above, relativeTo: Int(orderedAbove ?? 0))
        // Reordering can restore the previous editor.
        makeFirstResponder(nil)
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
        layer.cornerRadius = Self.finderCornerRadius
        layer.masksToBounds = true
        layer.maskedCorners =
            dock.resizesLeftEdge
            ? [.layerMinXMinYCorner, .layerMinXMaxYCorner]
            : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
    }
}

private final class FinderCornerFill: NSView {
    var left = false {
        didSet { if left != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = FinderPreviewPanel.finderCornerRadius
        let window = CGRect(x: left ? 0 : -bounds.width, y: 0, width: bounds.width * 2, height: bounds.height)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let cutout = NSBezierPath(rect: bounds)
        cutout.append(NSBezierPath(cgPath: shape.path(in: window).cgPath))
        cutout.windingRule = .evenOdd
        NSColor.windowBackgroundColor.setFill()
        cutout.fill()
    }
}

extension NSWindow {
    // Ordering above new Finder windows can fail.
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
