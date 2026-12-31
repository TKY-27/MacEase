import AppKit

/// Differs between debug, release and test builds.
struct HostConfiguration: Sendable {
    let urlScheme: String
    let supportDirectory: URL
    /// The test host never shows or activates.
    var interactive = false

    static let current: HostConfiguration = {
        guard let scheme = Bundle.main.object(forInfoDictionaryKey: "MacEaseURLScheme") as? String,
            let folder = Bundle.main.object(forInfoDictionaryKey: "MacEaseSupportFolder") as? String
        else { preconditionFailure("Info.plist lacks the MacEase keys") }
        let support = URL.applicationSupportDirectory.appending(path: folder, directoryHint: .isDirectory)
        return HostConfiguration(
            urlScheme: scheme, supportDirectory: support,
            interactive: isInteractive(Bundle.main.object(forInfoDictionaryKey: "MacEaseInteractive")))
    }()

    /// Only an explicit NO hides the host.
    static func isInteractive(_ value: Any?) -> Bool {
        value as? String != "NO" && value as? Bool != false
    }

    var menuFile: URL { supportDirectory.appending(path: "menu.json") }

    static let willPresentWindow = Notification.Name("MacEaseWillPresentWindow")
    @MainActor private static let presentedWindows = NSHashTable<NSWindow>.weakObjects()
    @MainActor private(set) static var lastInteractivePresentation = -TimeInterval.infinity

    @MainActor
    static func registeredCompanionWindows() -> [NSWindow] {
        presentedWindows.allObjects
    }

    /// Brings the app forward for the user.
    @MainActor
    func activate() {
        guard interactive else { return }
        NSApp.activate()
    }

    /// Test hosts order windows behind the desktop.
    @MainActor
    func present(_ window: NSWindow, activating: Bool = true, followsFinder: Bool = true) {
        if followsFinder { Self.presentedWindows.add(window) } else { Self.presentedWindows.remove(window) }
        if !interactive { window.level = .belowDesktop }
        guard interactive, activating else { return window.orderFrontRegardless() }
        Self.lastInteractivePresentation = ProcessInfo.processInfo.systemUptime
        NotificationCenter.default.post(name: Self.willPresentWindow, object: window)
        let move =
            !window.isOnActiveSpace && !window.styleMask.contains(.fullScreen)
            && window.collectionBehavior.isDisjoint(with: [.moveToActiveSpace, .canJoinAllSpaces])
        if move { window.collectionBehavior.insert(.moveToActiveSpace) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        activate()
        window.makeKeyAndOrderFront(nil)
        if move { Self.finishMove(window, started: Self.lastInteractivePresentation) }
        // Finder may still own activation.
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
            window.orderFrontRegardless()
        }
    }

    @MainActor
    private static func finishMove(_ window: NSWindow, started: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak window] in
            guard let window, window.collectionBehavior.contains(.moveToActiveSpace) else { return }
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            if window.isVisible, !window.isOnActiveSpace, elapsed < 2 {
                return finishMove(window, started: started)
            }
            window.collectionBehavior.remove(.moveToActiveSpace)
            guard window.isVisible, window.isOnActiveSpace, started == lastInteractivePresentation,
                NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder",
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) > elapsed,
                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .rightMouseDown) > elapsed
            else { return }
            window.orderFrontRegardless()
        }
    }
}

extension NSWindow.Level {
    /// Behind the desktop picture.
    static let belowDesktop = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
}
