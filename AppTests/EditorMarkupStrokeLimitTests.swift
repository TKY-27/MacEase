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

    /// Leaves `remaining` stroke points.
    func spendStrokeBudget(_ model: MediaEditorModel, leaving remaining: Int) {
        var left = model.remainingStrokePoints - remaining
        while left > 0 {
            let count = min(EditStroke.maximumPoints, left)
            let points = (0..<count).map { EditPoint(x: 0.1 + 0.8 * Double($0) / Double(count), y: 0.9) }
            XCTAssertNotNil(
                model.addOverlay(
                    .stroke(EditStroke(ink: .pen, color: .red, size: .small, opacity: 1, points: points)),
                    selecting: false))
            left -= count
        }
        XCTAssertEqual(model.remainingStrokePoints, remaining)
    }

    static let spiral = (0..<1500).map { index in
        let turn = Double(index) / 500
        let radius = 40 + 20 * turn
        return CGPoint(x: 200 + radius * cos(turn * 2 * .pi), y: 150 + radius * sin(turn * 2 * .pi))
    }

    func committedViewPoints(_ model: MediaEditorModel, _ id: UUID, in view: CGSize) throws -> [CGPoint] {
        let mark = try XCTUnwrap(model.markupOverlays.first { $0.id == id }?.mark)
        guard case .stroke(let stroke) = mark else { throw CocoaError(.featureUnsupported) }
        return stroke.points.map {
            let output = model.outputPoint($0)
            return CGPoint(x: output.x * view.width, y: output.y * view.height)
        }
    }

    func assertFollows(_ committed: [CGPoint], _ drawn: ArraySlice<CGPoint>, within limit: Double, _ label: String) {
        let segments =
            committed.count == 1 ? [(committed[0], committed[0])] : Array(zip(committed, committed.dropFirst()))
        let worst =
            drawn.map { point in
                segments.map { EditorMarkupOverlay.distance(from: point, to: $0, $1) }.min() ?? .infinity
            }.max() ?? 0
        XCTAssertLessThanOrEqual(worst, limit, "\(label): the committed path left the drawn one")
    }

    func testStrokeCutByTheBudgetKeepsTheTrajectoryDrawnSoFar() async throws {
        let view = CGSize(width: 400, height: 300)
        for budget in [1, 2, 3, 50] {
            let model = try await photoModel()
            spendStrokeBudget(model, leaving: budget)
            model.markupTool = .pen
            let id = try XCTUnwrap(model.addStroke(viewPoints: Self.spiral, in: view), "budget \(budget)")
            let committed = try committedViewPoints(model, id, in: view)
            XCTAssertLessThanOrEqual(committed.count, budget)
            let start = try XCTUnwrap(committed.first)
            XCTAssertLessThan(hypot(start.x - Self.spiral[0].x, start.y - Self.spiral[0].y), 0.01, "budget \(budget)")
            let end = try XCTUnwrap(committed.last)
            let cut = try XCTUnwrap(
                Self.spiral.indices.first { hypot(Self.spiral[$0].x - end.x, Self.spiral[$0].y - end.y) < 0.01 },
                "budget \(budget): the stroke ends where drawing stopped")
            if budget > 1 { XCTAssertGreaterThan(cut, 0, "budget \(budget): more than a dot fits") }
            assertFollows(committed, Self.spiral[...cut], within: 0.5, "budget \(budget)")
            // Finish this preview before loading the next.
            await model.close()
        }
    }

    func testLiveStrokeStopsAndWarnsTheMomentTheBudgetRunsOut() async throws {
        let view = CGSize(width: 400, height: 300)
        let model = try await photoModel()
        spendStrokeBudget(model, leaving: 3)
        model.markupTool = .pen
        XCTAssertNil(model.inkUnavailableReason)
        var drawn = [Self.spiral[0]]
        for point in Self.spiral.dropFirst() {
            guard model.canExtendInk(to: drawn + [point], in: view) else { break }
            drawn.append(point)
        }
        XCTAssertGreaterThan(drawn.count, 1)
        XCTAssertLessThan(drawn.count, Self.spiral.count)
        XCTAssertNotNil(model.inkUnavailableReason, "shown while the stroke is still held")
        let id = try XCTUnwrap(model.addStroke(viewPoints: drawn, in: view))
        let committed = try committedViewPoints(model, id, in: view)
        let end = try XCTUnwrap(committed.last)
        let last = try XCTUnwrap(drawn.last)
        XCTAssertLessThan(hypot(end.x - last.x, end.y - last.y), 0.01, "committed up to the cut, not beyond")
        assertFollows(committed, drawn[...], within: 0.5, "live stroke")
        XCTAssertNotNil(model.inkUnavailableReason)
        model.deleteOverlay(try XCTUnwrap(model.markupOverlays.first?.id))
        XCTAssertNil(model.inkUnavailableReason, "erasing makes room again")
    }

    func testPointReductionKeepsDetailOfOneSourcePixelAndQuarterViewPoint() async throws {
        let model = try await photoModel()
        model.markupTool = .pen
        func scribble(amplitude: Double) -> [CGPoint] {
            (0..<40).map {
                CGPoint(x: 100 + Double($0) * 0.1, y: 100 + ($0.isMultiple(of: 2) ? amplitude : -amplitude))
            }
        }

        model.sourceSize = CGSize(width: 12_000, height: 9_000)
        let zoomedOut = CGSize(width: 600, height: 450)
        let pixel = zoomedOut.width / model.sourceSize.width
        let handwriting = scribble(amplitude: 2 * pixel)
        let small = try XCTUnwrap(model.addStroke(viewPoints: handwriting, in: zoomedOut))
        assertFollows(
            try committedViewPoints(model, small, in: zoomedOut), handwriting[...], within: pixel,
            "12,000 px shown at 600 pt")

        model.sourceSize = CGSize(width: 80, height: 60)
        let zoomedIn = CGSize(width: 320, height: 240)
        let wobble = scribble(amplitude: 0.5)
        let large = try XCTUnwrap(model.addStroke(viewPoints: wobble, in: zoomedIn))
        assertFollows(try committedViewPoints(model, large, in: zoomedIn), wobble[...], within: 0.25, "400% zoom")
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

    func testEraserHitsADotItsPathPassesWithinReachBetweenSamples() async throws {
        let model = try await photoModel()
        model.category = .markup
        model.markupTool = .pen
        let view = CGSize(width: 200, height: 150)
        let dotAt = CGPoint(x: 53, y: 50)
        let dot = try XCTUnwrap(model.addStroke(viewPoints: [dotAt], in: view))
        guard case .stroke(let stroke) = model.markupOverlays.first(where: { $0.id == dot })?.mark else {
            return XCTFail("no dot")
        }
        let radius = EditorMarkupOverlay.eraserRadius
        let reach = radius + stroke.ink.width(stroke.size, shortSide: min(view.width, view.height)) / 2
        let gap = reach - 0.2
        XCTAssertGreaterThan(hypot(3, gap), reach, "the path's ends are out of reach")

        model.markupTool = .eraser
        let drag = model.beginInteraction()
        model.eraseStrokes(
            along: [CGPoint(x: 50, y: dotAt.y - gap), CGPoint(x: 56, y: dotAt.y - gap)],
            among: model.erasableStrokes(in: view), in: view, radius: radius, in: drag)
        model.endInteraction(drag)
        XCTAssertTrue(model.markupOverlays.isEmpty, "a dot \(gap) pt from the path is within \(reach) pt")
    }

    func testOneFullStrokeDoesNotSayTheWholeEditIsFull() async throws {
        let model = try await photoModel()
        model.markupTool = .pen
        let view = CGSize(width: 400, height: 300)
        let long = (0..<(EditStroke.maximumPoints + 200)).map {
            CGPoint(x: 20 + Double($0) * 0.08, y: $0.isMultiple(of: 2) ? 40 : 260)
        }
        XCTAssertTrue(model.canExtendInk(to: Array(long.prefix(EditStroke.maximumPoints)), in: view))
        XCTAssertFalse(model.canExtendInk(to: long, in: view), "one stroke holds at most its own limit")
        XCTAssertNil(model.inkUnavailableReason, "the edit still has room")
        XCTAssertNotNil(model.addStroke(viewPoints: long, in: view))
        XCTAssertEqual(model.remainingStrokePoints, EditOverlay.maximumTotalStrokePoints - EditStroke.maximumPoints)
        XCTAssertNil(model.inkUnavailableReason)
    }
}
