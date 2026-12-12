import AppKit
import XCTest

@testable import Engine
@testable import MacEase

extension MediaEditorModelTests {
    func testArrowKeysNudgeASelectedItemByImagePointsAndAHeldKeyIsOneUndoStep() async throws {
        let model = try await photoModel()
        model.category = .markup
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let window = hostedWindow(shortcut, frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        defer { shortcut.stopMonitoring(); window.close() }
        let id = try XCTUnwrap(
            model.addOverlay(.text("Name", at: model.canvasPoint(CGPoint(x: 0.5, y: 0.5)), color: .white, size: .large))
        )
        let size = model.outputSize
        func position() throws -> CGPoint {
            try XCTUnwrap(
                model.selectedOverlay.flatMap { overlay -> CGPoint? in
                    guard case .text(_, let at, _, _) = overlay.mark else { return nil }
                    return model.outputPoint(at)
                }, "Expected a selected text overlay")
        }
        let start = try position()
        let right: UInt16 = 124
        let down: UInt16 = 125
        try sendArrow(right, window: window)
        try sendArrow(right, window: window, type: .keyUp)
        XCTAssertEqual(try position().x - start.x, 1 / size.width, accuracy: 1e-9, "one image point")
        try sendArrow(down, modifiers: .shift, window: window)
        try sendArrow(down, modifiers: .shift, window: window, type: .keyUp)
        XCTAssertEqual(try position().y - start.y, 10 / size.height, accuracy: 1e-9, "Shift moves ten")

        let beforeHold = model.values
        try sendArrow(right, window: window)
        for _ in 0..<4 { try sendArrow(right, window: window, repeating: true) }
        try sendArrow(right, window: window, type: .keyUp)
        XCTAssertEqual(try position().x - start.x, 6 / size.width, accuracy: 1e-9)
        model.undo()
        XCTAssertEqual(model.values, beforeHold, "a held arrow key is one Undo step")
        XCTAssertEqual(model.values.selectedOverlayID, id)
    }

    func testViewerStatusShowsTheDrawingLimitAndHiddenInspectorNotices() async throws {
        let model = try await photoModel(hdr: true)
        model.category = .markup
        model.markupTool = .pen
        XCTAssertNil(EditorViewerStatus.content(model))
        model.inkLimitBudget = model.remainingStrokePoints
        XCTAssertEqual(
            EditorViewerStatus.content(model),
            .information(String(localized: "Drawing limit reached. Erase or delete a drawing to draw more.")))
        model.markupTool = .select
        XCTAssertNil(EditorViewerStatus.content(model), "only drawing tools hit the limit")

        model.category = .adjust
        model.setAdjustment(.exposure, to: 0.5)
        let reason = try XCTUnwrap(model.newFileReason)
        XCTAssertNil(EditorViewerStatus.content(model), "the inspector foot shows it")
        model.inspectorShown = false
        XCTAssertEqual(EditorViewerStatus.content(model), .information(reason))
        XCTAssertEqual(
            japanese("Drawing limit reached. Erase or delete a drawing to draw more."),
            "描画の上限に達しました。描画を消すか削除すると、続けて描けます。")
        XCTAssertEqual(japanese("%@: click for thickness and opacity"), "%@：クリックすると太さと不透明度を選べます")
    }

    private func sendArrow(
        _ keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [], window: NSWindow,
        type: NSEvent.EventType = .keyDown, repeating: Bool = false
    ) throws {
        let functionKeys: [UInt16: Int] = [
            123: NSLeftArrowFunctionKey, 124: NSRightArrowFunctionKey, 125: NSDownArrowFunctionKey,
            126: NSUpArrowFunctionKey,
        ]
        let code = try XCTUnwrap(functionKeys[keyCode])
        let characters = String(Character(try XCTUnwrap(UnicodeScalar(code))))
        let event = try XCTUnwrap(
            NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: modifiers.union(.function), timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: repeating, keyCode: keyCode))
        NSApp.sendEvent(event)
    }
}
