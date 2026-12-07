import AppKit
import XCTest

extension XCTestCase {
    @MainActor
    func hostedWindow(_ content: NSView, frame: NSRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = content
        return window
    }

    func makeTemporaryFolder() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MacEaseAppTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    /// Path-named domain keeps cfprefsd out of ~/Library/Preferences.
    func makeIsolatedDefaults() throws -> UserDefaults {
        let directory = try makeTemporaryFolder()
        let domain = directory.appending(path: "defaults").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: domain) }
        return defaults
    }
}
