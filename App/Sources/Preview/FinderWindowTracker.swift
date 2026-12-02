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
    private var originalFrame: CGRect?
    private var split: FinderPreviewGeometry.Split?
    var paneDock: FinderPreviewGeometry.Dock { split?.dock ?? .right }

    private var minimized = false
    private var visibilityTimer: Timer?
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
        self.finder = finder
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
        window = nil
        target = nil
        finder = nil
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
        originalFrame = nil
        split = nil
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
                if split != nil { changed?() }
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
        guard let frame,
            let screen = NSScreen.screens.max(by: {
                Self.overlap($0.frame, frame) < Self.overlap($1.frame, frame)
            })
        else { return }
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
            if !overlay, let split, originalFrame != nil, split.finder.size != frame.size,
                try Self.bounds(window).size != split.finder.size
            {
                originalFrame = nil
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
        guard let window, let target, !target.fullScreen else { return }
        if let split {
            guard displayLink == nil else { return }
            let frame = FinderPreviewGeometry.placement(
                window: target.frame, screen: target.screen, width: width, dock: split.dock
            ).frame
            if frame.minX >= target.screen.minX && frame.maxX <= target.screen.maxX { return }
        }
        guard try !Self.isFullScreen(window) else { return }
        let current = try Self.appKitBounds(window)
        let proposed = FinderPreviewGeometry.attach(
            window: current, screen: target.screen, width: width, currentDock: split?.dock)
        if let originalFrame, let split {
            self.originalFrame = split.restoring(originalFrame, current: current) ?? current
        } else {
            originalFrame = current
        }
        split = proposed
        try Self.apply(proposed.finder, to: window, current: current)
        split = .init(finder: try Self.appKitBounds(window), dock: proposed.dock)
        wakeMotion()
        if proposed.finder != current { try sample(target.id, fullScreen: false) }
    }

    func resizePane(placement: FinderPreviewGeometry.Placement, delta: CGFloat) throws -> CGFloat {
        guard let target, let window else { throw TrackingError.invalidAttribute }
        let current = try Self.appKitBounds(window)
        let (finder, width) = FinderPreviewGeometry.resize(
            window: current, placement: placement, screen: target.screen, delta: delta)
        guard placement.dock != .inset, try !Self.isFullScreen(window) else { return width }
        if current.size != split?.finder.size { originalFrame = nil }
        if let split, let originalFrame {
            self.originalFrame = originalFrame.offsetBy(
                dx: current.minX - split.finder.minX, dy: current.minY - split.finder.minY)
        }
        split = .init(finder: finder, dock: placement.dock)
        try Self.apply(finder, to: window, current: current)
        let applied = try Self.appKitBounds(window)
        split = .init(finder: applied, dock: placement.dock)
        wakeMotion()
        try sample(target.id, fullScreen: false)
        return placement.frame.width + current.width - applied.width
    }

    func releasePane() {
        defer {
            split = nil
            originalFrame = nil
        }
        guard let split, let originalFrame, let window else { return }
        do {
            guard try !Self.isFullScreen(window) else { return }
            let current = try Self.appKitBounds(window)
            if let restored = split.restoring(originalFrame, current: current) {
                try Self.apply(restored, to: window, current: current)
            }
        } catch {
            logger.error("Could not restore Finder window: \(error.localizedDescription, privacy: .private)")
        }
    }

    private static func isFullScreen(_ window: AXUIElement) throws -> Bool {
        try attribute(window, "AXFullScreen") as? Bool == true
    }

    private static func appKitBounds(_ window: AXUIElement) throws -> CGRect {
        guard let primary = NSScreen.screens.first else { throw TrackingError.invalidAttribute }
        return FinderPreviewGeometry.appKitFrame(axFrame: try bounds(window), primaryScreenTop: primary.frame.maxY)
    }

    private static func apply(_ frame: CGRect, to window: AXUIElement, current: CGRect) throws {
        guard let primary = NSScreen.screens.first else { throw TrackingError.invalidAttribute }
        var size = frame.size
        var origin = CGPoint(x: frame.minX, y: primary.frame.maxY - frame.maxY)
        if frame.size != current.size {
            guard let value = AXValueCreate(.cgSize, &size) else { throw TrackingError.invalidAttribute }
            let status = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
            guard status == .success else { throw TrackingError.accessibility(status) }
        }
        if frame.origin != current.origin {
            guard let value = AXValueCreate(.cgPoint, &origin) else { throw TrackingError.invalidAttribute }
            let status = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            guard status == .success else { throw TrackingError.accessibility(status) }
        }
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
