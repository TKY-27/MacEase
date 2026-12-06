import CoreGraphics

enum FinderPreviewGeometry {
    static let defaultWidth: CGFloat = 360
    static let minimumWidth: CGFloat = 280

    enum Dock: Equatable {
        case right, left, inset

        var resizesLeadingEdge: Bool { self != .left }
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

    static func placement(window: CGRect, screen: CGRect, width: CGFloat, dock: Dock = .right) -> Placement {
        let resolved = paneWidth(width, screen: screen)
        let x: CGFloat
        switch dock {
        case .right: x = window.maxX
        case .left: x = window.minX - resolved
        case .inset: x = window.maxX - resolved
        }
        // Finder may extend past the visible frame.
        let bottom = min(max(window.minY, screen.minY), screen.maxY)
        let top = max(min(window.maxY, screen.maxY), bottom)
        return Placement(frame: CGRect(x: x, y: bottom, width: resolved, height: top - bottom), dock: dock)
    }

    static func resize(placement: Placement, screen: CGRect, delta: CGFloat) -> CGFloat {
        paneWidth(placement.frame.width + (placement.dock.resizesLeadingEdge ? -delta : delta), screen: screen)
    }
}
