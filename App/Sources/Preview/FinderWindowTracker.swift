import AppKit
import ApplicationServices
import Engine
import os

@MainActor
final class FinderWindowTracker: NSObject {
    struct Target: Equatable {
        let id: CGWindowID
        let frame: CGRect
        let screen: CGRect
        let visible: Bool
        var fullScreen = false
    }

    private static let motionTail: CFTimeInterval = 0.2
    // Leaving full screen needs no faster check.
    private static let returnInterval: TimeInterval = 1
    // Saved reservations have one writer.
    private static weak var owner: FinderWindowTracker?
    private static let resizeBorder: CGFloat = 6
    private let logger = Logger(category: "finder-preview")
    private var application: AXUIElement?
    private var observer: AXObserver?
    private var window: AXUIElement?
    private var finder: NSRunningApplication?
    private var displayLink: CADisplayLink?
    private weak var motionScreen: NSScreen?
    private var motionUntil: CFTimeInterval = 0
    private var mouseMonitor: Any?
    private static let reservationsKey = "finderPreview.reservations"
    private var reservation: FinderPreviewGeometry.Reservation? {
        didSet { saveReservations() }
    }
    // Owed space survives access loss and relaunch.
    private var parked: [FinderPreviewGeometry.Reservation] = [] {
        didSet { saveReservations() }
    }
    var paneDock: FinderPreviewGeometry.Dock { reservation?.dock ?? .right }

    private var minimized = false
    private var visibilityTimer: Timer?
    private var returnTimer: Timer?
    private var lastFailure: AXError?
    private(set) var target: Target?
    var changed: (() -> Void)?
    var focused: (() -> Void)?
    private var focusPending = false
    var ended: (() -> Void)?
    var failed: (() -> Void)?

    var finderIsFrontmost: Bool { finder?.isActive == true }

    private static let appNotifications = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification]
    private static let windowNotifications = [
        kAXMovedNotification, kAXResizedNotification, kAXUIElementDestroyedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    func start() throws {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        else { throw TrackingError.finderUnavailable }
        Self.owner?.endReturn()
        Self.owner = self
        self.finder = finder
        loadReservations(finder)
        let application = AXUIElementCreateApplication(finder.processIdentifier)
        self.application = application
        var created: AXObserver?
        let status = AXObserverCreate(
            finder.processIdentifier,
            { _, element, notification, context in
                guard let context else { return }
                let tracker = Unmanaged<FinderWindowTracker>.fromOpaque(context).takeUnretainedValue()
                MainActor.assumeIsolated {
                    tracker.received(element, notification: notification as String)
                }
            }, &created)
        guard status == .success, let created else { throw TrackingError.accessibility(status) }
        observer = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        for notification in Self.appNotifications { try observe(application, notification) }
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didTerminateApplicationNotification,
        ] {
            center.addObserver(self, selector: #selector(workspaceChanged), name: name, object: nil)
        }
        visibilityTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let target = self.target, target.visible,
                    target.frame.insetBy(dx: -Self.resizeBorder, dy: -Self.resizeBorder).contains(NSEvent.mouseLocation)
                else { return }
                self.wakeMotion()
            }
        }
        try retarget()
        refresh()
    }

    func stop() {
        visibilityTimer?.invalidate()
        visibilityTimer = nil
        let owed = reservation?.window ?? target.flatMap { key($0.id) }
        releasePane()
        displayLink?.invalidate()
        displayLink = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            if let application {
                for notification in Self.appNotifications {
                    AXObserverRemoveNotification(observer, application, notification as CFString)
                }
            }
            removeWindowNotifications(observer)
        }
        observer = nil
        application = nil
        target = nil
        finder = nil
        guard let owed, parked.contains(where: { $0.window == owed }) else {
            window = nil
            return
        }
        awaitReturn(owed)
    }

    // Owed width waits out full screen.
    private func awaitReturn(_ owed: FinderPreviewGeometry.Reservation.Window) {
        returnTimer = Timer.scheduledTimer(withTimeInterval: Self.returnInterval, repeats: true) { _ in
            MainActor.assumeIsolated { self.returnOwedWidth(owed) }
        }
    }

    private func returnOwedWidth(_ owed: FinderPreviewGeometry.Reservation.Window) {
        guard let window, parked.contains(where: { $0.window == owed }) else { return endReturn() }
        do {
            guard try !Self.isFullScreen(window) else { return }
            reservation = unpark(owed)
            releasePane()
        } catch TrackingError.accessibility(.invalidUIElement) {
            _ = unpark(owed)
        } catch {
            logger.error("Could not check Finder window: \(error.localizedDescription, privacy: .private)")
        }
        endReturn()
    }

    private func endReturn() {
        guard returnTimer != nil else { return }
        returnTimer?.invalidate()
        returnTimer = nil
        window = nil
    }

    func frontWindowMatchesTarget() -> Bool {
        guard let application, let window else { return false }
        do {
            let focused = try Self.element(application, attribute: kAXFocusedWindowAttribute)
            return CFEqual(focused, window)
        } catch TrackingError.accessibility(.noValue) {
            return false
        } catch {
            report(error)
            return false
        }
    }

    private func received(_ element: AXUIElement, notification: String) {
        if notification == kAXUIElementDestroyedNotification, let window, CFEqual(element, window) {
            windowClosed()
            return
        }
        if Self.appNotifications.contains(notification) {
            focusPending = true
            do { try retarget() } catch { report(error) }
        }
        if notification == kAXMovedNotification || notification == kAXResizedNotification,
            target?.visible == true
        {
            wakeMotion()
            return
        }
        refresh()
    }

    // Another Finder window may take focus.
    private func windowClosed() {
        if let observer { removeWindowNotifications(observer) }
        reservation = nil
        if let id = target.flatMap({ key($0.id) }) { _ = unpark(id) }
        window = nil
        target = nil
        focusPending = true
        do { try retarget() } catch { report(error) }
        refresh()
    }

    @objc private func workspaceChanged() {
        guard finder?.isTerminated == false else {
            ended?()
            return
        }
        if finderIsFrontmost {
            focusPending = true
            do { try retarget() } catch { report(error) }
        }
        refresh()
    }

    private func wakeMotion() {
        guard let screen = motionScreen else { return }
        motionUntil = CACurrentMediaTime() + Self.motionTail
        guard displayLink == nil else { return }
        let link = screen.displayLink(target: self, selector: #selector(sampleMotion))
        displayLink = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func sampleMotion() {
        guard let previous = target, previous.visible else {
            displayLink?.invalidate()
            displayLink = nil
            return
        }
        do {
            try sample(previous.id)
            if NSEvent.pressedMouseButtons & 1 == 0 && CACurrentMediaTime() >= motionUntil {
                displayLink?.invalidate()
                displayLink = nil
                if reservation != nil { changed?() }
            }
        } catch { report(error) }
    }

    private func retarget() throws {
        guard let application else { return }
        let focused: AXUIElement
        do {
            focused = try Self.element(application, attribute: kAXFocusedWindowAttribute)
        } catch TrackingError.accessibility(.noValue) {
            return
        }
        if let window, CFEqual(window, focused) { return }
        if let observer { removeWindowNotifications(observer) }
        releasePane()
        window = focused
        target = nil
        for notification in Self.windowNotifications { try observe(focused, notification) }
    }

    private func observe(_ element: AXUIElement, _ notification: String) throws {
        guard let observer else { return }
        let status = AXObserverAddNotification(
            observer, element, notification as CFString, Unmanaged.passUnretained(self).toOpaque())
        guard status == .success || status == .notificationAlreadyRegistered else {
            throw TrackingError.accessibility(status)
        }
    }

    private func removeWindowNotifications(_ observer: AXObserver) {
        guard let window else { return }
        for notification in Self.windowNotifications {
            AXObserverRemoveNotification(observer, window, notification as CFString)
        }
    }

    private func refresh() {
        guard let finder else { return }
        if finder.isTerminated {
            ended?()
            return
        }
        guard let window else {
            changed?()
            return
        }
        do {
            let id: CGWindowID
            if let target {
                id = target.id
            } else {
                let bounds = try Self.bounds(window)
                guard let records = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
                else { throw TrackingError.invalidAttribute }
                let matching = records.first { record in
                    guard (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == finder.processIdentifier,
                        (record[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                        let frame = Self.rect(record)
                    else { return false }
                    return abs(frame.minX - bounds.minX) < 2 && abs(frame.minY - bounds.minY) < 2
                        && abs(frame.width - bounds.width) < 2 && abs(frame.height - bounds.height) < 2
                }
                guard let number = matching?[kCGWindowNumber as String] as? NSNumber else {
                    changed?()
                    return
                }
                id = number.uint32Value
            }
            minimized = try Self.attribute(window, kAXMinimizedAttribute) as? Bool == true
            try sample(id, fullScreen: Self.isFullScreen(window))
            if focusPending {
                focusPending = false
                focused?()
            }
        } catch { report(error) }
    }

    private static func rect(_ record: [String: Any]) -> CGRect? {
        guard let bounds = record[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    private func sample(_ id: CGWindowID, fullScreen: Bool? = nil) throws {
        guard let window, let finder, let primary = NSScreen.screens.first else { return }
        guard let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
        else { throw TrackingError.invalidAttribute }
        let record = records.first
        let frame =
            record.flatMap(Self.rect).map {
                FinderPreviewGeometry.appKitFrame(axFrame: $0, primaryScreenTop: primary.frame.maxY)
            } ?? target?.frame
        guard let frame, let screen = Self.screen(containing: frame) else { return }
        if motionScreen != screen {
            displayLink?.invalidate()
            displayLink = nil
            motionScreen = screen
        }
        let previous = target
        var overlay = fullScreen ?? previous?.fullScreen ?? false
        if previous?.frame != frame {
            wakeMotion()
            if fullScreen == nil, frame.size != previous?.frame.size, overlay != (frame.size == screen.frame.size) {
                overlay = try Self.isFullScreen(window)
            }
            if !overlay, let reservation, reservation.window.number == id, reservation.applied.width != frame.width {
                self.reservation = reservation.next(.reported(try Self.appKitBounds(window)))
            }
        }
        target = Target(
            id: id, frame: frame, screen: screen.visibleFrame,
            visible: record?[kCGWindowIsOnscreen as String] as? Bool == true && !finder.isHidden && !minimized,
            fullScreen: overlay
        )
        lastFailure = nil
        if previous != target { changed?() }
    }

    func reservePane(width: CGFloat) throws {
        guard let window, let target, let owner = key(target.id), !target.fullScreen else { return }
        if let reservation, reservation.window == owner, reservation.pending == nil {
            guard displayLink == nil else { return }
            let frame = FinderPreviewGeometry.placement(
                window: target.frame, screen: target.screen, width: width, dock: reservation.dock
            ).frame
            if FinderPreviewGeometry.fits(frame, on: target.screen) { return }
        }
        guard try !Self.isFullScreen(window) else { return }
        let current = try Self.appKitBounds(window)
        if let reservation, reservation.window != owner { park(reservation) }
        let held = reservation?.window == owner ? reservation : unpark(owner)
        let planned = FinderPreviewGeometry.reserve(
            held, window: owner, current: current, screen: target.screen, width: width)
        let applied = try commit(planned, to: window)
        wakeMotion()
        if applied != current { try sample(target.id, fullScreen: false) }
    }

    func resizePane(placement: FinderPreviewGeometry.Placement, delta: CGFloat) throws -> CGFloat {
        guard let target, let window, let owner = key(target.id) else { throw TrackingError.invalidAttribute }
        let current = try Self.appKitBounds(window)
        let (frame, width) = FinderPreviewGeometry.resize(
            window: current, placement: placement, screen: target.screen, delta: delta)
        guard placement.dock != .inset, try !Self.isFullScreen(window) else { return width }
        let held =
            reservation.flatMap { $0.window == owner ? $0.settled(current) : nil }
            ?? .init(window: owner, original: current, applied: current, dock: placement.dock, screen: target.screen)
        var planned = held.planned(frame, from: current, on: target.screen)
        planned.dock = placement.dock
        let applied = try commit(planned, to: window)
        wakeMotion()
        try sample(target.id, fullScreen: false)
        return placement.frame.width + current.width - applied.width
    }

    private func commit(_ planned: FinderPreviewGeometry.Reservation, to window: AXUIElement) throws -> CGRect {
        guard let primary = NSScreen.screens.first, let frame = planned.pending?.frame else {
            throw TrackingError.invalidAttribute
        }
        return try FinderPreviewGeometry.commit(
            planned, save: { reservation = $0 },
            size: { size in
                var size = size
                guard let value = AXValueCreate(.cgSize, &size) else { throw TrackingError.invalidAttribute }
                try Self.set(window, kAXSizeAttribute, value)
            },
            origin: { origin in
                var position = CGPoint(x: origin.x, y: primary.frame.maxY - origin.y - frame.height)
                guard let value = AXValueCreate(.cgPoint, &position) else { throw TrackingError.invalidAttribute }
                try Self.set(window, kAXPositionAttribute, value)
            },
            report: { try Self.appKitBounds(window) })
    }

    func releasePane() {
        guard let held = reservation ?? target.flatMap({ key($0.id) }).flatMap(unpark) else { return }
        reservation = held
        defer {
            // Unconfirmed restores stay owed.
            if let unreturned = reservation {
                reservation = nil
                park(unreturned)
            }
        }
        guard let window else { return }
        do {
            // Full screen hides the windowed frame.
            guard try !Self.isFullScreen(window) else { return }
            let current = try Self.appKitBounds(window)
            guard let screen = Self.screen(containing: current) else { return }
            reservation = held.next(.releasing(current: current, screen: screen.visibleFrame))
            if let restoring = reservation { _ = try commit(restoring, to: window) }
        } catch {
            logger.error("Could not restore Finder window: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func park(_ reservation: FinderPreviewGeometry.Reservation) {
        parked.removeAll { $0.window == reservation.window }
        parked.append(reservation)
    }

    private func unpark(_ window: FinderPreviewGeometry.Reservation.Window) -> FinderPreviewGeometry.Reservation? {
        guard let index = parked.firstIndex(where: { $0.window == window }) else { return nil }
        return parked.remove(at: index)
    }

    private func key(_ number: CGWindowID) -> FinderPreviewGeometry.Reservation.Window? {
        finder.map { .init(finder: $0.processIdentifier, launched: $0.launchDate, number: number) }
    }

    private func loadReservations(_ finder: NSRunningApplication) {
        guard let saved = UserDefaults.standard.data(forKey: Self.reservationsKey) else { return }
        do {
            // Numbers mean nothing to another Finder run.
            let owned = try JSONDecoder().decode([FinderPreviewGeometry.Reservation].self, from: saved)
                .filter { $0.window.finder == finder.processIdentifier && $0.window.launched == finder.launchDate }
            guard let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else {
                logger.error("Could not list Finder windows")
                parked = owned
                return
            }
            let open = Set(
                windows.filter {
                    ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == finder.processIdentifier
                }
                .compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value })
            parked = owned.filter { open.contains($0.window.number) }
        } catch {
            logger.error("Could not read Finder reservations: \(error.localizedDescription, privacy: .private)")
            parked = []
        }
    }

    private func saveReservations() {
        do {
            let all = parked + (reservation.map { [$0] } ?? [])
            UserDefaults.standard.set(try JSONEncoder().encode(all), forKey: Self.reservationsKey)
        } catch {
            logger.error("Could not save Finder reservations: \(error.localizedDescription, privacy: .private)")
        }
    }

    private static func isFullScreen(_ window: AXUIElement) throws -> Bool {
        try attribute(window, "AXFullScreen") as? Bool == true
    }

    private static func appKitBounds(_ window: AXUIElement) throws -> CGRect {
        guard let primary = NSScreen.screens.first else { throw TrackingError.invalidAttribute }
        return FinderPreviewGeometry.appKitFrame(axFrame: try bounds(window), primaryScreenTop: primary.frame.maxY)
    }

    private static func set(_ window: AXUIElement, _ attribute: String, _ value: AXValue) throws {
        let status = AXUIElementSetAttributeValue(window, attribute as CFString, value)
        guard status == .success else { throw TrackingError.accessibility(status) }
    }

    private func report(_ error: any Error) {
        if case TrackingError.accessibility(.invalidUIElement) = error, window != nil {
            windowClosed()
            return
        }
        if case TrackingError.accessibility(let status) = error {
            if status != lastFailure {
                logger.error("Finder accessibility failed: \(status.rawValue)")
                lastFailure = status
            }
        } else {
            logger.error("Finder window tracking failed: \(error.localizedDescription, privacy: .private)")
        }
        target = nil
        failed?()
    }

    private static func screen(containing frame: CGRect) -> NSScreen? {
        NSScreen.screens.max { overlap($0.frame, frame) < overlap($1.frame, frame) }
    }

    private static func overlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        return intersection.isNull ? 0 : intersection.width * intersection.height
    }

    private static func attribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard status == .success, let value else { throw TrackingError.accessibility(status) }
        return value
    }

    private static func element(_ application: AXUIElement, attribute name: String) throws -> AXUIElement {
        let value = try attribute(application, name)
        guard CFGetTypeID(value) == AXUIElementGetTypeID(), let elements = [value] as? [AXUIElement],
            let element = elements.first
        else { throw TrackingError.invalidAttribute }
        return element
    }

    private static func bounds(_ window: AXUIElement) throws -> CGRect {
        let position = try attribute(window, kAXPositionAttribute)
        let size = try attribute(window, kAXSizeAttribute)
        guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
            let values = [position, size] as? [AXValue], values.count == 2
        else { throw TrackingError.invalidAttribute }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(values[0], .cgPoint, &origin), AXValueGetValue(values[1], .cgSize, &dimensions) else {
            throw TrackingError.invalidAttribute
        }
        return CGRect(origin: origin, size: dimensions)
    }

    private enum TrackingError: Error {
        case finderUnavailable, invalidAttribute
        case accessibility(AXError)
    }
}
