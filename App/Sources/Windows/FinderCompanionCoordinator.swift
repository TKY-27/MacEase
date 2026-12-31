import AppKit

@MainActor
final class FinderCompanionCoordinator: NSObject {
    enum Application {
        case finder, macEase, other

        init(_ app: NSRunningApplication?) {
            if app?.bundleIdentifier == "com.apple.finder" {
                self = .finder
            } else if app?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
                self = .macEase
            } else {
                self = .other
            }
        }
    }

    @MainActor
    struct Environment {
        private static func onScreenWindows() -> [[String: Any]] {
            CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        }

        var windows: () -> [NSWindow] = { HostConfiguration.registeredCompanionWindows() }
        var windowNumbers: () -> [Int] = { NSWindow.windowNumbers(options: .allSpaces)?.map(\.intValue) ?? [] }
        var finderWindowIDs: () -> [CGWindowID] = {
            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
            else { return [] }
            return Self.onScreenWindows().compactMap { record in
                guard FinderContextClickMonitor.isFinderWindow(record, finderPID: finder.processIdentifier),
                    let alpha = record[kCGWindowAlpha as String] as? NSNumber, alpha.doubleValue > 0,
                    let bounds = record[kCGWindowBounds as String] as? [String: Any],
                    let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                    frame.width > 80, frame.height > 80
                else { return nil }
                return (record[kCGWindowNumber as String] as? NSNumber)?.uint32Value
            }
        }
        var onScreenWindowIDs: () -> [CGWindowID] = {
            Self.onScreenWindows().compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
        }
        var isFinderFrontmost: () -> Bool = { Application(NSWorkspace.shared.frontmostApplication) == .finder }
        var isHidden: () -> Bool = { NSApp.isHidden }
        var isOnActiveSpace: (NSWindow) -> Bool = { $0.isOnActiveSpace }
        var order: (NSWindow, NSWindow.OrderingMode, CGWindowID?) -> Void = { window, mode, anchor in
            if let anchor {
                window.order(mode, relativeTo: Int(anchor))
            } else {
                window.orderFrontRegardless()
            }
        }
        var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, action in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { action() }
        }
    }

    private struct Placement {
        let id = UUID()
        let time: TimeInterval
        let mode: NSWindow.OrderingMode
        let anchor: CGWindowID?
        var clickedAt: TimeInterval?
        let windows: Set<ObjectIdentifier>
    }

    private let configuration: HostConfiguration
    private let environment: Environment
    private var activeApplication: Application? {
        didSet {
            guard oldValue != activeApplication else { return }
            finderActivation = activeApplication == .finder ? (environment.uptime(), oldValue == .macEase) : nil
            guard configuration.interactive else { return }
            pollingTimer?.invalidate()
            pollingTimer = nil
            guard activeApplication == .finder else { return }
            let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pollActiveFinderWindows() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pollingTimer = timer
        }
    }
    private var pollingTimer: Timer?
    private var finderActivation: (time: TimeInterval, fromMacEase: Bool)?
    private var pendingActivation: UUID?
    private var directClick: (id: CGWindowID, timestamp: TimeInterval)?
    private var suppressUntil = -TimeInterval.infinity
    private var knownActiveSpaceFinderWindowIDs: [CGWindowID] = []
    private var focusedWindowID: CGWindowID?
    private var placement: Placement?
    private var activationPlacement: Placement?
    private var migrations: [NSWindow: Bool] = [:]

    init(configuration: HostConfiguration = .current, environment: Environment = Environment()) {
        self.configuration = configuration
        self.environment = environment
    }

    isolated deinit { stop() }

    func start() {
        guard configuration.interactive, activeApplication == nil else { return }
        activeApplication = Application(NSWorkspace.shared.frontmostApplication)
        if activeApplication == .finder {
            let ids = environment.finderWindowIDs()
            knownActiveSpaceFinderWindowIDs = ids
            focusedWindowID = ids.first
        }
        for name in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didDeactivateApplicationNotification,
        ] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(workspaceChanged(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(trackerFocused(_:)), name: FinderWindowTracker.didFocusWindow, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowRequested(_:)), name: HostConfiguration.willPresentWindow, object: nil)
    }

    @objc func windowRequested(_ notification: Notification) {
        pendingActivation = nil
        directClick = nil
        cancelPlacement()
    }

    func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        activeApplication = nil
        pendingActivation = nil
        directClick = nil
        suppressUntil = -.infinity
        knownActiveSpaceFinderWindowIDs.removeAll()
        focusedWindowID = nil
        cancelPlacement()
    }

    func suppressCompanionSurface(_ timestamp: TimeInterval) {
        guard isRecent(timestamp) else { return }
        suppressUntil = max(suppressUntil, timestamp + FinderContextClickMonitor.clickInterval)
        directClick = nil
        guard let windows = recentlySurfaced(timestamp), let front = environment.finderWindowIDs().first else {
            if placement?.mode == .above { cancelPlacement() }
            return
        }
        focusedWindowID = front
        surface(.below, relativeTo: front, restoring: windows)
    }

    func directLeftClickFinderWindow(_ windowID: CGWindowID, _ timestamp: TimeInterval) {
        guard isRecent(timestamp) else { return }
        if activeApplication == .finder, pendingActivation == nil {
            guard let activation = finderActivation, timestamp <= activation.time else {
                activationPlacement = nil
                // A repair can outlive the click.
                if focusedWindowID == windowID, let windows = recentlySurfaced(timestamp, orMigrating: true),
                    environment.finderWindowIDs().first == windowID
                {
                    return surface(.below, relativeTo: windowID, restoring: windows, clickedAt: timestamp)
                }
                if focusedWindowID != windowID {
                    let ids = environment.finderWindowIDs()
                    guard ids.contains(windowID) else { return }
                    knownActiveSpaceFinderWindowIDs = ids
                    focusedWindowID = windowID
                    return surface(.below, relativeTo: windowID, clickedAt: timestamp)
                }
                if placement?.anchor == windowID, placement?.mode == .below {
                    placement?.clickedAt = timestamp
                }
                return
            }
            guard activation.fromMacEase, let windows = recentlySurfaced(timestamp),
                environment.finderWindowIDs().contains(windowID)
            else { return }
            focusedWindowID = windowID
            return surface(.below, relativeTo: windowID, restoring: windows, clickedAt: timestamp)
        }
        directClick = (windowID, timestamp)
    }

    private func isRecent(_ timestamp: TimeInterval) -> Bool {
        (0...FinderContextClickMonitor.clickInterval).contains(environment.uptime() - timestamp)
    }

    private func recentlySurfaced(_ timestamp: TimeInterval, orMigrating: Bool = false) -> Set<ObjectIdentifier>? {
        guard let placement, placement.mode == .above,
            (orMigrating && !migrations.isEmpty)
                || abs(placement.time - timestamp) <= FinderContextClickMonitor.clickInterval
        else { return nil }
        return placement.windows
    }

    @objc private func workspaceChanged(_ notification: Notification) {
        if notification.name == NSWorkspace.activeSpaceDidChangeNotification {
            return revealIfFinderFrontmost()
        }
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
            return
        }
        if notification.name == NSWorkspace.didActivateApplicationNotification {
            applicationActivated(Application(app))
        } else if Application(app) == .finder {
            if notification.name == NSWorkspace.didDeactivateApplicationNotification {
                if activeApplication == .finder { applicationActivated(.other) }
            } else {
                revealIfFinderFrontmost()
            }
        }
    }

    func revealIfFinderFrontmost() {
        guard environment.isFinderFrontmost(), pendingActivation == nil else { return }
        if activeApplication == .macEase { return applicationActivated(.finder) }
        activeApplication = .finder
        finderRevealed()
    }

    @objc private func trackerFocused(_ notification: Notification) {
        guard let tracker = notification.object as? FinderWindowTracker else { return }
        guard let id = tracker.target?.id else { return pollActiveFinderWindows() }
        if activeApplication != .finder, environment.isFinderFrontmost() {
            return applicationActivated(.finder)
        }
        finderWindowFocused(id)
    }

    func applicationActivated(_ application: Application) {
        if application == .finder, activeApplication == .finder { return }
        activeApplication = application
        pendingActivation = nil
        cancelPlacement()
        guard application == .finder else {
            directClick = nil
            suppressUntil = -.infinity
            return
        }
        // Passive clicks may follow activation.
        let token = UUID()
        pendingActivation = token
        environment.schedule(0.02) { [weak self] in
            guard let self, self.pendingActivation == token else { return }
            self.finderRevealed()
        }
    }

    func finderRevealed() {
        pendingActivation = nil
        let ids = environment.finderWindowIDs()
        let previous = knownActiveSpaceFinderWindowIDs
        knownActiveSpaceFinderWindowIDs = ids
        // Space notifications can trail the click.
        if let placement, let clickedAt = placement.clickedAt, isRecent(clickedAt), let anchor = placement.anchor,
            ids.first == anchor || (ids == previous && ids.contains(anchor))
        {
            return
        }
        let click = directClick
        directClick = nil
        if let activation = finderActivation, let click, isRecent(click.timestamp),
            activation.fromMacEase || click.timestamp > activation.time,
            knownActiveSpaceFinderWindowIDs.contains(click.id)
        {
            focusedWindowID = click.id
            surface(.below, relativeTo: click.id, clickedAt: click.timestamp)
        } else {
            focusedWindowID = ids.first
            surface(.above, relativeTo: ids.first)
            activationPlacement = placement
        }
    }

    func finderWindowFocused(_ windowID: CGWindowID) {
        guard activeApplication == .finder, pendingActivation == nil, focusedWindowID != windowID else { return }
        let ids = environment.finderWindowIDs()
        guard ids.first == windowID else { return }
        updateFocus(windowID, in: ids)
    }

    func pollActiveFinderWindows() {
        guard activeApplication == .finder, pendingActivation == nil else { return }
        guard environment.isFinderFrontmost() else { return applicationActivated(.other) }
        guard !environment.isHidden(), environment.windows().contains(where: { eligible($0) }) else { return }
        let ids = environment.finderWindowIDs()
        updateFocus(ids.first, in: ids)
        guard let activationPlacement, let placement, environment.uptime() - activationPlacement.time >= 0.1 else {
            return
        }
        self.activationPlacement = nil
        guard migrations.isEmpty, environment.uptime() - activationPlacement.time < 0.5, let anchor = placement.anchor
        else {
            return
        }
        let stack = environment.onScreenWindowIDs()
        guard let index = stack.firstIndex(of: anchor) else { return }
        let behind = stack[(index + 1)...]
        if environment.windows().contains(where: {
            placement.windows.contains(ObjectIdentifier($0)) && eligible($0)
                && behind.contains(CGWindowID(clamping: $0.windowNumber))
        }) {
            surface(.above, relativeTo: anchor, restoring: placement.windows)
        }
    }

    private func updateFocus(_ windowID: CGWindowID?, in ids: [CGWindowID]) {
        let previous = knownActiveSpaceFinderWindowIDs
        knownActiveSpaceFinderWindowIDs = ids
        guard focusedWindowID != windowID else { return }
        // Window order can lag the click.
        if ids == previous, let focusedWindowID, ids.contains(focusedWindowID),
            let clickedAt = placement?.clickedAt, isRecent(clickedAt)
        {
            return
        }
        focusedWindowID = windowID
        guard let windowID else { return cancelPlacement() }
        let activation = activationPlacement
        // Only the first change follows activation.
        let returning = activation.map { $0.id == placement?.id && environment.uptime() - $0.time < 0.5 } == true
        surface(returning || !previous.contains(windowID) ? .above : .below, relativeTo: windowID)
        // Keep the original activation deadline.
        if returning, placement != nil { activationPlacement = activation }
    }

    private func eligible(_ window: NSWindow) -> Bool {
        window.isVisible && !window.isMiniaturized && window.parent == nil && window.sheetParent == nil
            && !(window is FinderPreviewPanel) && !(window is FinderStorageBarPanel) && !(window is NSSavePanel)
            && !window.styleMask.contains(.fullScreen) && !window.collectionBehavior.contains(.transient)
            && (window.level == .normal || window.level == .belowDesktop)
    }

    private func cancelPlacement() {
        activationPlacement = nil
        placement = nil
        for (window, addedFlag) in migrations where addedFlag { window.collectionBehavior.remove(.moveToActiveSpace) }
        migrations.removeAll()
    }

    private func surface(
        _ mode: NSWindow.OrderingMode, relativeTo anchor: CGWindowID?, restoring previous: Set<ObjectIdentifier>? = nil,
        clickedAt: TimeInterval? = nil
    ) {
        cancelPlacement()
        guard previous != nil || environment.uptime() > suppressUntil, !environment.isHidden() else { return }
        var windows = environment.windows().filter { window in
            eligible(window) && (previous?.contains(ObjectIdentifier(window)) ?? true)
        }
        guard !windows.isEmpty else { return }
        let stack = environment.windowNumbers()
        windows.sort {
            (stack.firstIndex(of: $0.windowNumber) ?? stack.endIndex)
                < (stack.firstIndex(of: $1.windowNumber) ?? stack.endIndex)
        }
        if mode == .below || anchor == nil { windows.reverse() }
        let order = Placement(
            time: environment.uptime(), mode: mode, anchor: anchor, clickedAt: clickedAt,
            windows: Set(windows.map(ObjectIdentifier.init)))
        placement = order
        for window in windows {
            if !environment.isOnActiveSpace(window), !window.collectionBehavior.contains(.canJoinAllSpaces) {
                let needsFlag = !window.collectionBehavior.contains(.moveToActiveSpace)
                migrations[window] = needsFlag
                if needsFlag { window.collectionBehavior.insert(.moveToActiveSpace) }
            }
            environment.order(window, mode, anchor)
        }
        let verify = mode == .above && anchor != nil
        if verify || !migrations.isEmpty { followUp(order, windows: windows, verify: verify) }
    }

    private func followUp(_ order: Placement, windows: [NSWindow], verify: Bool) {
        environment.schedule(0.04) { [weak self] in
            guard let self, placement?.id == order.id else { return }
            lazy var stack = environment.onScreenWindowIDs()
            lazy var anchorIndex = order.anchor.flatMap { stack.firstIndex(of: $0) }
            for (index, window) in windows.enumerated() {
                let arrived = environment.isOnActiveSpace(window)
                if let addedFlag = migrations[window] {
                    guard arrived || !window.isVisible || environment.uptime() - order.time >= 2 else { continue }
                    if addedFlag { window.collectionBehavior.remove(.moveToActiveSpace) }
                    migrations[window] = nil
                    if arrived, let anchor = order.anchor, !environment.finderWindowIDs().contains(anchor) { continue }
                } else {
                    guard verify, let anchorIndex,
                        stack[(anchorIndex + 1)...].contains(CGWindowID(clamping: window.windowNumber))
                    else { continue }
                }
                guard arrived, eligible(window), !environment.isHidden() else { continue }
                // Later siblings may have arrived first.
                let sibling = windows[(index + 1)...].first { candidate in
                    guard migrations[candidate] == nil, eligible(candidate), environment.isOnActiveSpace(candidate),
                        let position = stack.firstIndex(of: CGWindowID(clamping: candidate.windowNumber))
                    else { return false }
                    guard let anchorIndex else { return order.anchor == nil }
                    return order.mode == .above ? position < anchorIndex : position > anchorIndex
                }
                if let sibling, let id = CGWindowID(exactly: sibling.windowNumber) {
                    environment.order(window, order.anchor == nil ? .below : order.mode, id)
                } else {
                    environment.order(window, order.mode, order.anchor)
                }
            }
            if !migrations.isEmpty { followUp(order, windows: windows, verify: false) }
        }
    }
}
