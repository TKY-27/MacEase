import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    func testStrokesStayWithinTheEnginesPointBudgetAndSayWhenItIsSpent() async throws {
        let model = try await photoModel()
        let zigzag = (0..<EditStroke.maximumPoints).map {
            EditPoint(x: 0.1 + 0.8 * Double($0) / Double(EditStroke.maximumPoints), y: $0.isMultiple(of: 2) ? 0.3 : 0.7)
        }
        for _ in 0..<24 {
            let stroke = EditStroke(ink: .pen, color: .red, size: .small, opacity: 1, points: zigzag)
            XCTAssertNotNil(model.addOverlay(.stroke(stroke), selecting: false))
        }
        model.markupTool = .pen
        let view = CGSize(width: 400, height: 300)
        let long = (0..<EditStroke.maximumPoints).map {
            CGPoint(x: 20 + Double($0) * 0.09, y: $0.isMultiple(of: 2) ? 40 : 260)
        }
        XCTAssertNil(model.inkUnavailableReason)
        var drawn = 0
        while model.addStroke(viewPoints: long, in: view) != nil, drawn < 20 { drawn += 1 }
        XCTAssertGreaterThan(drawn, 0, "the remaining budget is still usable")
        XCTAssertNoThrow(try model.values.photo.validate(), "the engine accepts every accepted stroke")
        XCTAssertEqual(model.remainingStrokePoints, 0)
        XCTAssertNotNil(model.inkUnavailableReason)
        XCTAssertNil(model.addStroke(viewPoints: long, in: view))
    }

    func testDrawnStrokeKeepsItsShapeWithFarFewerPoints() async throws {
        let model = try await photoModel()
        model.markupTool = .pen
        let view = CGSize(width: 400, height: 300)
        let circle = (0..<600).map { index in
            let angle = Double(index) / 600 * 2 * .pi
            return CGPoint(x: 200 + 100 * cos(angle), y: 150 + 100 * sin(angle))
        }
        model.addStroke(viewPoints: circle, in: view)
        guard case .stroke(let stroke) = model.markupOverlays.first?.mark else { return XCTFail("no stroke") }
        XCTAssertLessThan(stroke.points.count, 120)
        let stored = stroke.points.map {
            let output = model.outputPoint($0)
            return CGPoint(x: output.x * view.width, y: output.y * view.height)
        }
        for point in circle {
            let nearest = zip(stored, stored.dropFirst()).map { EditorMarkupOverlay.distance(from: point, to: $0, $1) }
                .min()
            XCTAssertLessThanOrEqual(nearest ?? .infinity, 0.5)
        }
    }

    func testEraserRemovesOnlyStrokesShownAtThePlayheadWhenTheDragStarts() async throws {
        let model = try await videoModel(count: 2)
        model.category = .markup
        model.markupTool = .pen
        let view = CGSize(width: 400, height: 300)
        func stroke(at x: Double) throws -> UUID {
            try XCTUnwrap(model.addStroke(viewPoints: [CGPoint(x: x, y: 40), CGPoint(x: x, y: 260)], in: view))
        }
        model.seek(2.5)
        let otherClip = try stroke(at: 300)
        model.seek(0.5)
        let shown = try stroke(at: 100)
        let later = try stroke(at: 200)
        model.setOverlayRange(later, start: 1.5, end: 2)
        XCTAssertEqual(model.visibleOverlayIDs, [shown])

        model.markupTool = .eraser
        let drag = model.beginInteraction()
        let strokes = model.erasableStrokes(in: view)
        model.eraseStrokes(
            along: [CGPoint(x: 20, y: 150), CGPoint(x: 380, y: 150)], among: strokes, in: view, radius: 12, in: drag)
        model.endInteraction(drag)
        XCTAssertEqual(Set(model.markupOverlays.map(\.id)), [otherClip, later])
    }
}
