import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    /// Every item command against every tool.
    func testOnlySelectAndRedactLetItemCommandsChangeMasks() async throws {
        let model = try await photoModel()
        model.category = .markup
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("MacEaseTests-\(UUID().uuidString)"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        func box(_ x: Double) -> EditMark {
            .shape(.rectangle, rect: EditCrop(x: x, y: 0.1, width: 0.2, height: 0.2), color: .red, size: .small)
        }
        func mask(_ x: Double) -> EditMark {
            .redaction(rect: EditCrop(x: x, y: 0.6, width: 0.2, height: 0.2), style: .solid)
        }
        let ids = try [box(0.1), mask(0.1), box(0.6), mask(0.6)].map {
            try XCTUnwrap(model.addOverlay($0, selecting: false))
        }
        let (drawing, masked) = (ids[0], ids[1])
        let start = model.values

        let size = CGSize(width: 400, height: 300)
        let shortcut = EditorKeyboardShortcuts.ShortcutView(frame: CGRect(origin: .zero, size: size))
        shortcut.model = model
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = shortcut
        defer { shortcut.stopMonitoring(); window.close() }
        let responder = EditorCommandResponder(model: model) {}
        let overlay = EditorMarkupOverlay(model: model)
        let leftArrowKey: UInt16 = 123
        func pressLeftArrow() throws {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, characters: "\u{f702}",
                    charactersIgnoringModifiers: "\u{f702}", isARepeat: false, keyCode: leftArrowKey))
            NSApp.sendEvent(event)
        }

        let commands: [(name: String, movesDrawing: Bool, run: () throws -> Void)] = [
            ("Cut", true, { model.cutMarkup(to: pasteboard) }),
            ("Copy", true, { model.copyMarkup(to: pasteboard) }),
            ("Duplicate", true, { model.duplicateMarkup() }),
            ("Bring to Front", true, { model.arrange(.front) }),
            ("Bring Forward", true, { model.arrange(.forward) }),
            ("Delete key", true, { try self.sendEditorKey("\u{7f}", window: window) }),
            ("Delete menu", true, { model.deleteSelectedItem() }),
            ("Left arrow", true, pressLeftArrow),
            (
                "Drag", false,
                {
                    var drag = overlay.begin(at: CGPoint(x: 80, y: 210), size: size, modifiers: [])
                    overlay.update(&drag, to: CGPoint(x: 140, y: 240), size: size, modifiers: [])
                    _ = overlay.finish(drag, at: CGPoint(x: 140, y: 240), size: size)
                }
            ),
            ("Move Left action", true, { [drawing, masked].forEach { model.nudgeOverlay($0, dx: -0.01, dy: 0) } }),
            ("Make Larger action", true, { [drawing, masked].forEach { model.scaleOverlay($0, by: 1.1) } }),
            ("Delete action", true, { [drawing, masked].forEach { model.deleteOverlay($0) } }),
        ]

        func touched(_ id: UUID) throws -> Bool {
            let before = try XCTUnwrap(start.photo.overlays.first { $0.id == id })
            func sameKind(_ overlays: [EditOverlay]) -> [UUID] {
                overlays.filter { $0.mark.isAnnotation == before.mark.isAnnotation }.map(\.id)
            }
            let now = model.values.photo.overlays
            let copied = try pasteboard.data(forType: MediaEditorModel.markupPasteboardType).map {
                try JSONDecoder().decode([EditMark].self, from: $0)
            }
            return now.first { $0.id == id }?.mark != before.mark
                || sameKind(now) != sameKind(start.photo.overlays)
                || copied?.contains(before.mark) == true
        }

        for tool in MarkupTool.allCases {
            let reachesMasks = tool == .select || tool == .redact
            for command in commands {
                model.values = start
                model.markupTool = tool
                pasteboard.clearContents()
                XCTAssertTrue(responder.tryToPerform(NSSelectorFromString("selectAll:"), with: nil))
                model.toggleOverlaySelection(ids[2])
                model.toggleOverlaySelection(ids[3])
                XCTAssertEqual(model.values.selectedOverlayIDs, [drawing, masked], "\(tool) selects masks too")
                try command.run()
                XCTAssertEqual(try touched(masked), reachesMasks, "\(command.name) with \(tool) on the mask")
                if command.movesDrawing {
                    XCTAssertTrue(try touched(drawing), "\(command.name) with \(tool) on the drawing")
                }
            }

            let keys: [(name: String, press: () throws -> Void)] = [
                ("Delete", { try self.sendEditorKey("\u{7f}", window: window) }),
                ("Forward Delete", { try self.sendEditorKey("\u{f728}", window: window) }),
                ("Left arrow", pressLeftArrow),
            ]
            for key in keys {
                model.values = start
                model.markupTool = tool
                model.selectOverlay(masked)
                XCTAssertEqual(model.canCopyMarkup, reachesMasks, "\(tool)")
                XCTAssertEqual(model.canDeleteSelectedItem, reachesMasks, "\(tool)")
                try key.press()
                XCTAssertEqual(try touched(masked), reachesMasks, "a clicked mask and \(key.name) with \(tool)")
            }
        }
    }
}
