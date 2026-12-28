import CoreGraphics

enum FinderPreviewGeometry {
    static let defaultWidth: CGFloat = 360
    static let minimumWidth: CGFloat = 280
    // Outlasts pointer jitter and rounding (ADR 0095).
    static let hysteresis: CGFloat = 8

    enum Dock: Equatable {
        case right, left, inset

        var overFinder: Bool { self == .inset }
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
        min(screen.width, max(minimumWidth, min(screen.width / 2, width)))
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

    /// Uses available margin down to minimum width.
    static func fittedPlacement(window: CGRect, screen: CGRect, width: CGFloat, preferring current: Dock? = nil)
        -> Placement?
    {
        placement(window: window, screen: screen, width: width, preferring: current, flexible: true)
    }

    static func placement(
        window: CGRect, screen: CGRect, width: CGFloat, preferring current: Dock? = nil, flexible: Bool = false
    ) -> Placement? {
        // Finder may extend past the visible frame.
        let bottom = max(window.minY, screen.minY)
        let top = min(window.maxY, screen.maxY)
        guard top > bottom else { return nil }
        let preferred = paneWidth(width, screen: screen)
        let floor = flexible ? min(preferred, minimumWidth) : preferred
        func frame(_ x: CGFloat, _ width: CGFloat) -> CGRect {
            CGRect(x: x, y: bottom, width: width, height: top - bottom)
        }
        let rightActual = window.maxX >= screen.minX ? min(preferred, screen.maxX - window.maxX) : 0
        let leftActual = window.minX <= screen.maxX ? min(preferred, window.minX - screen.minX) : 0
        // Ignore small gains across the seam.
        if current == .right && rightActual >= floor && leftActual - rightActual < hysteresis {
            return Placement(frame: frame(window.maxX, rightActual), dock: .right)
        }
        if current == .left && leftActual >= floor && rightActual - leftActual < hysteresis {
            return Placement(frame: frame(window.minX - leftActual, leftActual), dock: .left)
        }
        // Switching sides or leaving overlap needs margin.
        let needsMargin = current == .inset || (flexible && current != nil)
        let enter = needsMargin ? screen.insetBy(dx: hysteresis, dy: 0) : screen
        let rightEnter = window.maxX >= enter.minX ? enter.maxX - window.maxX : -1
        let leftEnter = window.minX <= enter.maxX ? window.minX - enter.minX : -1
        if rightEnter >= floor && (leftEnter < floor || rightActual >= leftActual) {
            return Placement(frame: frame(window.maxX, rightActual), dock: .right)
        }
        if leftEnter >= floor {
            return Placement(frame: frame(window.minX - leftActual, leftActual), dock: .left)
        }
        return Placement(
            frame: frame(min(max(window.maxX - preferred, screen.minX), screen.maxX - preferred), preferred),
            dock: .inset)
    }

    static let tabSize = CGSize(width: 28, height: 72)

    static func tab(for pane: Placement, window: CGRect, screen: CGRect, preferring current: Dock? = nil) -> Placement {
        let width = tabSize.width
        let height = min(tabSize.height, pane.frame.height)
        let y = pane.frame.midY - height / 2
        func tab(_ dock: Dock, at x: CGFloat) -> Placement {
            Placement(frame: CGRect(x: x, y: y, width: width, height: height), dock: dock)
        }
        let leftFits = window.minX <= screen.maxX && window.minX - width >= screen.minX
        let right = window.maxX >= screen.minX ? screen.maxX - window.maxX : 0
        let keepLeft = current == .left && right < width + hysteresis
        if leftFits && (pane.dock == .left || keepLeft || right < width) {
            return tab(.left, at: window.minX - width)
        }
        if right >= width {
            return tab(.right, at: window.maxX)
        }
        return tab(.inset, at: pane.frame.maxX - width)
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
