import CoreGraphics

enum FinderPreviewGeometry {
    static let defaultWidth: CGFloat = 360
    static let minimumWidth: CGFloat = 280

    enum Dock: Equatable {
        case right, left, inset

        // The edge away from Finder moves.
        var resizesLeadingEdge: Bool { self != .right }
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

    /// Beside Finder when room allows, else overlapping.
    static func placement(window: CGRect, screen: CGRect, width: CGFloat, preferring side: Dock = .right)
        -> Placement?
    {
        // Finder may extend past the visible frame.
        let bottom = max(window.minY, screen.minY)
        let top = min(window.maxY, screen.maxY)
        guard top > bottom else { return nil }
        let pane = paneWidth(width, screen: screen)
        func frame(_ x: CGFloat) -> CGRect { CGRect(x: x, y: bottom, width: pane, height: top - bottom) }
        let sides = [(window.maxX, Dock.right), (window.minX - pane, .left)]
        // Keeps its side while it fits.
        for (x, dock) in side == .left ? sides.reversed() : sides where x >= screen.minX && x + pane <= screen.maxX {
            return Placement(frame: frame(x), dock: dock)
        }
        return Placement(frame: frame(min(max(window.maxX - pane, screen.minX), screen.maxX - pane)), dock: .inset)
    }

    static func resize(_ placement: Placement, window: CGRect, screen: CGRect, delta: CGFloat) -> CGFloat {
        let width = paneWidth(
            placement.frame.width + (placement.dock.resizesLeadingEdge ? -delta : delta), screen: screen)
        // Beside panes stop at the screen.
        switch placement.dock {
        case .right: return min(width, screen.maxX - window.maxX)
        case .left: return min(width, window.minX - screen.minX)
        case .inset: return width
        }
    }
}
