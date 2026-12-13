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
        var slot: FinderPreviewGeometry.PreviewSlot?
        var dragging = false
    }

    private static let motionTail: CFTimeInterval = 0.2
    private static let resizeBorder: CGFloat = 6
    private static let transientErrorThreshold = 4
    private static let offscreenGlitchThreshold = 2

    private let logger = Logger(category: "finder-preview")
    private var application: AXUIElement?
    private var observer: AXObserver?
    private var window: AXUIElement?
    private var finder: NSRunningApplication?
    private var displayLink: CADisplayLink?
    private weak var motionScreen: NSScreen?
    private var motionUntil: CFTimeInterval = 0
    private var mouseMonitor: Any?
    var readsPreview = false {
        didSet {
            guard readsPreview != oldValue else { return }
            previewRead?.cancel()
            previewRead = nil
            missedPreviewRead = false
            target?.slot = nil
            if readsPreview { updatePreview() }
        }
    }
    private var previewRead: Task<Void, Never>?
    private var missedPreviewRead = false
    private var resizingPreview = false
    private var nextSplitterRead: CFTimeInterval = 0
    private var screenObserver: (any NSObjectProtocol)?
    private var minimized = false
    private var visibilityTimer: Timer?
    private var lastFailure: AXError?
    private var consecutiveTransientErrors = 0
    private var offscreenGlitchCount = 0
    private(set) var target: Target?
    var changed: (() -> Void)?
    var focused: (() -> Void)?
    var mouseDownOnFinder: (() -> Void)?
    private var focusPending = false
    var ended: (() -> Void)?
    var failed: (() -> Void)?

    var finderIsFrontmost: Bool { finder?.isActive == true }
    private var isDragging: Bool { displayLink != nil && NSEvent.pressedMouseButtons & 1 != 0 }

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
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.screensChanged() }
        }
        visibilityTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                // Skip AX IPC while dragging Finder.
                guard let self, !self.isDragging else { return }
                self.refresh()
            }
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let target = self.target, target.visible,
                    target.frame.insetBy(dx: -Self.resizeBorder, dy: -Self.resizeBorder).contains(NSEvent.mouseLocation)
                else { return }
                let pane = target.slot?.placement(window: target.frame, screen: target.screen)?.frame
                self.resizingPreview =
                    pane.map {
                        abs($0.minX - NSEvent.mouseLocation.x) <= Self.resizeBorder
                            && $0.minY...$0.maxY ~= NSEvent.mouseLocation.y
                    } ?? false
                self.wakeMotion()
                self.mouseDownOnFinder?()
            }
        }
        try retarget()
        refresh()
    }

    func stop() {
        previewRead?.cancel()
        previewRead = nil
        visibilityTimer?.invalidate()
        visibilityTimer = nil
        displayLink?.invalidate()
        displayLink = nil
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        mouseMonitor = nil
        screenObserver.map(NotificationCenter.default.removeObserver)
        screenObserver = nil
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
        window = nil
        consecutiveTransientErrors = 0
        offscreenGlitchCount = 0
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
            let current = target, current.visible
        {
            wakeMotion()
            do { try sample(current.id) } catch { report(error) }
            return
        }
        refresh()
    }

    // Another Finder window may take focus.
    private func windowClosed() {
        previewRead?.cancel()
        previewRead = nil
        if let observer { removeWindowNotifications(observer) }
        window = nil
        target = nil
        offscreenGlitchCount = 0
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

    private func screensChanged() {
        displayLink?.invalidate()
        displayLink = nil
        motionScreen = nil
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
            let now = CACurrentMediaTime()
            if resizingPreview, now >= nextSplitterRead {
                nextSplitterRead = now + 1.0 / 30
                updatePreview()
            }
            if NSEvent.pressedMouseButtons & 1 == 0 && now >= motionUntil {
                resizingPreview = false
                displayLink?.invalidate()
                displayLink = nil
                updatePreview()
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
        previewRead?.cancel()
        previewRead = nil
        missedPreviewRead = false
        resizingPreview = false
        if let observer { removeWindowNotifications(observer) }
        window = focused
        target = nil
        consecutiveTransientErrors = 0
        offscreenGlitchCount = 0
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
                guard let matched = Self.matchWindowID(bounds: bounds, pid: finder.processIdentifier, in: records)
                else {
                    changed?()
                    return
                }
                id = matched
            }
            minimized = try Self.attribute(window, kAXMinimizedAttribute) as? Bool == true
            try sample(id)
            updatePreview()
            if focusPending {
                focusPending = false
                focused?()
            }
        } catch { report(error) }
    }

    static func matchWindowID(bounds: CGRect, pid: pid_t, in records: [[String: Any]]) -> CGWindowID? {
        let candidates: [(CGWindowID, CGRect)] = records.compactMap { record in
            guard (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                (record[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                let number = record[kCGWindowNumber as String] as? NSNumber,
                let frame = Self.rect(record)
            else { return nil }
            return (number.uint32Value, frame)
        }
        if let exact = candidates.first(where: { _, frame in
            abs(frame.minX - bounds.minX) < 2 && abs(frame.minY - bounds.minY) < 2
                && abs(frame.width - bounds.width) < 2 && abs(frame.height - bounds.height) < 2
        }) {
            return exact.0
        }
        // Tolerate small animation drift on retarget.
        let scored = candidates.compactMap { id, frame -> (CGWindowID, CGFloat)? in
            let delta =
                abs(frame.minX - bounds.minX) + abs(frame.minY - bounds.minY)
                + abs(frame.width - bounds.width) + abs(frame.height - bounds.height)
            return delta < 16 ? (id, delta) : nil
        }
        guard let best = scored.min(by: { $0.1 < $1.1 }),
            !scored.contains(where: { $0.0 != best.0 && $0.1 == best.1 })
        else { return nil }
        return best.0
    }

    private static func rect(_ record: [String: Any]) -> CGRect? {
        guard let bounds = record[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: bounds)
    }

    private func sample(_ id: CGWindowID) throws {
        guard window != nil, let finder, let primary = NSScreen.screens.first else { return }
        guard let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
        else { throw TrackingError.invalidAttribute }
        let record = records.first
        let frame =
            record.flatMap(Self.rect).map {
                FinderPreviewGeometry.appKitFrame(axFrame: $0, primaryScreenTop: primary.frame.maxY)
            } ?? target?.frame
        let screens = NSScreen.screens
        guard let frame,
            let index = FinderPreviewGeometry.display(
                for: frame, among: screens.map(\.frame), current: motionScreen?.frame)
        else { return }
        let screen = screens[index]
        if motionScreen != screen {
            displayLink?.invalidate()
            displayLink = nil
            motionScreen = screen
        }
        let previous = target
        if previous?.frame != frame {
            wakeMotion()
        } else if NSEvent.pressedMouseButtons & 1 != 0, previous?.visible == true {
            wakeMotion()
        }
        let visible = Self.resolveVisible(
            recordPresent: record != nil,
            rawOnscreen: record?[kCGWindowIsOnscreen as String] as? Bool == true,
            hiddenOrMinimized: finder.isHidden || minimized,
            dragging: isDragging,
            previouslyVisible: previous?.visible == true,
            offscreenGlitchCount: &offscreenGlitchCount)
        target = Target(
            id: id, frame: frame, screen: screen.visibleFrame, visible: visible, slot: previous?.slot,
            dragging: isDragging)
        lastFailure = nil
        consecutiveTransientErrors = 0
        if previous != target { changed?() }
    }

    static func resolveVisible(
        recordPresent: Bool, rawOnscreen: Bool, hiddenOrMinimized: Bool, dragging: Bool,
        previouslyVisible: Bool, offscreenGlitchCount: inout Int
    ) -> Bool {
        if hiddenOrMinimized {
            offscreenGlitchCount = 0
            return false
        }
        if rawOnscreen {
            offscreenGlitchCount = 0
            return true
        }
        // Ignore single-frame onscreen glitches during drag.
        if dragging, recordPresent, previouslyVisible, offscreenGlitchCount + 1 < offscreenGlitchThreshold {
            offscreenGlitchCount += 1
            return true
        }
        return false
    }

    static func shouldIgnoreTransientError(
        _ status: AXError, hasTarget: Bool, trusted: Bool, dragging: Bool, consecutiveCount: inout Int
    ) -> Bool {
        guard isTransient(status), hasTarget, trusted else { return false }
        if dragging { return true }
        consecutiveCount += 1
        return consecutiveCount < transientErrorThreshold
    }

    private func report(_ error: any Error) {
        if case TrackingError.accessibility(.invalidUIElement) = error, window != nil {
            windowClosed()
            return
        }
        if case TrackingError.accessibility(let status) = error {
            if Self.shouldIgnoreTransientError(
                status, hasTarget: window != nil, trusted: AXIsProcessTrusted(), dragging: isDragging,
                consecutiveCount: &consecutiveTransientErrors)
            {
                return
            }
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

    private static func isTransient(_ status: AXError) -> Bool {
        switch status {
        case .cannotComplete, .noValue, .attributeUnsupported, .failure: true
        default: false
        }
    }

    private func updatePreview() {
        guard readsPreview, previewRead == nil, !isDragging || resizingPreview, let pid = finder?.processIdentifier,
            let snapshot = target, snapshot.visible, let primary = NSScreen.screens.first
        else { return }
        let top = primary.frame.maxY
        previewRead = Task { [weak self] in
            let slot: FinderPreviewGeometry.PreviewSlot?
            do {
                slot = try await offMain {
                    try Self.previewSlot(pid: pid, frame: snapshot.frame, screenTop: top)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                previewRead = nil
                guard target == snapshot, snapshot.slot != nil, !isDragging, finderIsFrontmost else { return }
                if missedPreviewRead {
                    target?.slot = nil
                    changed?()
                }
                missedPreviewRead = true
                return
            }
            guard let self, !Task.isCancelled else { return }
            previewRead = nil
            guard readsPreview, !isDragging || resizingPreview, target == snapshot else { return }
            missedPreviewRead = false
            guard target?.slot != slot else { return }
            target?.slot = slot
            changed?()
        }
    }

    // AX objects stay on the reading thread.
    nonisolated private static func previewSlot(pid: pid_t, frame: CGRect, screenTop: CGFloat) throws
        -> FinderPreviewGeometry.PreviewSlot?
    {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let window = try element(app, attribute: kAXFocusedWindowAttribute)
        guard try attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole,
            try attribute(window, kAXIdentifierAttribute) as? String == "FinderWindow"
        else { return nil }
        let expected = FinderPreviewGeometry.appKitFrame(axFrame: frame, primaryScreenTop: screenTop)
        let actual = try bounds(window)
        guard abs(actual.minX - expected.minX) < 1, abs(actual.minY - expected.minY) < 1,
            abs(actual.width - expected.width) < 1, abs(actual.height - expected.height) < 1
        else { throw TrackingError.invalidAttribute }
        func children(_ parent: AXUIElement, role: String) throws -> [AXUIElement] {
            let items = try attribute(parent, kAXChildrenAttribute) as? [AXUIElement] ?? []
            return try items.filter { try attribute($0, kAXRoleAttribute) as? String == role }
        }
        let groups = try children(window, role: kAXSplitGroupRole)
        guard groups.count == 1 else { return nil }
        let panes = try children(groups[0], role: kAXScrollAreaRole).filter {
            do { return try attribute($0, kAXIdentifierAttribute) as? String == "previewPaneScrollView" } catch
                TrackingError.accessibility(.attributeUnsupported), TrackingError.accessibility(.noValue)
            {
                return false
            }
        }
        guard panes.count == 1 else { return nil }
        let pane = try bounds(panes[0])
        guard try bounds(window) == actual else { throw TrackingError.invalidAttribute }
        return .init(window: actual, pane: pane)
    }

    nonisolated private static func attribute(_ element: AXUIElement, _ name: String) throws -> CFTypeRef {
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        guard status == .success, let value else { throw TrackingError.accessibility(status) }
        return value
    }

    nonisolated private static func element(_ application: AXUIElement, attribute name: String) throws -> AXUIElement {
        let value = try attribute(application, name)
        guard CFGetTypeID(value) == AXUIElementGetTypeID(), let elements = [value] as? [AXUIElement],
            let element = elements.first
        else { throw TrackingError.invalidAttribute }
        return element
    }

    nonisolated private static func bounds(_ window: AXUIElement) throws -> CGRect {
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
