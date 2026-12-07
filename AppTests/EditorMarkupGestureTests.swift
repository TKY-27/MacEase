import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    func testDrawingToolDragsNeverChangeMarksOrSelectionWhenTheBudgetIsSpent() async throws {
        let model = try await photoModel()
        model.category = .markup
        let rect = EditCrop(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let mask = try XCTUnwrap(model.addOverlay(.redaction(rect: rect, style: .solid)))
        let size = CGSize(width: 400, height: 300)
        let overlay = EditorMarkupOverlay(model: model)
        let body = CGPoint(x: 200, y: 150)
        let corner = CGPoint(x: 160, y: 120)
        let empty = CGPoint(x: 300, y: 60)
        let cases = [(body, false), (body, true), (corner, true), (empty, false), (empty, true)]
        spendStrokeBudget(model, leaving: 0)

        for ruler in [false, true] {
            if ruler != (model.ruler != nil) { model.toggleRuler() }
            for tool in [MarkupTool.pen, .marker, .pencil, .eraser] {
                for (start, selected) in cases {
                    model.markupTool = tool
                    if selected { model.selectOverlay(mask) }
                    let context = "\(tool), ruler \(ruler), from \(start), selected \(selected)"
                    if start == corner {
                        guard case .handle = overlay.target(at: start, size: size) else {
                            return XCTFail("the corner is the selected mask's handle: \(context)")
                        }
                    }
                    let before = model.values
                    var drag = overlay.begin(at: start, size: size)
                    var end = start
                    for _ in 0..<10 {
                        end = CGPoint(x: end.x - 6, y: end.y - 4)
                        overlay.update(&drag, to: end, size: size)
                    }
                    XCTAssertNil(overlay.finish(drag, at: end, size: size), context)
                    switch drag {
                    case .inking: XCTAssertNotEqual(tool, .eraser, context)
                    case .erasing: XCTAssertEqual(tool, .eraser, context)
                    default: XCTFail("a drawing-tool drag became \(drag): \(context)")
                    }
                    XCTAssertEqual(model.values, before, context)
                }
            }
        }
        XCTAssertEqual(model.markupOverlays.first { $0.id == mask }?.mark, .redaction(rect: rect, style: .solid))
        XCTAssertNotNil(model.inkUnavailableReason)
    }

    func testClickWithADrawingToolStillSelectsTheMarkUnderIt() async throws {
        let model = try await photoModel()
        model.category = .markup
        let rect = EditCrop(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let mask = try XCTUnwrap(model.addOverlay(.redaction(rect: rect, style: .solid)))
        let size = CGSize(width: 400, height: 300)
        let overlay = EditorMarkupOverlay(model: model)
        let body = CGPoint(x: 200, y: 150)

        for spent in [false, true] {
            if spent { spendStrokeBudget(model, leaving: 0) }
            for tool in [MarkupTool.pen, .marker, .pencil, .eraser] {
                model.markupTool = tool
                let context = "\(tool), spent \(spent)"
                let marks = model.markupOverlays.map(\.mark)
                var drag = overlay.begin(at: body, size: size)
                overlay.update(&drag, to: body, size: size)
                XCTAssertNil(overlay.finish(drag, at: body, size: size), context)
                XCTAssertEqual(model.values.selectedOverlayID, tool == .eraser ? nil : mask, context)
                XCTAssertEqual(model.markupOverlays.map(\.mark), marks, context)
            }
        }
    }

    func testInvalidOverlayUpdateIsReportedAndArrowLimitsAreNot() async throws {
        let model = try await photoModel()
        model.category = .markup
        let rect = EditCrop(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        let mask = try XCTUnwrap(model.addOverlay(.redaction(rect: rect, style: .solid)))
        model.updateOverlay(mask, .redaction(rect: EditCrop(x: 0.4, y: 0.4, width: 0, height: 0.2), style: .solid))
        XCTAssertEqual(model.markupOverlays.first?.mark, .redaction(rect: rect, style: .solid))
        XCTAssertNotNil(model.failure, "an invalid edit is reported")

        let arrows = try await photoModel()
        arrows.category = .markup
        arrows.insert(.arrow)
        let arrow = try XCTUnwrap(arrows.selectedOverlay)
        guard case .line(let from, _, _, _, _) = arrow.mark else { return XCTFail("no arrow") }
        let drag = arrows.beginInteraction()
        let other = arrows.outputPoint(from)
        arrows.moveEndpoint(arrow.id, of: arrow.mark, from: false, to: other, in: drag)
        arrows.endInteraction(drag)
        for _ in 0..<40 { arrows.scaleOverlay(arrow.id, by: 0.5) }
        guard case .line(let start, let end, _, _, _) = arrows.selectedOverlay?.mark else {
            return XCTFail("the arrow is gone")
        }
        XCTAssertGreaterThan(hypot(end.x - start.x, end.y - start.y), EditOverlay.minimumArrowLength)
        XCTAssertNil(arrows.failure, "reaching an arrow's shortest length is not an error")
    }
}
