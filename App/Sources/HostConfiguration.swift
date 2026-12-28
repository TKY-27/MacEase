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

    @MainActor private static let presentedWindows = NSHashTable<NSWindow>.weakObjects()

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
    func present(_ window: NSWindow, activating: Bool = true) {
        Self.presentedWindows.add(window)
        if !interactive { window.level = .belowDesktop }
        guard interactive, activating else { return window.orderFrontRegardless() }
        activate()
        window.makeKeyAndOrderFront(nil)
    }
}

extension NSWindow.Level {
    /// Behind the desktop picture.
    static let belowDesktop = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
}
