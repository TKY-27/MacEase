import AppKit
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    func testInspectorToggleSurvivesToolChangesAndPhotoMarkupHasNone() async throws {
        let model = try await photoModel()
        model.category = .adjust
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let window = hostedWindow(shortcut, frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        defer { shortcut.stopMonitoring(); window.close() }
        XCTAssertTrue(model.inspectorShown)
        try sendEditorKey("i", modifiers: [.option, .command], window: window)
        XCTAssertFalse(model.inspectorShown)
        model.category = .markup
        XCTAssertFalse(model.inspectorAvailable)
        try sendEditorKey("i", modifiers: [.option, .command], window: window)
        XCTAssertFalse(model.inspectorShown, "photo Markup has no inspector to show")
        model.category = .crop
        XCTAssertTrue(model.inspectorAvailable)
        XCTAssertFalse(model.inspectorShown, "the choice survives switching tools")
        try sendEditorKey("i", modifiers: [.option, .command], window: window)
        XCTAssertTrue(model.inspectorShown)
    }

    func testVideoMarkupKeepsItsInspector() async throws {
        let model = try await videoModel()
        model.category = .markup
        XCTAssertTrue(model.inspectorAvailable)
    }

    func testInspectorAndCompareUseMacOSJapanese() {
        XCTAssertEqual(japanese("Show Inspector (⌥⌘I)"), "インスペクタを表示（⌥⌘I）")
        XCTAssertEqual(japanese("Hide Inspector (⌥⌘I)"), "インスペクタを非表示（⌥⌘I）")
        XCTAssertEqual(japanese("Compare with Original"), "元の画像と比較")
    }
}
