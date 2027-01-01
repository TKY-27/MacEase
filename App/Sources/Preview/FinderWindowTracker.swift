import AppKit
import ApplicationServices
import Engine
import os

@MainActor
final class FinderWindowTracker: NSObject {
    static let didFocusWindow = Notification.Name("FinderWindowTracker.didFocusWindow")

    struct Target: Equatable {
        let id: CGWindowID
        let frame: CGRect
        let screen: CGRect
        let visible: Bool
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
    private var screenObserver: (any NSObjectProtocol)?
    private var minimized = false
    private var visibilityTimer: Timer?
    private var lastFailure: AXError?
    private var consecutiveTransientErrors = 0
    private var offscreenGlitchCount = 0
    // Retargeting temporarily discards the sampled window.
    private var lastReportedTarget: Target?
    private(set) var target: Target?
    var changed: (() -> Void)?
    var focused: (() -> Void)?
    var selectionChanged: (() -> Void)?
    var mouseDownOnFinder: (() -> Void)?
    private var focusPending = false
    var ended: (() -> Void)?
    var failed: (() -> Void)?

    var finderIsFrontmost: Bool { finder?.isActive == true }
    private var isDragging: Bool { displayLink != nil && NSEvent.pressedMouseButtons & 1 != 0 }

    private static let appNotifications = [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification]
    private static let selectionNotifications = [
        kAXSelectedChildrenChangedNotification, kAXSelectedRowsChangedNotification, kAXSelectedCellsChangedNotification,
    ]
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
        for notification in Self.selectionNotifications {
            do { try observe(application, notification) } catch {
                logger.debug("Selection notification unavailable: \(notification)")
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didTerminateApplicationNotification,
        ] {
            center.addObserver(self, selector: #selector(workspaceChanged(_:)), name: name, object: nil)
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
                if self.finderIsFrontmost && self.target?.visible != true {
                    self.refreshFocus()
                } else {
                    self.refresh()
                }
            }
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let target = self.target, target.visible,
                    target.frame.insetBy(dx: -Self.resizeBorder, dy: -Self.resizeBorder).contains(NSEvent.mouseLocation)
                else { return }
                let point = NSEvent.mouseLocation
                if point.y >= target.frame.maxY - 52
                    || !target.frame.insetBy(dx: Self.resizeBorder, dy: Self.resizeBorder).contains(point)
                {
                    self.wakeMotion()
                }
                self.mouseDownOnFinder?()
            }
        }
        try retarget()
        refresh(initial: true)
    }

    func stop() {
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
                for notification in Self.appNotifications + Self.selectionNotifications {
                    AXObserverRemoveNotification(observer, application, notification as CFString)
                }
            }
            removeWindowNotifications(observer)
        }
        observer = nil
        application = nil
        target = nil
        lastReportedTarget = nil
        finder = nil
        window = nil
        consecutiveTransientErrors = 0
        offscreenGlitchCount = 0
    }

    func frontWindowMatchesTarget() -> Bool {
        guard let application, let window else { return false }
        do {
            let focused = try Self.element(application, attribute: kAXFocusedWindowAttribute)
            guard CFEqual(focused, window) else {
                Task { @MainActor [weak self] in self?.refreshFocus() }
                return false
            }
            return true
        } catch TrackingError.accessibility(.noValue) {
            return false
        } catch {
            report(error)
            return false
        }
    }

    private func received(_ element: AXUIElement, notification: String) {
        if Self.selectionNotifications.contains(notification) {
            if finderIsFrontmost, !isDragging { selectionChanged?() }
            return
        }
        if notification == kAXUIElementDestroyedNotification, let window, CFEqual(element, window) {
            windowClosed()
            return
        }
        if Self.appNotifications.contains(notification) {
            return refreshFocus()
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
        if let observer { removeWindowNotifications(observer) }
        window = nil
        target = nil
        offscreenGlitchCount = 0
        refreshFocus()
    }

    func refreshFocus() {
        focusPending = true
        do { try retarget() } catch { report(error) }
        refresh()
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        guard finder?.isTerminated == false else {
            ended?()
            return
        }
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app != finder
        {
            return
        }
        if finderIsFrontmost { return refreshFocus() }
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
            if NSEvent.pressedMouseButtons & 1 == 0 && CACurrentMediaTime() >= motionUntil {
                displayLink?.invalidate()
                displayLink = nil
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

    private func refresh(initial: Bool = false) {
        guard let finder else { return }
        if finder.isTerminated {
            ended?()
            return
        }
        guard let window else { return updateTarget(nil, initial: initial) }
        do {
            let id: CGWindowID
            if let target {
                id = target.id
            } else {
                let bounds = try Self.bounds(window)
                guard let records = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
                else { throw TrackingError.invalidAttribute }
                guard let matched = Self.matchWindowID(bounds: bounds, pid: finder.processIdentifier, in: records)
                else { return updateTarget(nil, initial: initial) }
                id = matched
            }
            minimized = try Self.attribute(window, kAXMinimizedAttribute) as? Bool == true
            try sample(id)
            if focusPending {
                focusPending = false
                if finderIsFrontmost, target?.visible == true {
                    NotificationCenter.default.post(name: Self.didFocusWindow, object: self)
                }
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

    nonisolated private static func rect(_ record: [String: Any]) -> CGRect? {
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
        }
        let visible = Self.resolveVisible(
            recordPresent: record != nil,
            rawOnscreen: record?[kCGWindowIsOnscreen as String] as? Bool == true,
            hiddenOrMinimized: finder.isHidden || minimized,
            dragging: isDragging,
            previouslyVisible: previous?.visible == true,
            offscreenGlitchCount: &offscreenGlitchCount)
        lastFailure = nil
        consecutiveTransientErrors = 0
        updateTarget(Target(id: id, frame: frame, screen: screen.visibleFrame, visible: visible, dragging: isDragging))
    }

    func updateTarget(_ next: Target?, initial: Bool = false) {
        target = next
        guard initial || lastReportedTarget != next else { return }
        lastReportedTarget = next
        changed?()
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
        lastReportedTarget = nil
        failed?()
    }

    private static func isTransient(_ status: AXError) -> Bool {
        switch status {
        case .cannotComplete, .noValue, .attributeUnsupported, .failure: true
        default: false
        }
    }

    enum FileHit: Sendable, Equatable {
        case file(URL)
        case selected
        case background
    }

    struct GestureHit: Sendable {
        let item: FileHit
        var desktopSelection: FinderSelectionReader.Selection?
    }

    nonisolated static func fileHit(at point: CGPoint, pid: pid_t) -> GestureHit? {
        let finder = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(finder, 0.1)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(finder, Float(point.x), Float(point.y), &hit) == .success,
            let hit, let window = try? element(hit, attribute: kAXWindowAttribute)
        else { return nil }
        if (try? attribute(window, kAXSubroleAttribute) as? String) == "AXDesktop" {
            return desktopHit(hit, window: window, at: point, pid: pid)
        }
        guard let focused = try? element(finder, attribute: kAXFocusedWindowAttribute), CFEqual(window, focused)
        else { return nil }
        var current = hit
        var target: FileHit?
        for _ in 0..<10 {
            guard let role = try? attribute(current, kAXRoleAttribute) as? String else { return nil }
            switch role {
            case kAXToolbarRole, kAXWindowRole, kAXButtonRole, kAXMenuRole: return nil
            case kAXScrollAreaRole:
                if let target { return GestureHit(item: target) }
                return isFolderBackground(hit) ? GestureHit(item: .background) : nil
            case kAXOutlineRole, kAXListRole, kAXTableRole, kAXBrowserRole:
                if (try? attribute(current, kAXSubroleAttribute) as? String) == "AXSourceList" { return nil }
            default:
                if case .file = target { break }
                if let url = fileURL(current) {
                    target = .file(url)
                } else if target == nil, (try? attribute(current, kAXSelectedAttribute) as? Bool) == true {
                    target = .selected
                }
            }
            guard let parent = try? element(current, attribute: kAXParentAttribute) else { return nil }
            current = parent
        }
        return nil
    }

    nonisolated private static func fileURL(_ item: AXUIElement) -> URL? {
        if let url = try? attribute(item, kAXURLAttribute) as? URL, url.isFileURL,
            url.host == nil || url.host == "" || url.host == "localhost"
        {
            return url
        }
        guard let path = try? attribute(item, kAXFilenameAttribute) as? String, path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }

    nonisolated private static func isFolderBackground(_ hit: AXUIElement) -> Bool {
        // Unidentified rows are never empty space.
        var view = hit
        if (try? attribute(hit, kAXRoleAttribute) as? String) == kAXScrollAreaRole {
            guard let contents = try? attribute(hit, kAXContentsAttribute) as? [AXUIElement], contents.count == 1
            else { return false }
            view = contents[0]
        } else if (try? attribute(hit, kAXSubroleAttribute) as? String) == "AXSectionList" {
            guard let parent = try? element(hit, attribute: kAXParentAttribute) else { return false }
            view = parent
        }
        guard let role = try? attribute(view, kAXRoleAttribute) as? String,
            let identifier = try? attribute(view, kAXIdentifierAttribute) as? String
        else { return false }
        return (role == kAXListRole && identifier == "IconView")
            || ((role == kAXOutlineRole || role == kAXTableRole) && identifier == "ListView")
    }

    nonisolated private static func desktopHit(
        _ hit: AXUIElement, window: AXUIElement, at point: CGPoint, pid: pid_t
    ) -> GestureHit? {
        let group: AXUIElement
        let item: FileHit
        switch try? attribute(hit, kAXRoleAttribute) as? String {
        case kAXImageRole:
            guard let parent = try? element(hit, attribute: kAXParentAttribute), let url = fileURL(hit) else {
                return nil
            }
            group = parent
            item = .file(url)
        case kAXGroupRole:
            group = hit
            item = .background
        default: return nil
        }
        guard (try? attribute(group, kAXSubroleAttribute) as? String) == "AXDesktop",
            let parent = try? element(group, attribute: kAXParentAttribute), CFEqual(parent, window),
            let selected = try? attribute(group, kAXSelectedChildrenAttribute) as? [AXUIElement],
            FinderSelectionReader.automationPermission(asking: false) == noErr
        else { return nil }
        let urls = selected.compactMap(fileURL)
        guard urls.count == selected.count, let frame = try? bounds(window), frame.contains(point),
            let records = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]],
            let selection = desktopSelection(urls, bounds: frame, pid: pid, in: records)
        else { return nil }
        return GestureHit(item: item, desktopSelection: selection)
    }

    // AXDesktop lacks a window number.
    nonisolated static func desktopSelection(
        _ urls: [URL], bounds: CGRect, pid: pid_t, in records: [[String: Any]]
    ) -> FinderSelectionReader.Selection? {
        let layer = CGWindowLevelForKey(.desktopIconWindow)
        let matches = records.filter {
            $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int32 == layer
                && rect($0) == bounds
        }
        guard matches.count == 1, let id = matches[0][kCGWindowNumber as String] as? CGWindowID, id != kCGNullWindowID
        else { return nil }
        return .init(windowID: id, urls: urls, folder: .desktopDirectory, view: .icon)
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
