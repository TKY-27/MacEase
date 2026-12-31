import AppKit
import ApplicationServices

@MainActor
final class FinderContextClickMonitor: NSObject {
    static let tapOptions = CGEventTapOptions.listenOnly
    nonisolated static let clickInterval: TimeInterval = 0.6

    struct Click: Sendable {
        let point: CGPoint
        let timestamp: TimeInterval
        let windowNumber: Int64
        let targetPID: Int64
        let contextClick: Bool
        let replayed: Bool

        init(_ event: CGEvent, appKitWindowNumber: Int = 0) {
            replayed = event.getIntegerValueField(.eventSourceUserData) == FinderMenuGestures.replayTag
            contextClick =
                event.type == .rightMouseDown || (event.type == .leftMouseDown && event.flags.contains(.maskControl))
            point = event.location
            timestamp = Double(event.timestamp) / 1_000_000_000
            let number = event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent)
            windowNumber = number != 0 ? number : Int64(appKitWindowNumber)
            targetPID = event.getIntegerValueField(.eventTargetUnixProcessID)
        }

        @MainActor
        init?(_ event: NSEvent) {
            if let click = event.cgEvent {
                self = Click(click, appKitWindowNumber: event.windowNumber)
                return
            }
            guard let primary = NSScreen.screens.first else { return nil }
            replayed = false
            contextClick = FinderContextClickMonitor.shouldFocus(
                event.type, control: event.modifierFlags.contains(.control), panelIsKey: false)
            let location = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            point = CGPoint(x: location.x - primary.frame.minX, y: primary.frame.maxY - location.y)
            timestamp = event.timestamp
            windowNumber = Int64(event.windowNumber)
            targetPID = 0
        }

        func canFocus(at uptime: TimeInterval) -> Bool {
            (0...0.5).contains(uptime - timestamp)
        }

        func targetWindow(finderPID: pid_t, uptime: TimeInterval, hitTest: ((CGPoint) -> Int)? = nil) -> CGWindowID? {
            guard targetPID == 0 || targetPID == finderPID else { return nil }
            if !canFocus(at: uptime) {
                guard !contextClick, windowNumber > 0, finderPID > 0, targetPID == finderPID,
                    (0...FinderContextClickMonitor.clickInterval).contains(uptime - timestamp)
                else { return nil }
            }
            if windowNumber != 0 { return CGWindowID(exactly: windowNumber) }
            guard finderPID > 0, targetPID == finderPID, let number = hitTest?(point), number > 0 else { return nil }
            return CGWindowID(exactly: number)
        }
    }

    private static let bundleID = "com.apple.finder"
    private var finder: NSRunningApplication?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var tap: CFMachPort?
    private var lastClick: Click?
    var gestures: FinderMenuGestures? {
        didSet {
            oldValue?.stop()
            if let finder { gestures?.start(finder) }
        }
    }
    var onSuppressCompanionSurface: (@MainActor (TimeInterval) -> Void)?
    var onDirectLeftClickFinderWindow: (@MainActor (CGWindowID, TimeInterval) -> Void)?

    isolated deinit { stop() }

    func start() {
        guard globalMonitor == nil, localMonitor == nil else { return }
        let clicks: NSEvent.EventTypeMask = [.rightMouseDown, .leftMouseDown]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated { self?.received(event) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            MainActor.assumeIsolated { self?.received(event) }
            return event
        }
        for name in [
            NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification, NSWorkspace.didActivateApplicationNotification,
        ] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(finderChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(refresh(_:)), name: NSApplication.didBecomeActiveNotification, object: nil)
        refresh()
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        removeTap()
        finder = nil
        lastClick = nil
    }

    @objc private func finderChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            app.bundleIdentifier == Self.bundleID
        else { return }
        if notification.name == NSWorkspace.didDeactivateApplicationNotification {
            gestures?.cancel()
            return
        }
        refresh()
    }

    @objc private func refresh(_: Notification? = nil) {
        let current = NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).first {
            !$0.isTerminated
        }
        if current?.processIdentifier != finder?.processIdentifier {
            removeTap()
            lastClick = nil
        }
        finder = current
        guard let current, AXIsProcessTrusted() else { return removeTap() }
        gestures?.start(current)
        guard tap == nil else { return }
        let mask =
            (CGEventMask(1) << CGEventType.rightMouseDown.rawValue)
            | (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
        guard
            let port = CGEvent.tapCreateForPid(
                pid: current.processIdentifier, place: .headInsertEventTap, options: Self.tapOptions,
                eventsOfInterest: mask,
                callback: { _, type, event, context in
                    guard let context else { return Unmanaged.passUnretained(event) }
                    let monitor = Unmanaged<FinderContextClickMonitor>.fromOpaque(context).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        MainActor.assumeIsolated {
                            if let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }
                        }
                    } else if type == .rightMouseDown || type == .leftMouseDown {
                        let click = Click(event)
                        MainActor.assumeIsolated { monitor.receivedTap(click) }
                    }
                    return Unmanaged.passUnretained(event)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque()),
            let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        else { return }
        tap = port
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    private func removeTap() {
        gestures?.stop()
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
    }

    static func shouldFocus(_ type: NSEvent.EventType, control: Bool, panelIsKey: Bool) -> Bool {
        type == .rightMouseDown || (type == .leftMouseDown && (control || panelIsKey))
    }

    static func screenPoint(_ quartz: CGPoint, primary: CGRect) -> CGPoint {
        CGPoint(x: primary.minX + quartz.x, y: primary.maxY - quartz.y)
    }

    static func isFinderWindow(_ record: [String: Any], finderPID: pid_t) -> Bool {
        (record[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == finderPID
            && (record[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
    }

    private var keyPanel: NSPanel? {
        guard let panel = NSApp.keyWindow as? NSPanel, panel.isKeyWindow,
            panel.styleMask.contains(.nonactivatingPanel)
        else { return nil }
        return panel
    }

    func receivedTap(_ click: Click) {
        guard !click.replayed, click.timestamp >= HostConfiguration.lastInteractivePresentation else { return }
        // Suppress before Finder's activation notification arrives.
        if click.contextClick { onSuppressCompanionSurface?(click.timestamp) }
        Task { @MainActor [weak self] in self?.focusFinder(click) }
    }

    private func received(_ event: NSEvent) {
        guard let click = Click(event), !click.replayed,
            click.timestamp >= HostConfiguration.lastInteractivePresentation
        else { return }
        if click.contextClick, let finder, click.targetPID == finder.processIdentifier {
            onSuppressCompanionSurface?(click.timestamp)
        }
        focusFinder(click) { point in
            guard let primary = NSScreen.screens.first else { return 0 }
            let location = Self.screenPoint(point, primary: primary.frame)
            return NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        }
    }

    private func focusFinder(_ click: Click, hitTest: ((CGPoint) -> Int)? = nil) {
        guard !click.replayed, click.timestamp >= HostConfiguration.lastInteractivePresentation, let finder,
            !finder.isTerminated,
            lastClick?.timestamp != click.timestamp || lastClick?.point != click.point,
            let windowID = click.targetWindow(
                finderPID: finder.processIdentifier, uptime: ProcessInfo.processInfo.systemUptime, hitTest: hitTest),
            let windows = CGWindowListCopyWindowInfo(.optionIncludingWindow, windowID) as? [[String: Any]],
            let record = windows.first
        else { return }
        focusFinder(
            click, windowID: windowID, record: record, finderPID: finder.processIdentifier,
            panelIsKey: keyPanel != nil, uptime: ProcessInfo.processInfo.systemUptime
        ) { self.activate(finder) }
    }

    func focusFinder(
        _ click: Click, windowID: CGWindowID, record: [String: Any], finderPID: pid_t, panelIsKey: Bool,
        uptime: TimeInterval, activate: () -> Bool
    ) {
        guard Self.isFinderWindow(record, finderPID: finderPID) else { return }
        if click.contextClick {
            onSuppressCompanionSurface?(click.timestamp)
        } else {
            onDirectLeftClickFinderWindow?(windowID, click.timestamp)
        }
        if click.canFocus(at: uptime), click.contextClick || panelIsKey {
            guard activate() else { return }
        }
        lastClick = click
    }

    private func activate(_ finder: NSRunningApplication) -> Bool {
        if finder.isActive {
            if let preview = keyPanel as? FinderPreviewPanel {
                preview.yieldKeyboardFocus()
            } else if let keyPanel {
                keyPanel.makeFirstResponder(nil)
                finder.activate()
            }
        } else {
            if NSApp.isActive { NSApp.yieldActivation(to: finder) }
            return finder.activate()
        }
        return true
    }
}
