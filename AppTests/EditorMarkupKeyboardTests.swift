import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    private final class FocusableControl: NSControl {
        override var acceptsFirstResponder: Bool { true }
    }

    func testFocusedControlsKeepPlainKeysFromPlaybackAndMarkupShortcuts() async throws {
        let model = try await videoModel()
        model.category = .markup
        let shortcut = EditorKeyboardShortcuts.ShortcutView(frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        shortcut.model = model
        var saves = 0
        shortcut.save = { saves += 1 }
        let control = FocusableControl(frame: CGRect(x: 10, y: 10, width: 40, height: 20))
        shortcut.addSubview(control)
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = shortcut
        defer { shortcut.stopMonitoring(); window.close() }

        XCTAssertTrue(window.makeFirstResponder(control))
        try sendEditorKey(" ", window: window)
        try sendEditorKey("p", window: window)
        try sendEditorKey("\r", window: window)
        XCTAssertFalse(model.playing, "Space belongs to the focused control")
        XCTAssertEqual(model.markupTool, .select)
        XCTAssertEqual(saves, 0)

        XCTAssertTrue(window.makeFirstResponder(nil))
        model.markupPaletteFocused = true
        try sendEditorKey(" ", window: window)
        try sendEditorKey("e", window: window)
        XCTAssertFalse(model.playing, "Space presses the focused palette button")
        XCTAssertEqual(model.markupTool, .select)

        model.markupPaletteFocused = false
        try sendEditorKey("p", window: window)
        XCTAssertEqual(model.markupTool, .pen)
        try sendEditorKey(" ", window: window)
        XCTAssertTrue(model.playing, "the viewer still plays with Space")
        model.play()
    }

    func testEscapeHidesTheRulerThenReturnsToSelectAndThenDoesNothing() async throws {
        let model = try await photoModel()
        model.category = .markup
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 200, height: 80), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = shortcut
        defer { shortcut.stopMonitoring(); window.close() }
        model.markupTool = .pen
        model.toggleRuler()
        try sendEditorKey("\u{1b}", window: window)
        XCTAssertNil(model.ruler)
        XCTAssertEqual(model.markupTool, .pen)
        try sendEditorKey("\u{1b}", window: window)
        XCTAssertEqual(model.markupTool, .select)
        let settled = model.values
        try sendEditorKey("\u{1b}", window: window)
        XCTAssertEqual(model.markupTool, .select)
        XCTAssertEqual(model.values, settled)
        XCTAssertEqual(model.category, .markup)
    }

    func testAddMenuInsertsAtTheCentreOfTheVisibleImageIncludingRedactions() async throws {
        let model = try await photoModel()
        model.category = .markup
        model.markupVisibleRect = CGRect(x: 0.5, y: 0, width: 0.25, height: 0.25)
        model.insert(.rectangle)
        guard case .shape(.rectangle, let rect, _, _) = model.selectedOverlay?.mark else {
            return XCTFail("no selected rectangle")
        }
        XCTAssertEqual(rect.x + rect.width / 2, 0.625, accuracy: 1e-6)
        XCTAssertEqual(rect.y + rect.height / 2, 0.125, accuracy: 1e-6)
        XCTAssertEqual(rect.width, 0.075, accuracy: 1e-6)
        model.insert(.redaction)
        guard case .redaction(let mask, .mosaic) = model.selectedOverlay?.mark else {
            return XCTFail("no selected redaction")
        }
        XCTAssertEqual(mask.x + mask.width / 2, 0.625, accuracy: 1e-6)
        XCTAssertEqual(mask.y + mask.height / 2, 0.125, accuracy: 1e-6)
        XCTAssertEqual(model.markupTool, .select)
    }
}
