import AppKit
import Engine
import SwiftUI
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    private func privatePasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("MacEaseTests-\(UUID().uuidString)"))
        addTeardownBlock { pasteboard.releaseGlobally() }
        return pasteboard
    }

    private func markupPhoto() async throws -> MediaEditorModel {
        let model = try await photoModel()
        model.category = .markup
        return model
    }

    func testCopyAndPasteCarryOnlyTheItemsAndSelectAnOffsetCopy() async throws {
        let model = try await markupPhoto()
        let pasteboard = privatePasteboard()
        let box = EditMark.shape(
            .rectangle, rect: EditCrop(x: 0.2, y: 0.2, width: 0.3, height: 0.3), color: .blue, size: .large)
        let mask = EditMark.redaction(rect: EditCrop(x: 0.6, y: 0.6, width: 0.2, height: 0.2), style: .blur)
        let text = EditMark.text("Note", at: EditPoint(x: 0.5, y: 0.1), color: .white, size: .medium)
        let ids = try [box, mask, text].map { try XCTUnwrap(model.addOverlay($0)) }
        model.selectOverlay(ids[1])
        model.toggleOverlaySelection(ids[0])
        XCTAssertEqual(model.values.selectedOverlayIDs, [ids[0], ids[1]])
        XCTAssertNil(model.values.selectedOverlayID, "two items have no single selection")

        XCTAssertTrue(model.copyMarkup(to: pasteboard))
        XCTAssertEqual(pasteboard.types, [MediaEditorModel.markupPasteboardType], "nothing else is written")
        let written = try XCTUnwrap(pasteboard.data(forType: MediaEditorModel.markupPasteboardType))
        XCTAssertEqual(try JSONDecoder().decode([EditMark].self, from: written), [box, mask], "back to front")

        let before = model.values
        model.pasteMarkup(from: pasteboard)
        let pasted = model.selectedOverlays
        XCTAssertEqual(pasted.count, 2)
        XCTAssertTrue(Set(pasted.map(\.id)).isDisjoint(with: ids))
        XCTAssertEqual(pasted.map(\.mark), [box, mask].translated(dx: 0.02, dy: 0.02), "offset down and right")
        guard case .redaction(_, .blur) = pasted[1].mark else { return XCTFail("a copied mask stays a mask") }
        model.pasteMarkup(from: pasteboard)
        XCTAssertEqual(
            model.selectedOverlays.map(\.mark), [box, mask].translated(dx: 0.04, dy: 0.04), "pastes cascade")
        model.undo()
        model.undo()
        XCTAssertEqual(model.values, before, "each paste is one Undo step")

        let other = try await markupPhoto()
        other.pasteMarkup(from: pasteboard)
        XCTAssertEqual(other.selectedOverlays.map(\.mark), [box, mask], "another editor keeps the position")
    }

    func testPasteRejectsForeignDataAndNeedsTheMarkupTool() async throws {
        let model = try await markupPhoto()
        let pasteboard = privatePasteboard()
        pasteboard.clearContents()
        pasteboard.setData(
            Data(#"[{"text":{"_0":"","at":{"x":9,"y":9}}}]"#.utf8), forType: MediaEditorModel.markupPasteboardType)
        let before = model.values
        model.pasteMarkup(from: pasteboard)
        XCTAssertEqual(model.values, before)
        XCTAssertNotNil(model.failure, "invalid items are reported, not pasted")

        _ = try XCTUnwrap(
            model.addOverlay(.redaction(rect: EditCrop(x: 0.1, y: 0.1, width: 0.2, height: 0.2), style: .solid)))
        model.category = .adjust
        XCTAssertFalse(model.canCopyMarkup)
        XCTAssertFalse(model.copyMarkup(to: pasteboard))
        model.category = .markup
        model.original = true
        XCTAssertFalse(model.canPasteMarkup(from: pasteboard), "Compare with Original shows no markup to edit")
    }

    func testCutDuplicateSelectAllAndDeleteAreEachOneUndoStep() async throws {
        let model = try await markupPhoto()
        let pasteboard = privatePasteboard()
        let line = EditMark.line(
            from: EditPoint(x: 0.1, y: 0.5), to: EditPoint(x: 0.4, y: 0.5), arrowhead: true, color: .red,
            size: .medium)
        let ink = EditMark.stroke(
            EditStroke(
                ink: .marker, color: .yellow, size: .large, opacity: 0.5,
                points: [EditPoint(x: 0.5, y: 0.5), EditPoint(x: 0.7, y: 0.6)]))
        let ids = try [line, ink].map { try XCTUnwrap(model.addOverlay($0)) }
        let start = model.values

        model.selectAllMarkup()
        XCTAssertEqual(model.values.selectedOverlayIDs, Set(ids))
        XCTAssertFalse(model.canSelectAllMarkup)
        model.duplicateMarkup()
        XCTAssertEqual(model.markupOverlays.count, 4)
        XCTAssertEqual(model.selectedOverlays.map(\.mark), [line, ink].translated(dx: 0.02, dy: 0.02))
        model.undo()
        XCTAssertEqual(model.markupOverlays.map(\.mark), [line, ink])

        model.selectAllMarkup()
        model.cutMarkup(to: pasteboard)
        XCTAssertTrue(model.markupOverlays.isEmpty)
        XCTAssertTrue(model.values.selectedOverlayIDs.isEmpty)
        model.undo()
        XCTAssertEqual(model.markupOverlays.map(\.mark), [line, ink], "Cut is one Undo step")
        model.pasteMarkup(from: pasteboard)
        XCTAssertEqual(model.markupOverlays.count, 4)

        model.undo()
        model.selectAllMarkup()
        model.deleteSelectedItem()
        XCTAssertTrue(model.markupOverlays.isEmpty)
        model.undo()
        XCTAssertEqual(model.values.photo.overlays, start.photo.overlays, "Delete removes the selection in one step")
    }

    func testCutKeepsTheItemsWhenTheClipboardRefusesThem() async throws {
        let model = try await markupPhoto()
        let pasteboard = RefusingPasteboard.withUniqueName()
        addTeardownBlock { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard is RefusingPasteboard)
        _ = try XCTUnwrap(
            model.addOverlay(.text("Keep", at: EditPoint(x: 0.5, y: 0.5), color: .black, size: .small)))
        let before = model.values

        XCTAssertFalse(model.copyMarkup(to: pasteboard))
        model.cutMarkup(to: pasteboard)
        XCTAssertEqual(model.values, before, "nothing is deleted that was not copied")
        XCTAssertEqual(model.failure, String(localized: "The clipboard could not be updated. Try again."))
    }

    func testVideoDuplicatesKeepTheirRange() async throws {
        let model = try await videoModel()
        model.category = .markup
        let id = try XCTUnwrap(
            model.addOverlay(.redaction(rect: EditCrop(x: 0.1, y: 0.1, width: 0.3, height: 0.3), style: .mosaic)))
        let duration = try XCTUnwrap(model.values.sources.first?.duration)
        model.setOverlayRange(id, start: duration * 0.2, end: duration * 0.6)
        model.duplicateMarkup()
        let copy = try XCTUnwrap(model.values.overlays.last)
        XCTAssertNotEqual(copy.id, id)
        XCTAssertEqual(copy.start, duration * 0.2)
        XCTAssertEqual(copy.end, duration * 0.6)
        XCTAssertEqual(copy.sourceIndex, model.values.overlays[0].sourceIndex)
        XCTAssertEqual(model.values.selectedOverlayIDs, [copy.id])
    }

    func testArrangeMovesWithinDrawingsOrMasksAndEnablesOnlyWhenItWouldMove() async throws {
        let model = try await markupPhoto()
        func box(_ x: Double) -> EditMark {
            .shape(.ellipse, rect: EditCrop(x: x, y: 0.2, width: 0.1, height: 0.1), color: .green, size: .small)
        }
        let first = try XCTUnwrap(model.addOverlay(box(0.1)))
        let mask = try XCTUnwrap(
            model.addOverlay(.redaction(rect: EditCrop(x: 0.5, y: 0.5, width: 0.1, height: 0.1), style: .solid)))
        let second = try XCTUnwrap(model.addOverlay(box(0.3)))
        let third = try XCTUnwrap(model.addOverlay(box(0.5)))
        func order() -> [UUID] { model.markupOverlays.map(\.id) }

        model.selectOverlay(first)
        XCTAssertFalse(model.canArrange(.back))
        XCTAssertFalse(model.canArrange(.backward))
        model.arrange(.forward)
        XCTAssertEqual(order(), [second, mask, first, third], "past the next drawing, masks stay put")
        model.arrange(.front)
        XCTAssertEqual(order(), [second, mask, third, first])
        XCTAssertFalse(model.canArrange(.front))
        model.undo()
        XCTAssertEqual(order(), [second, mask, first, third], "one Undo step each")

        model.selectOverlay(second)
        model.toggleOverlaySelection(third)
        model.arrange(.back)
        XCTAssertEqual(order(), [second, mask, third, first], "a selection keeps its own order")
        model.selectOverlay(mask)
        XCTAssertFalse(model.canArrange(.front), "masks always render under drawings")
        XCTAssertFalse(EditorCommand.bringToFront.isEnabled(model))
    }

    func testPasteAndDuplicateRespectTheItemAndInkLimitsWithTheExistingNotices() async throws {
        let model = try await markupPhoto()
        let pasteboard = privatePasteboard()
        let small = EditMark.shape(
            .rectangle, rect: EditCrop(x: 0.4, y: 0.4, width: 0.1, height: 0.1), color: .red, size: .small)
        let ids = try (0..<2).map { _ in try XCTUnwrap(model.addOverlay(small)) }
        model.change { values in
            values.photo.overlays += (0..<(EditOverlay.maximumCount - 3)).map { _ in EditOverlay(mark: small) }
        }
        model.selectOverlay(ids[0])
        model.toggleOverlaySelection(ids[1])
        let full = model.values
        model.duplicateMarkup()
        XCTAssertEqual(model.values, full, "two copies would pass the limit")
        XCTAssertEqual(model.markupLimitNotice, String(localized: "Up to \(EditOverlay.maximumCount) items."))
        XCTAssertEqual(
            EditorViewerStatus.content(model),
            .information(String(localized: "Up to \(EditOverlay.maximumCount) items.")))
        model.deleteOverlay(ids[1])
        XCTAssertNil(model.markupLimitNotice)

        let other = try await markupPhoto()
        let stroke = EditMark.stroke(
            EditStroke(
                ink: .pen, color: .black, size: .small, opacity: 1,
                points: (0..<40).map { EditPoint(x: 0.1 + Double($0) / 100, y: 0.3) }))
        let drawn = try XCTUnwrap(other.addOverlay(stroke))
        other.selectOverlay(drawn)
        XCTAssertTrue(other.copyMarkup(to: pasteboard))
        spendStrokeBudget(other, leaving: 39)
        let spent = other.values
        other.pasteMarkup(from: pasteboard)
        XCTAssertEqual(other.values, spent)
        XCTAssertEqual(
            other.markupLimitNotice,
            String(localized: "Drawing limit reached. Erase or delete a drawing to draw more."))
    }

    func testOptionDragCopiesOnceItTravelsAndDrawingToolsNeverCopyMasks() async throws {
        let model = try await markupPhoto()
        let rect = EditCrop(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let mask = try XCTUnwrap(model.addOverlay(.redaction(rect: rect, style: .solid)))
        let overlay = EditorMarkupOverlay(model: model)
        let size = CGSize(width: 400, height: 300)
        let body = CGPoint(x: 200, y: 150)
        let start = model.values

        var drag = overlay.begin(at: body, size: size, modifiers: .option)
        overlay.update(&drag, to: CGPoint(x: 201, y: 150), size: size, modifiers: .option)
        XCTAssertEqual(model.markupOverlays.count, 1, "a click copies nothing")
        overlay.update(&drag, to: CGPoint(x: 240, y: 180), size: size, modifiers: .option)
        _ = overlay.finish(drag, at: CGPoint(x: 240, y: 180), size: size)
        XCTAssertEqual(model.markupOverlays.count, 2)
        XCTAssertEqual(model.markupOverlays[0].mark, .redaction(rect: rect, style: .solid), "the original stays")
        let copy = try XCTUnwrap(model.selectedOverlay)
        guard case .redaction(let moved, .solid) = copy.mark else { return XCTFail("the copy is a mask") }
        XCTAssertEqual(moved.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(moved.y, 0.5, accuracy: 1e-9)
        model.undo()
        XCTAssertEqual(model.values, start, "Option-drag is one Undo step")

        for tool in [MarkupTool.pen, .marker, .pencil, .eraser] {
            model.markupTool = tool
            var ink = overlay.begin(at: body, size: size, modifiers: .option)
            overlay.update(&ink, to: CGPoint(x: 260, y: 200), size: size, modifiers: .option)
            _ = overlay.finish(ink, at: CGPoint(x: 260, y: 200), size: size)
            XCTAssertFalse(model.markupOverlays.contains { $0.id != mask && !$0.mark.isAnnotation }, "\(tool)")
            model.values.photo.overlays.removeAll { $0.mark.isAnnotation }
        }
    }

    func testShiftClickExtendsTheSelectionAndTheGroupMovesAsOneAtTheEdge() async throws {
        let model = try await markupPhoto()
        let left = EditCrop(x: 0.1, y: 0.1, width: 0.2, height: 0.2)
        let right = EditCrop(x: 0.7, y: 0.1, width: 0.2, height: 0.2)
        let a = try XCTUnwrap(model.addOverlay(.shape(.rectangle, rect: left, color: .red, size: .small)))
        let b = try XCTUnwrap(model.addOverlay(.shape(.rectangle, rect: right, color: .red, size: .small)))
        let overlay = EditorMarkupOverlay(model: model)
        let size = CGSize(width: 400, height: 300)
        model.selectOverlay(a)
        let click = overlay.begin(at: CGPoint(x: 320, y: 60), size: size, modifiers: .shift)
        _ = overlay.finish(click, at: CGPoint(x: 320, y: 60), size: size)
        XCTAssertEqual(model.values.selectedOverlayIDs, [a, b])

        var drag = overlay.begin(at: CGPoint(x: 80, y: 60), size: size, modifiers: [])
        overlay.update(&drag, to: CGPoint(x: 200, y: 60), size: size, modifiers: [])
        _ = overlay.finish(drag, at: CGPoint(x: 200, y: 60), size: size)
        let rects = model.markupOverlays.compactMap(\.mark.boxRect)
        XCTAssertEqual(rects[1].x, 0.8, accuracy: 1e-9, "the right box stops at the edge")
        XCTAssertEqual(rects[0].x, 0.2, accuracy: 1e-9, "and holds the left one with it")

        let toggle = overlay.begin(at: CGPoint(x: 100, y: 60), size: size, modifiers: .command)
        XCTAssertNil(overlay.finish(toggle, at: CGPoint(x: 100, y: 60), size: size))
        XCTAssertEqual(model.values.selectedOverlayIDs, [b], "Command-click removes")
    }

    func testEverySelectedLineShowsItsEndsWhileSeveralItemsAreSelected() async throws {
        let model = try await markupPhoto()
        let line = try XCTUnwrap(
            model.addOverlay(
                .line(
                    from: EditPoint(x: 0.25, y: 0.5), to: EditPoint(x: 0.75, y: 0.5), arrowhead: true, color: .red,
                    size: .medium)))
        let box = try XCTUnwrap(
            model.addOverlay(
                .shape(.rectangle, rect: EditCrop(x: 0.1, y: 0.1, width: 0.2, height: 0.2), color: .red, size: .small)))
        let size = CGSize(width: 400, height: 300)
        let host = NSHostingView(rootView: EditorMarkupOverlay(model: model))
        let window = hostedWindow(host, frame: CGRect(origin: .zero, size: size))
        window.level = .belowDesktop
        window.orderFrontRegardless()
        defer { window.close() }

        /// Anything drawn near a view point.
        func marked(_ point: CGPoint) throws -> Bool {
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let scale = Double(bitmap.pixelsWide) / size.width
            let radius = 8.0
            for y in stride(from: point.y - radius, through: point.y + radius, by: 1) {
                for x in stride(from: point.x - radius, through: point.x + radius, by: 1) {
                    let alpha = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0
                    if alpha > 0.5 { return true }
                }
            }
            return false
        }
        let ends = [CGPoint(x: 100, y: 150), CGPoint(x: 300, y: 150)]

        model.selectOverlay(line)
        XCTAssertTrue(try ends.allSatisfy(marked), "one selected line shows its handles")
        model.toggleOverlaySelection(box)
        XCTAssertEqual(model.values.selectedOverlayIDs, [line, box])
        XCTAssertTrue(try ends.allSatisfy(marked), "a selected line in a group still shows its ends")
        model.selectOverlay(box)
        XCTAssertFalse(try ends.contains(where: marked), "an unselected line shows nothing")
    }

    func testShiftDrawsSquaresKeepsProportionsAndSnapsLinesTo45Degrees() async throws {
        let model = try await markupPhoto()
        let overlay = EditorMarkupOverlay(model: model)
        let size = CGSize(width: 400, height: 300)
        let pixels = model.outputSize

        model.markupTool = .redact
        var create = overlay.begin(at: CGPoint(x: 100, y: 100), size: size, modifiers: .shift)
        overlay.update(&create, to: CGPoint(x: 200, y: 140), size: size, modifiers: .shift)
        _ = overlay.finish(create, at: CGPoint(x: 200, y: 140), size: size)
        let square = try XCTUnwrap(model.selectedOverlay?.mark.boxRect)
        XCTAssertEqual(square.width * pixels.width, square.height * pixels.height, accuracy: 1e-6)
        XCTAssertEqual(square.width * pixels.width, 20, accuracy: 1e-6, "the longer side wins")

        model.markupTool = .select
        let rect = EditCrop(x: 0.2, y: 0.2, width: 0.4, height: 0.2)
        let shape = try XCTUnwrap(model.addOverlay(.shape(.ellipse, rect: rect, color: .red, size: .small)))
        let corner = CGPoint(x: 0.6 * 400, y: 0.4 * 300)
        guard case .handle = overlay.target(at: corner, size: size) else { return XCTFail("corner handle") }
        var resize = overlay.begin(at: corner, size: size, modifiers: .shift)
        overlay.update(&resize, to: CGPoint(x: corner.x + 40, y: corner.y + 60), size: size, modifiers: .shift)
        _ = overlay.finish(resize, at: CGPoint(x: corner.x + 40, y: corner.y + 60), size: size)
        let resized = try XCTUnwrap(model.markupOverlays.first { $0.id == shape }?.mark.boxRect)
        XCTAssertEqual(resized.width / resized.height, 2, accuracy: 1e-9, "Shift keeps the proportions")
        XCTAssertEqual(resized.x, 0.2, accuracy: 1e-9)
        XCTAssertEqual(resized.y, 0.2, accuracy: 1e-9)
        XCTAssertGreaterThan(resized.width, rect.width)

        let line = try XCTUnwrap(
            model.addOverlay(
                .line(
                    from: EditPoint(x: 0.2, y: 0.5), to: EditPoint(x: 0.6, y: 0.5), arrowhead: true, color: .red,
                    size: .small)))
        var end = overlay.begin(at: CGPoint(x: 240, y: 150), size: size, modifiers: .shift)
        overlay.update(&end, to: CGPoint(x: 280, y: 190), size: size, modifiers: .shift)
        _ = overlay.finish(end, at: CGPoint(x: 280, y: 190), size: size)
        guard case .line(let from, let to, _, _, _) = model.markupOverlays.first(where: { $0.id == line })?.mark else {
            return XCTFail("line")
        }
        let angle = atan2((to.y - from.y) * pixels.height, (to.x - from.x) * pixels.width) * 180 / .pi
        XCTAssertEqual(angle.remainder(dividingBy: 45), 0, accuracy: 1e-6, "Shift snaps to 45° steps")
    }

    func testItemCommandsUseKeynoteKeysAndTheEditAndArrangeMenus() async throws {
        let menu = MainMenu.make(openSettings: {}, openActivity: {})
        let edit = try XCTUnwrap(menu.items.first { $0.title == String(localized: "Edit") }?.submenu)
        let arrange = try XCTUnwrap(menu.items.first { $0.title == String(localized: "Arrange") }?.submenu)
        let editIDs = edit.items.map { $0.identifier?.rawValue ?? $0.action.map(NSStringFromSelector) ?? "" }
        XCTAssertEqual(
            Array(editIDs.prefix(8)), ["undo:", "redo:", "", "cut:", "copy:", "paste:", "duplicate", "delete:"])
        let keys = arrange.items.map { ($0.identifier?.rawValue, $0.keyEquivalent, $0.keyEquivalentModifierMask) }
        XCTAssertEqual(keys.map(\.0), ["bringToFront", "bringForward", "sendBackward", "sendToBack"])
        XCTAssertEqual(keys.map(\.1), ["f", "f", "b", "b"])
        XCTAssertEqual(
            keys.map(\.2),
            [[.shift, .command], [.option, .shift, .command], [.option, .shift, .command], [.shift, .command]])

        let model = try await markupPhoto()
        XCTAssertEqual(EditorCommand.matching("d", modifiers: .command, in: model), .duplicate)
        XCTAssertEqual(EditorCommand.matching("f", modifiers: [.option, .shift, .command], in: model), .bringForward)
        XCTAssertEqual(EditorCommand.matching("b", modifiers: [.shift, .command], in: model), .sendToBack)
        XCTAssertEqual(EditorCommand.matching("b", modifiers: .command, in: model), .split, "Split keeps Command-B")

        let commands = EditorCommandResponder(model: model) {}
        func enabled(_ action: String) -> Bool {
            commands.validateMenuItem(
                NSMenuItem(title: action, action: NSSelectorFromString(action), keyEquivalent: ""))
        }
        XCTAssertFalse(enabled("copy:"))
        XCTAssertFalse(enabled("selectAll:"))
        let id = try XCTUnwrap(
            model.addOverlay(.text("A", at: EditPoint(x: 0.5, y: 0.5), color: .black, size: .small), selecting: false))
        XCTAssertTrue(enabled("selectAll:"))
        XCTAssertTrue(commands.tryToPerform(NSSelectorFromString("selectAll:"), with: nil))
        XCTAssertEqual(model.values.selectedOverlayIDs, [id])
        XCTAssertTrue(enabled("copy:"))
        XCTAssertTrue(enabled("cut:"))
        XCTAssertTrue(EditorCommand.duplicate.isEnabled(model))
        XCTAssertFalse(EditorCommand.bringToFront.isEnabled(model), "one item is already in front")
        model.category = .crop
        XCTAssertFalse(enabled("copy:"), "items are edited in Markup")
        XCTAssertFalse(EditorCommand.duplicate.isEnabled(model))
    }
}

/// A clipboard another app took over.
private final class RefusingPasteboard: NSPasteboard {
    override func setData(_ data: Data?, forType dataType: NSPasteboard.PasteboardType) -> Bool { false }
}
