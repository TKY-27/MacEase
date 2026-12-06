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

    /// Space taken from Finder; see ADR 0095.
    struct Reservation: Codable, Equatable {
        // Pid plus launch date identify one run.
        struct Window: Codable, Equatable {
            let finder: pid_t
            let launched: Date?
            let number: CGWindowID
        }

        enum Write: Codable, Equatable {
            case reserve(CGRect)
            case restore(CGRect)

            var frame: CGRect {
                switch self {
                case .reserve(let frame), .restore(let frame): frame
                }
            }
        }

        enum Event: Equatable {
            case releasing(current: CGRect, screen: CGRect)
            // After writes, failures and relaunches.
            case reported(CGRect)
        }

        let window: Window
        var original: CGRect
        var applied: CGRect
        var dock: Dock
        var screen: CGRect
        var pending: Write? = nil

        // Moves and height belong to the user.
        func restoring(_ current: CGRect, on screen: CGRect) -> CGRect? {
            guard current.width == applied.width else { return nil }
            var restored = CGRect(
                x: current.minX + original.minX - applied.minX, y: current.minY,
                width: original.width, height: current.height)
            if screen != self.screen {
                restored.size.width = max(current.width, min(restored.width, screen.width))
                restored.origin.x = max(screen.minX, min(restored.minX, screen.maxX - restored.width))
            }
            return restored == current ? nil : restored
        }

        func planned(_ frame: CGRect, from current: CGRect, on screen: CGRect) -> Reservation {
            var next = self
            next.original = restoring(current, on: screen) ?? current
            next.applied = current
            next.screen = screen
            next.pending = .reserve(frame)
            return next
        }

        // A crash can leave a write unsettled.
        func settled(_ current: CGRect) -> Reservation? {
            pending == nil ? self : next(.reported(current))
        }

        /// Nil once Finder is owed nothing.
        func next(_ event: Event) -> Reservation? {
            switch event {
            case .releasing(let current, let screen):
                guard let held = settled(current), let restored = held.restoring(current, on: screen) else {
                    return nil
                }
                var next = held
                next.original = restored
                next.applied = current
                next.screen = screen
                next.pending = .restore(restored)
                return next
            case .reported(let frame):
                var next = self
                next.pending = nil
                switch pending {
                case .reserve:
                    next.applied = frame
                case .restore:
                    // Any change means the restore landed.
                    if frame != applied { return nil }
                case nil:
                    // A user width change ends the debt.
                    guard frame.width != applied.width else { return self }
                    next.original = frame
                    next.applied = frame
                }
                return next
            }
        }
    }

    static func reserve(
        _ held: Reservation?, window: Reservation.Window, current: CGRect, screen: CGRect, width: CGFloat
    ) -> Reservation {
        let owned = held.flatMap { $0.window == window ? $0.settled(current) : nil }
        if let owned {
            for side: Dock in [owned.dock, owned.dock == .right ? .left : .right]
            where fits(placement(window: current, screen: screen, width: width, dock: side).frame, on: screen) {
                var reservation = owned.planned(current, from: current, on: screen)
                reservation.dock = side
                return reservation
            }
        }
        let held =
            owned ?? Reservation(window: window, original: current, applied: current, dock: .right, screen: screen)
        let split = attach(window: held.restoring(current, on: screen) ?? current, screen: screen, width: width)
        var reservation = held.planned(split.finder, from: current, on: screen)
        reservation.dock = split.dock
        return reservation
    }

    /// Saves before writing; Finder's report settles it.
    static func commit(
        _ planned: Reservation, save: (Reservation?) -> Void, size: (CGSize) throws -> Void,
        origin: (CGPoint) throws -> Void, report: () throws -> CGRect
    ) throws -> CGRect {
        save(planned)
        var refusal: (any Error)?
        if let frame = planned.pending?.frame {
            do {
                if frame.size != planned.applied.size { try size(frame.size) }
                if frame.origin != planned.applied.origin { try origin(frame.origin) }
            } catch {
                refusal = error
            }
        }
        let reported = try report()
        save(planned.next(.reported(reported)))
        if let refusal { throw refusal }
        return reported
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
        let wanted = window.width - pane >= finderFloor ? window.width - pane : window.width
        finder.size.width = min(wanted, screen.width - pane)
        // Stay on screen, moving Finder least.
        let rightX = min(max(window.minX, screen.minX), screen.maxX - pane - finder.width)
        let leftX = max(min(window.minX, screen.maxX - finder.width), screen.minX + pane)
        if abs(leftX - window.minX) < abs(rightX - window.minX) {
            finder.origin.x = leftX
            return Split(finder: finder, dock: .left)
        }
        finder.origin.x = rightX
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
        // Finder may extend past the visible frame.
        let bottom = min(max(window.minY, screen.minY), screen.maxY)
        let top = max(min(window.maxY, screen.maxY), bottom)
        return Placement(frame: CGRect(x: x, y: bottom, width: resolved, height: top - bottom), dock: dock)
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
