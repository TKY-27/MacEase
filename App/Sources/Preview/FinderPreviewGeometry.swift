import Foundation

enum FinderPreviewGeometry {
    static let defaultWidth: CGFloat = 360
    static let minimumWidth: CGFloat = 280
    // Preserve sidebar and file-list space.
    static let finderFloor: CGFloat = 600

    enum Dock: Equatable {
        case right, left, inset

        var resizesLeadingEdge: Bool { self != .left }
    }

    struct Placement: Equatable {
        let frame: CGRect
        let dock: Dock
    }

    struct Split {
        let finder: CGRect
        let dock: Dock

        func restoring(_ original: CGRect, current: CGRect) -> CGRect? {
            guard current.size == finder.size, original != finder else { return nil }
            return original.offsetBy(dx: current.minX - finder.minX, dy: current.minY - finder.minY)
        }
    }

    static func appKitFrame(axFrame: CGRect, primaryScreenTop: CGFloat) -> CGRect {
        CGRect(
            x: axFrame.minX, y: primaryScreenTop - axFrame.maxY,
            width: axFrame.width, height: axFrame.height)
    }

    private static func paneWidth(_ width: CGFloat, window: CGRect, screen: CGRect, overlay: Bool = false) -> CGFloat {
        let preferred = min(screen.width / 2, max(minimumWidth, width))
        guard !overlay else { return preferred }
        let floor = min(finderFloor, window.width, screen.width - 1)
        return min(preferred, screen.width - floor)
    }

    static func attach(window: CGRect, screen: CGRect, width: CGFloat, currentDock: Dock? = nil) -> Split {
        let pane = paneWidth(width, window: window, screen: screen)
        if let currentDock {
            for side in [currentDock, currentDock == .right ? .left : .right] {
                let frame = placement(window: window, screen: screen, width: width, dock: side).frame
                if frame.minX >= screen.minX && frame.maxX <= screen.maxX {
                    return Split(finder: window, dock: side)
                }
            }
        }
        var finder = window
        if window.width - pane >= finderFloor {
            finder.size.width -= pane
            return Split(finder: finder, dock: .right)
        }
        finder.size.width = min(window.width, screen.width - pane)
        let rightX = min(window.minX, screen.maxX - pane - finder.width)
        let leftX = max(window.minX, screen.minX + pane)
        if leftX - window.minX < window.minX - rightX {
            finder.origin.x = min(screen.maxX - finder.width, leftX)
            return Split(finder: finder, dock: .left)
        }
        finder.origin.x = max(screen.minX, rightX)
        return Split(finder: finder, dock: .right)
    }

    static func placement(window: CGRect, screen: CGRect, width: CGFloat, dock: Dock = .right) -> Placement {
        let resolved = paneWidth(width, window: window, screen: screen, overlay: dock == .inset)
        let x: CGFloat
        switch dock {
        case .right: x = window.maxX
        case .left: x = window.minX - resolved
        case .inset: x = window.maxX - resolved
        }
        return Placement(
            frame: CGRect(x: x, y: window.minY, width: resolved, height: window.height), dock: dock)
    }

    static func resize(window: CGRect, placement: Placement, screen: CGRect, delta: CGFloat) -> (CGRect, CGFloat) {
        let current = placement.frame.width
        let proposed = paneWidth(
            current + (placement.dock.resizesLeadingEdge ? -delta : delta), window: window, screen: screen,
            overlay: placement.dock == .inset)
        guard placement.dock != .inset else { return (window, proposed) }
        let width = min(proposed, current + max(0, window.width - finderFloor))
        var finder = window
        finder.size.width += current - width
        if placement.dock == .left { finder.origin.x += width - current }
        return (finder, width)
    }
}
