import AppKit
import Engine
import SwiftUI
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    func testInsertedEllipseIsSelectedAtTheCentreAsOneUndoStep() async throws {
        let model = try await photoModel()
        model.category = .markup
        model.markupTool = .redact
        model.insert(.ellipse)
        XCTAssertEqual(model.markupOverlays.count, 1)
        XCTAssertEqual(model.markupTool, .select)
        guard case .shape(.ellipse, let rect, _, _) = model.selectedOverlay?.mark else {
            return XCTFail("no selected ellipse")
        }
        XCTAssertEqual(rect.x + rect.width / 2, 0.5, accuracy: 0.001)
        XCTAssertEqual(rect.y + rect.height / 2, 0.5, accuracy: 0.001)
        model.undo()
        XCTAssertTrue(model.markupOverlays.isEmpty)
        XCTAssertFalse(model.canUndo)
    }

    func testInsertedBoxesStayAboveTheMinimumAtEveryZoom() async throws {
        let model = try await photoModel()
        model.category = .markup
        model.sourceSize = CGSize(width: 8_000, height: 6_000)
        let minimum = MediaEditorModel.minimumOverlaySide
        let visibleAreas = [
            CGRect(x: 0, y: 0, width: 1, height: 1),
            CGRect(x: 0.3, y: 0.3, width: 0.25, height: 0.25),
            // 400% in a 475 pt tall view.
            CGRect(x: 0.47, y: 0.48, width: 0.0527, height: 0.0396),
            CGRect(x: 0.996, y: 0.996, width: 0.004, height: 0.004),
        ]
        for visible in visibleAreas {
            model.markupVisibleRect = visible
            for insertion in [MarkupInsertion.rectangle, .ellipse, .redaction] {
                let count = model.markupOverlays.count
                model.insert(insertion)
                XCTAssertEqual(model.markupOverlays.count, count + 1, "\(insertion) at \(visible)")
                let rect = try XCTUnwrap(model.selectedOverlay?.mark.boxRect, "\(insertion) at \(visible)")
                XCTAssertGreaterThanOrEqual(rect.width, minimum)
                XCTAssertGreaterThanOrEqual(rect.height, minimum)
                XCTAssertTrue(
                    rect.x >= 0 && rect.y >= 0 && rect.x + rect.width <= 1 + 1e-9 && rect.y + rect.height <= 1 + 1e-9,
                    "\(insertion) at \(visible) stays inside the image")
                XCTAssertLessThanOrEqual(
                    abs(rect.x + rect.width / 2 - min(max(visible.midX, minimum / 2), 1 - minimum / 2)), 1e-9)
            }
        }
    }

    func testColorWellRecoloursOnlyTheSelectionAsOneUndoStep() async throws {
        let model = try await photoModel()
        model.insert(.rectangle)
        model.insert(.arrow)
        let arrow = try XCTUnwrap(model.values.selectedOverlayID)
        let first = try XCTUnwrap(model.markupOverlays.first)
        let picked = MarkColor(red: 0.2, green: 0.4, blue: 0.6)
        model.setActiveColor(MarkColor(red: 0.9, green: 0.1, blue: 0.1))
        model.setActiveColor(picked)
        XCTAssertEqual(model.selectedOverlay?.mark.color, picked)
        XCTAssertEqual(model.markupOverlays.first, first, "the other item keeps its colour")
        XCTAssertEqual(model.markColor, .red, "a selection doesn't change the tool colour")
        model.undo()
        XCTAssertEqual(model.markupOverlays.first { $0.id == arrow }?.mark.color, .red, "one step for the drag")
        XCTAssertEqual(model.markupOverlays.count, 2)

        model.selectOverlay(nil)
        model.setActiveColor(picked)
        XCTAssertEqual(model.markColor, picked)
        XCTAssertEqual(model.markupOverlays.count, 2)
    }

    func testRedactShortcutThenEscapeReturnsToSelect() async throws {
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
        try sendEditorKey("x", window: window)
        XCTAssertEqual(model.markupTool, .redact)
        try sendEditorKey("\u{1b}", window: window)
        XCTAssertEqual(model.markupTool, .select)
        try sendEditorKey("p", modifiers: [.option, .command], window: window)
        XCTAssertTrue(model.markupPaletteCollapsed)
        try sendEditorKey("t", window: window)
        XCTAssertEqual(model.markupOverlays.count, 1)
        XCTAssertEqual(model.editingTextID, model.values.selectedOverlayID, "new text opens for editing")
    }

    func testCommittingEmptyInPlaceTextRemovesTheItem() async throws {
        let model = try await photoModel()
        let (id, window, _) = try await editEmptiedText(model)
        defer { window.close() }
        XCTAssertTrue(window.makeFirstResponder(nil))
        try await markupEventually { model.editingTextID == nil }
        XCTAssertFalse(model.markupOverlays.contains { $0.id == id })
    }

    func testReturnOnEmptyInPlaceTextRemovesTheItem() async throws {
        let model = try await photoModel()
        let (id, window, editor) = try await editEmptiedText(model)
        defer { window.close() }
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        try await markupEventually { model.editingTextID == nil }
        XCTAssertFalse(model.markupOverlays.contains { $0.id == id })
    }

    func testCanvasEndingEditOfEmptyInPlaceTextRemovesTheItem() async throws {
        let model = try await photoModel()
        let (id, window, _) = try await editEmptiedText(model)
        defer { window.close() }
        // A canvas press ends editing this way.
        model.editingTextID = nil
        try await markupEventually { !model.markupOverlays.contains { $0.id == id } }
    }

    func testPaletteToolsHaveDistinctNamesAndKeys() {
        let tools = MarkupTool.allCases
        XCTAssertEqual(Set(tools.map(\.title)).count, tools.count)
        XCTAssertEqual(Set(tools.map(\.key)).count, tools.count)
        XCTAssertTrue(
            tools.allSatisfy {
                !$0.title.isEmpty && NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) != nil
            })
        let insertions = MarkupInsertion.allCases
        XCTAssertEqual(Set(insertions.map(\.title)).count, insertions.count)
        XCTAssertTrue(
            insertions.allSatisfy { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) != nil })
    }
}

extension MediaEditorModelTests {
    func testNewMarkupStringsHaveJapanese() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj"))
        let japanese = try XCTUnwrap(Bundle(path: path))
        for key in [
            "Drag to rotate the ruler", "Add Text, Shape or Redaction (T inserts text)",
            "Drawing limit reached. Erase or delete a drawing to draw more.",
        ] {
            XCTAssertNotEqual(japanese.localizedString(forKey: key, value: nil, table: nil), key)
        }
    }
}

extension MediaEditorModelTests {
    /// Inserts text, awaits its focus, empties it.
    fileprivate func editEmptiedText(
        _ model: MediaEditorModel
    ) async throws -> (UUID, NSWindow, NSTextView) {
        model.category = .markup
        model.insert(.text)
        let id = try XCTUnwrap(model.editingTextID)
        let host = NSHostingView(rootView: EditorMarkupOverlay(model: model))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.level = .belowDesktop
        window.makeKeyAndOrderFront(nil)
        // Editing starts once SwiftUI reports focus.
        try await markupEventually {
            self.textFields(in: host).first?.currentEditor() != nil && model.activeInteraction != nil
        }
        let editor = try XCTUnwrap(textFields(in: host).first?.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.delete(nil)
        XCTAssertTrue(model.markupOverlays.contains { $0.id == id })
        return (id, window, editor)
    }

    fileprivate func markupEventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out waiting for the markup view")
    }
}
