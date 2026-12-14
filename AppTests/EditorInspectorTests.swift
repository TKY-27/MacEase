import AppKit
import SwiftUI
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

extension MediaEditorModelTests {
    func testLeavingPhotoMarkupBringsTheInspectorBack() async throws {
        let model = try await photoModel()
        model.category = .adjust
        let view = NSHostingView(
            rootView: MediaEditorView(
                model: model, close: {}, save: { _, _ in Task { nil } }, runFrame: { _, _ in Task { nil } },
                progress: { _ in nil }, cancelSave: { _ in }))
        let window = hostedWindow(view, frame: CGRect(x: 0, y: 0, width: 1100, height: 700))
        window.level = .belowDesktop
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let active = view.rootView.inspectorBinding
        model.category = .markup
        let unavailable = view.rootView.inspectorBinding
        XCTAssertFalse(unavailable.wrappedValue)
        active.wrappedValue = false
        XCTAssertTrue(model.inspectorShown)
        try await Task.sleep(for: .milliseconds(600))
        model.category = .adjust
        unavailable.wrappedValue = false
        active.wrappedValue = false
        XCTAssertTrue(model.inspectorShown, "A dismissal from before Markup must not hide the restored inspector")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(model.inspectorShown, "Markup has no inspector; that is not the user hiding it")
        let restored = view.rootView.inspectorBinding
        restored.wrappedValue = false
        XCTAssertFalse(model.inspectorShown)
        restored.wrappedValue = true
        XCTAssertTrue(model.inspectorShown)
    }
}
