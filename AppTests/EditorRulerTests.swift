import AppKit
import XCTest

@testable import MacEase

final class EditorRulerTests: XCTestCase {
    private let size = CGSize(width: 400, height: 300)

    func testStrokeStartingJustOutsideAnEdgeFollowsIt() {
        let ruler = EditorRuler()
        let edge = 150 + EditorRuler.width / 2
        let points = [CGPoint(x: 100, y: edge + 10), CGPoint(x: 180, y: edge + 25), CGPoint(x: 260, y: edge + 4)]
        let guided = ruler.guide(points, in: size, inkWidth: 6)
        for (point, original) in zip(guided, points) {
            XCTAssertEqual(point.y, edge + 3, accuracy: 1e-9, "on the edge, offset by half the ink")
            XCTAssertEqual(point.x, original.x, accuracy: 1e-9)
        }
        let above = ruler.guide([CGPoint(x: 100, y: 150 - EditorRuler.width / 2 - 10)], in: size, inkWidth: 6)
        XCTAssertEqual(above[0].y, 150 - EditorRuler.width / 2 - 3, accuracy: 1e-9)
    }

    func testStrokeStartingFarFromTheRulerIsUntouched() {
        let points = [CGPoint(x: 100, y: 150 + EditorRuler.width / 2 + 30), CGPoint(x: 200, y: 290)]
        XCTAssertEqual(EditorRuler().guide(points, in: size, inkWidth: 6), points)
    }

    func testRotatedRulerProjectsAlongItsAngle() {
        let ruler = EditorRuler(center: CGPoint(x: 0.5, y: 0.5), angle: 45)
        let center = CGPoint(x: 200, y: 150)
        let normal = ruler.normal
        let start = CGPoint(
            x: center.x + normal.dx * (EditorRuler.width / 2 + 5), y: center.y + normal.dy * (EditorRuler.width / 2 + 5)
        )
        let guided = ruler.guide([start, CGPoint(x: start.x + 50, y: start.y - 20)], in: size, inkWidth: 0)
        for point in guided {
            let offset = (point.x - center.x) * normal.dx + (point.y - center.y) * normal.dy
            XCTAssertEqual(offset, EditorRuler.width / 2, accuracy: 1e-9)
        }
    }

    func testAnglesSnapOnlyNearMultiplesOf45() {
        XCTAssertEqual(EditorRuler.snapped(44).angle, 45)
        XCTAssertTrue(EditorRuler.snapped(44).snapped)
        XCTAssertEqual(EditorRuler.snapped(40).angle, 40)
        XCTAssertFalse(EditorRuler.snapped(40).snapped)
        XCTAssertEqual(EditorRuler.snapped(-91.5).angle, -90)
        XCTAssertEqual(EditorRuler.normalized(181), -179)
    }
}

extension MediaEditorModelTests {
    func testRulerKeysRotateAndRulerStaysOutOfUndo() async throws {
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
        try sendEditorKey("r", window: window)
        XCTAssertEqual(model.ruler?.angle, 0)
        try sendEditorKey("[", window: window)
        XCTAssertEqual(model.ruler?.angle, 1)
        try sendEditorKey("]", window: window)
        try sendEditorKey("]", window: window)
        XCTAssertEqual(model.ruler?.angle, -1)
        try sendEditorKey("{", modifiers: .shift, window: window)
        XCTAssertEqual(model.ruler?.angle, 14)
        model.ruler?.angle = 45
        model.rotateRuler(by: EditorRuler.largeKeyStep)
        XCTAssertEqual(model.ruler?.angle, 60, "VoiceOver's increment")
        model.moveRuler(dx: EditorRuler.nudge, dy: 0)
        XCTAssertEqual(model.ruler?.center.x ?? 0, 0.51, accuracy: 1e-9)
        XCTAssertFalse(model.canUndo, "the ruler isn't an edit")
        try sendEditorKey("r", window: window)
        XCTAssertNil(model.ruler)
    }

    func testStrokeDrawnBesideTheRulerFollowsItsEdge() async throws {
        let model = try await photoModel()
        let view = CGSize(width: 400, height: 300)
        model.markupTool = .pen
        model.toggleRuler()
        let edge = 150 + EditorRuler.width / 2
        model.addStroke(viewPoints: [CGPoint(x: 80, y: edge + 8), CGPoint(x: 300, y: edge + 15)], in: view)
        guard case .stroke(let stroke) = model.markupOverlays.first?.mark,
            let style = model.inkStyles[.pen]
        else { return XCTFail("no stroke") }
        let expected = edge + style.viewWidth(for: .pen, in: view) / 2
        for point in stroke.points {
            XCTAssertEqual(model.outputPoint(point).y * view.height, expected, accuracy: 1e-6)
        }
    }

    func testGuidedDiagonalStaysStraightUpToTheImageEdge() async throws {
        let model = try await photoModel()
        let view = CGSize(width: 400, height: 300)
        model.markupTool = .pen
        model.toggleRuler()
        model.ruler?.angle = 30
        let ruler = try XCTUnwrap(model.ruler)
        let centre = ruler.centerPoint(in: view)
        let offset = EditorRuler.width / 2 + 8
        let start = CGPoint(x: centre.x + ruler.normal.dx * offset, y: centre.y + ruler.normal.dy * offset)
        let drag = (0...40).map { step in
            CGPoint(
                x: min(max(0, start.x + Double(step) * 10 * ruler.direction.dx), view.width),
                y: min(max(0, start.y + Double(step) * 10 * ruler.direction.dy), view.height))
        }
        model.addStroke(viewPoints: drag, in: view)
        guard case .stroke(let stroke) = model.markupOverlays.first?.mark else { return XCTFail("no stroke") }
        let points = stroke.points.map {
            let output = model.outputPoint($0)
            return CGPoint(x: output.x * view.width, y: output.y * view.height)
        }
        let first = try XCTUnwrap(points.first)
        for point in points {
            let across = (point.x - first.x) * ruler.normal.dx + (point.y - first.y) * ruler.normal.dy
            XCTAssertEqual(across, 0, accuracy: 0.01, "bent away from the edge at \(point)")
        }
        let end = try XCTUnwrap(points.last)
        XCTAssertTrue(end.y < 0.01 || end.x > view.width - 0.01, "ends where the edge leaves the image")
    }

    func testGuidedStrokeKeepsOnlyItsTurningPoints() {
        let ruler = EditorRuler()
        let square = CGSize(width: 200, height: 200)
        var kept = [CGPoint(x: 100, y: 132)]
        for index in 1..<32_768 {
            kept = ruler.appending(CGPoint(x: 100, y: index.isMultiple(of: 2) ? 132 : 133), to: kept, in: square)
        }
        XCTAssertLessThanOrEqual(kept.count, 2, "points that project to one place add nothing")

        let path = [40.0, 80, 120, 160, 130, 90, 60, 75, 110].map { CGPoint(x: $0, y: 132) }
        kept = [path[0]]
        for point in path.dropFirst() { kept = ruler.appending(point, to: kept, in: square) }
        XCTAssertEqual(kept.map(\.x), [40, 160, 60, 110], "each turn survives")
        XCTAssertEqual(
            ruler.guide(kept, in: square, inkWidth: 4).map(\.x), [40, 160, 60, 110])

        let free = [CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 10), CGPoint(x: 30, y: 10)]
        kept = [free[0]]
        for point in free.dropFirst() { kept = ruler.appending(point, to: kept, in: square) }
        XCTAssertEqual(kept, free, "unguided strokes keep every point")
    }
}
