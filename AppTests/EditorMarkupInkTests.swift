import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    private static let inkView = CGSize(width: 400, height: 300)
    private static let inkPath = [CGPoint(x: 40, y: 50), CGPoint(x: 120, y: 90), CGPoint(x: 200, y: 60)]

    func testDrawnStrokeIsOneUnselectedUndoStepInTheToolStyle() async throws {
        let model = try await photoModel()
        model.markupTool = .marker
        let id = try XCTUnwrap(model.addStroke(viewPoints: Self.inkPath, in: Self.inkView))
        XCTAssertEqual(model.markupOverlays.map(\.id), [id])
        XCTAssertNil(model.values.selectedOverlayID, "drawing doesn't select")
        guard case .stroke(let stroke) = model.markupOverlays.first?.mark else { return XCTFail("no stroke") }
        XCTAssertEqual(stroke.ink, .marker)
        XCTAssertEqual(stroke.color, InkStyle.defaults[.marker]?.color)
        XCTAssertEqual(stroke.opacity, InkStyle.defaults[.marker]?.opacity)
        XCTAssertEqual(stroke.points.count, Self.inkPath.count)
        model.undo()
        XCTAssertTrue(model.markupOverlays.isEmpty)
        XCTAssertFalse(model.canUndo)
    }

    func testEachInkRemembersItsOwnColour() async throws {
        let model = try await photoModel()
        let blue = MarkColor(red: 0, green: 0, blue: 1)
        let green = MarkColor(red: 0, green: 1, blue: 0)
        model.markupTool = .pen
        model.setActiveColor(blue)
        model.markupTool = .pencil
        model.setActiveColor(green)
        model.markupTool = .select
        model.markupTool = .pen
        XCTAssertEqual(model.activeColor, blue)
        model.markupTool = .pencil
        XCTAssertEqual(model.activeColor, green)
        XCTAssertEqual(model.inkStyles[.marker], InkStyle.defaults[.marker])
        XCTAssertFalse(model.canUndo, "tool styles aren't edits")
    }

    func testShiftDrawsAStraightTwoPointStroke() async throws {
        let model = try await photoModel()
        model.markupTool = .pen
        model.addStroke(viewPoints: Self.inkPath, in: Self.inkView, straight: true)
        guard case .stroke(let stroke) = model.markupOverlays.first?.mark else { return XCTFail("no stroke") }
        XCTAssertEqual(stroke.points.count, 2)
        let start = model.outputPoint(stroke.points[0])
        let end = model.outputPoint(stroke.points[1])
        XCTAssertEqual(start.x * Self.inkView.width, 40, accuracy: 1e-6)
        XCTAssertEqual(end.x * Self.inkView.width, 200, accuracy: 1e-6)
        XCTAssertEqual(end.y * Self.inkView.height, 60, accuracy: 1e-6)
    }

    func testResizingAStrokeScalesItsPointsAboutTheOppositeCorner() {
        let stroke = EditStroke(
            ink: .pen, color: .red, size: .medium, opacity: 1,
            points: [EditPoint(x: 0.1, y: 0.2), EditPoint(x: 0.2, y: 0.3), EditPoint(x: 0.3, y: 0.25)])
        let bounds = stroke.bounds
        let doubled = stroke.fitted(
            to: EditCrop(x: bounds.x, y: bounds.y, width: bounds.width * 2, height: bounds.height * 2))
        for (old, new) in zip(stroke.points, doubled.points) {
            XCTAssertEqual(new.x - bounds.x, (old.x - bounds.x) * 2, accuracy: 1e-9)
            XCTAssertEqual(new.y - bounds.y, (old.y - bounds.y) * 2, accuracy: 1e-9)
        }
        let model = EditMark.stroke(stroke).scaled(by: 2)
        guard case .stroke(let scaled) = model else { return XCTFail("no stroke") }
        XCTAssertEqual(scaled.bounds.width, bounds.width * 2, accuracy: 1e-9)
    }

    func testStrokesDrawnOnARotatedCroppedPhotoLandOnTheSameContent() async throws {
        let model = try await photoModel()
        model.change {
            $0.photo.geometry.quarterTurns = 1
            $0.photo.geometry.flipHorizontal = true
            $0.photo.geometry.straighten = 12
            $0.photo.geometry.crop = EditCrop(x: 0.1, y: 0.2, width: 0.7, height: 0.6)
        }
        model.markupTool = .pencil
        model.addStroke(viewPoints: Self.inkPath, in: Self.inkView)
        guard case .stroke(let stroke) = model.markupOverlays.first?.mark else { return XCTFail("no stroke") }
        for (point, drawn) in zip(stroke.points, Self.inkPath) {
            let output = model.outputPoint(point)
            XCTAssertEqual(output.x * Self.inkView.width, drawn.x, accuracy: 1e-6)
            XCTAssertEqual(output.y * Self.inkView.height, drawn.y, accuracy: 1e-6)
        }
        let stored = stroke.points
        model.change { $0.photo.geometry = EditGeometry() }
        guard case .stroke(let unrotated) = model.markupOverlays.first?.mark else { return XCTFail("no stroke") }
        XCTAssertEqual(unrotated.points, stored, "geometry edits keep strokes on the source content")
    }
}

extension MediaEditorModelTests {
    func testOneEraserDragRemovesEveryStrokeItCrossesButNotRedactions() async throws {
        let model = try await photoModel()
        let view = CGSize(width: 400, height: 300)
        let redaction = try XCTUnwrap(model.newRedaction(outputRect: CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.8)))
        let redactionID = try XCTUnwrap(model.addOverlay(redaction))
        model.markupTool = .pen
        for x in [100.0, 200, 300] {
            model.addStroke(viewPoints: [CGPoint(x: x, y: 40), CGPoint(x: x, y: 260)], in: view)
        }
        model.addStroke(viewPoints: [CGPoint(x: 20, y: 20), CGPoint(x: 380, y: 20)], in: view)
        XCTAssertEqual(model.markupOverlays.count, 5)
        model.markupTool = .eraser
        let drag = model.beginInteraction()
        let strokes = model.erasableStrokes(in: view)
        model.eraseStrokes(along: [CGPoint(x: 60, y: 150)], among: strokes, in: view, radius: 12, in: drag)
        model.eraseStrokes(
            along: [CGPoint(x: 60, y: 150), CGPoint(x: 340, y: 150)], among: strokes, in: view, radius: 12, in: drag)
        model.endInteraction(drag)
        XCTAssertEqual(model.markupOverlays.count, 2)
        XCTAssertTrue(model.markupOverlays.contains { $0.id == redactionID }, "redactions are never erased")
        XCTAssertTrue(model.markupOverlays.contains { if case .stroke = $0.mark { true } else { false } })
        model.undo()
        XCTAssertEqual(model.markupOverlays.count, 5, "the whole drag is one Undo step")
    }
}
