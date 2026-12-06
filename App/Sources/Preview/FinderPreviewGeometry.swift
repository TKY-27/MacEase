import CoreGraphics
import Foundation

enum FinderPreviewGeometry {
    static let defaultWidth: CGFloat = 360
    static let minimumWidth: CGFloat = 280
    // Preserve sidebar and file-list space.
    static let finderFloor: CGFloat = 600

    enum Dock: Codable, Equatable {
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
    }

    /// Space MacEase took from one Finder window.
    struct Reservation: Codable, Equatable {
        let finder: pid_t
        let window: CGWindowID
        var original: CGRect
        // Only writes Finder accepted.
        var applied: CGRect
        var dock: Dock

        // Moves and height belong to the user.
        func restoring(_ current: CGRect) -> CGRect? {
            guard current.width == applied.width else { return nil }
            let restored = CGRect(
                x: current.minX + original.minX - applied.minX, y: current.minY,
                width: original.width, height: current.height)
            return restored == current ? nil : restored
        }

        mutating func plan(_ frame: CGRect, from current: CGRect) {
            original = restoring(current) ?? current
            applied = frame
        }
    }

    /// Returns the frame to write as `applied`.
    static func reserve(
        _ held: Reservation?, finder: pid_t, window: CGWindowID, current: CGRect, screen: CGRect, width: CGFloat
    ) -> Reservation {
        let owned = held.flatMap { $0.finder == finder && $0.window == window ? $0 : nil }
        var reservation =
            owned ?? Reservation(finder: finder, window: window, original: current, applied: current, dock: .right)
        if let owned {
            for side: Dock in [owned.dock, owned.dock == .right ? .left : .right]
            where fits(placement(window: current, screen: screen, width: width, dock: side).frame, on: screen) {
                reservation.plan(current, from: current)
                reservation.dock = side
                return reservation
            }
        }
        let split = attach(window: reservation.restoring(current) ?? current, screen: screen, width: width)
        reservation.plan(split.finder, from: current)
        reservation.dock = split.dock
        return reservation
    }

    // Partial failures stay restorable.
    static func write(
        _ frame: CGRect, over acknowledged: inout CGRect, size: (CGSize) throws -> Void,
        origin: (CGPoint) throws -> Void
    ) rethrows {
        if frame.size != acknowledged.size {
            try size(frame.size)
            acknowledged.size = frame.size
        }
        if frame.origin != acknowledged.origin {
            try origin(frame.origin)
            acknowledged.origin = frame.origin
        }
    }

    static func fits(_ frame: CGRect, on screen: CGRect) -> Bool {
        frame.minX >= screen.minX && frame.maxX <= screen.maxX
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

    static func attach(window: CGRect, screen: CGRect, width: CGFloat) -> Split {
        let pane = paneWidth(width, window: window, screen: screen)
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
