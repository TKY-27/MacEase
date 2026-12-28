import AppKit
import SwiftUI
import XCTest

struct TestResponders: NSViewRepresentable {
    let views: [NSView]

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        for view in views { container.addSubview(view) }
        return container
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

extension XCTestCase {
    @MainActor
    func hostedWindow(_ content: NSView, frame: NSRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Avoid synchronous spelling checks during focus changes.
        (window.fieldEditor(true, for: nil) as? NSTextView)?.enabledTextCheckingTypes = 0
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

@MainActor
enum HostedControl {
    static func press(_ title: String, in host: NSView) async throws {
        var visited: Set<ObjectIdentifier> = []
        func control(_ node: AnyObject) -> AnyObject? {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
            if let button = node as? NSButton, button.title == title { return button }
            if let view = node as? NSView {
                for child in view.subviews {
                    if let found = control(child) { return found }
                }
            }
            if node.accessibilityLabel?() == title || node.accessibilityTitle?() == title {
                if node.accessibilityPerformPress != nil { return node }
            }
            for child in node.accessibilityChildren?() ?? [] {
                if let found = control(child as AnyObject) { return found }
            }
            return nil
        }
        var target: AnyObject?
        let ready = try await PreviewFixtures.waitUntil {
            visited.removeAll()
            host.layoutSubtreeIfNeeded()
            target = control(host)
            return target != nil
        }
        guard ready, let selected = target else { throw Failure.missing(title) }
        if let button = selected as? NSButton {
            button.performClick(nil)
        } else {
            guard selected.accessibilityPerformPress?() == true else { throw Failure.inactive(title) }
        }
        await Task.yield()
    }

    private enum Failure: Error { case missing(String), inactive(String) }
}
