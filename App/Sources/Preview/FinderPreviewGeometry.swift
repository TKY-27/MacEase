import CoreGraphics

enum FinderPreviewGeometry {
    static let defaultWidth: CGFloat = 360
    static let minimumWidth: CGFloat = 280
    // Outlasts pointer jitter and rounding (ADR 0095).
    static let hysteresis: CGFloat = 8

    enum Dock: Equatable {
        case right, left, inset

        // The edge away from Finder moves.
        var resizesLeftEdge: Bool { self != .right }
    }

    struct Placement: Equatable {
        let frame: CGRect
        let dock: Dock
    }

    static func appKitFrame(axFrame: CGRect, primaryScreenTop: CGFloat) -> CGRect {
        CGRect(
            x: axFrame.minX, y: primaryScreenTop - axFrame.maxY,
            width: axFrame.width, height: axFrame.height)
    }

    private static func paneWidth(_ width: CGFloat, screen: CGRect) -> CGFloat {
        min(screen.width / 2, max(minimumWidth, width))
    }

    /// The display holding most of Finder.
    static func display(for window: CGRect, among frames: [CGRect], current: CGRect?) -> Int? {
        // The current display counts as slightly larger.
        func share(_ frame: CGRect) -> CGFloat {
            overlap(frame == current ? frame.insetBy(dx: -hysteresis, dy: -hysteresis) : frame, window)
        }
        return frames.indices.max { share(frames[$0]) < share(frames[$1]) }
    }

    private static func overlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let shared = lhs.intersection(rhs)
        return shared.isNull ? 0 : shared.width * shared.height
    }

    /// Beside Finder when room allows, else overlapping.
    static func placement(window: CGRect, screen: CGRect, width: CGFloat, preferring current: Dock? = nil)
        -> Placement?
    {
        // Finder may extend past the visible frame.
        let bottom = max(window.minY, screen.minY)
        let top = min(window.maxY, screen.maxY)
        guard top > bottom else { return nil }
        let pane = paneWidth(width, screen: screen)
        func frame(_ x: CGFloat) -> CGRect { CGRect(x: x, y: bottom, width: pane, height: top - bottom) }
        let sides = [(window.maxX, Dock.right), (window.minX - pane, .left)]
        // Leaving overlap needs clear room.
        let room = current == .inset ? screen.insetBy(dx: hysteresis, dy: 0) : screen
        // Keeps its side while it fits.
        for (x, dock) in current == .left ? sides.reversed() : sides where x >= room.minX && x + pane <= room.maxX {
            return Placement(frame: frame(x), dock: dock)
        }
        return Placement(frame: frame(min(max(window.maxX - pane, screen.minX), screen.maxX - pane)), dock: .inset)
    }

    /// Overlap mode's collapsed pane.
    static let tabSize = CGSize(width: 28, height: 72)

    /// A tab on Finder's edge, vertically centred.
    static func tucked(_ placement: Placement) -> Placement {
        let frame = placement.frame
        let height = min(tabSize.height, frame.height)
        return Placement(
            frame: CGRect(
                x: frame.maxX - tabSize.width, y: frame.midY - height / 2, width: tabSize.width, height: height),
            dock: placement.dock)
    }

    static func resize(_ placement: Placement, window: CGRect, screen: CGRect, delta: CGFloat) -> CGFloat {
        let width = paneWidth(
            placement.frame.width + (placement.dock.resizesLeftEdge ? -delta : delta), screen: screen)
        // Beside panes stop at the screen.
        switch placement.dock {
        case .right: return min(width, screen.maxX - window.maxX)
        case .left: return min(width, window.minX - screen.minX)
        case .inset: return width
        }
    }
}
