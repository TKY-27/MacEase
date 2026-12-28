import XCTest

@testable import MacEase

final class FinderPreviewGeometryTests: XCTestCase {
    func testAXCoordinatesUsePrimaryScreenTopOnEveryDisplay() {
        let rectangles = [
            (CGRect(x: 100, y: 80, width: 900, height: 600), CGRect(x: 100, y: 400, width: 900, height: 600)),
            (CGRect(x: -1600, y: 180, width: 800, height: 700), CGRect(x: -1600, y: 200, width: 800, height: 700)),
            (CGRect(x: 100, y: -900, width: 800, height: 700), CGRect(x: 100, y: 1280, width: 800, height: 700)),
            (CGRect(x: 1920, y: 1200, width: 800, height: 700), CGRect(x: 1920, y: -820, width: 800, height: 700)),
        ]
        for (axFrame, expected) in rectangles {
            XCTAssertEqual(FinderPreviewGeometry.appKitFrame(axFrame: axFrame, primaryScreenTop: 1080), expected)
        }
    }

    let screen = CGRect(x: 0, y: 30, width: 1600, height: 950)

    func testPaneSitsBesideFinderOnTheRightThenLeftThenOverItsRightEdge() throws {
        let cases: [(CGRect, CGRect, FinderPreviewGeometry.Dock)] = [
            (CGRect(x: 160, y: 80, width: 900, height: 720), CGRect(x: 1060, y: 80, width: 360, height: 720), .right),
            (CGRect(x: 700, y: 80, width: 900, height: 720), CGRect(x: 340, y: 80, width: 360, height: 720), .left),
            (CGRect(x: 100, y: 80, width: 1400, height: 720), CGRect(x: 1140, y: 80, width: 360, height: 720), .inset),
            (CGRect(x: 300, y: 80, width: 1500, height: 720), CGRect(x: 1240, y: 80, width: 360, height: 720), .inset),
        ]
        for (window, frame, dock) in cases {
            let pane = try XCTUnwrap(FinderPreviewGeometry.placement(window: window, screen: screen, width: 360))
            XCTAssertEqual(pane, FinderPreviewGeometry.Placement(frame: frame, dock: dock), "\(window)")
        }
        let both = CGRect(x: 400, y: 80, width: 800, height: 720)
        let kept = try XCTUnwrap(
            FinderPreviewGeometry.placement(window: both, screen: screen, width: 360, preferring: .left))
        XCTAssertEqual(kept, .init(frame: CGRect(x: 40, y: 80, width: 360, height: 720), dock: .left))
    }

    func testPaneIsCutToTheVisibleFrameAndHiddenWithoutOverlap() throws {
        let tall = CGRect(x: 160, y: -100, width: 900, height: 1200)
        let pane = try XCTUnwrap(FinderPreviewGeometry.placement(window: tall, screen: screen, width: 360))
        XCTAssertEqual(pane.frame, CGRect(x: 1060, y: 30, width: 360, height: 950))
        let inDock = CGRect(x: 160, y: -600, width: 900, height: 620)
        XCTAssertNil(FinderPreviewGeometry.placement(window: inDock, screen: screen, width: 360))
    }

    func testFullScreenOverlayClampsWidth() throws {
        for (proposed, expected) in [(100.0, 280.0), (360.0, 360.0), (2000.0, 800.0)] {
            let pane = try XCTUnwrap(FinderPreviewGeometry.placement(window: screen, screen: screen, width: proposed))
            XCTAssertEqual(pane.frame, CGRect(x: 1600 - expected, y: 30, width: expected, height: 950))
            XCTAssertEqual(pane.dock, .inset)
            let width = FinderPreviewGeometry.resize(pane, window: screen, screen: screen, delta: -60)
            XCTAssertEqual(width, min(800, expected + 60))
        }
    }

    func testDraggingTheOuterEdgeStopsAtTheScreenEdge() throws {
        let right = CGRect(x: 160, y: 80, width: 1100, height: 720)
        let rightPane = try XCTUnwrap(FinderPreviewGeometry.placement(window: right, screen: screen, width: 0))
        XCTAssertEqual(rightPane.dock, .right)
        XCTAssertEqual(FinderPreviewGeometry.resize(rightPane, window: right, screen: screen, delta: -20), 280)
        XCTAssertEqual(FinderPreviewGeometry.resize(rightPane, window: right, screen: screen, delta: 100), 340)
        let left = CGRect(x: 300, y: 80, width: 1300, height: 720)
        let leftPane = try XCTUnwrap(FinderPreviewGeometry.placement(window: left, screen: screen, width: 280))
        XCTAssertEqual(leftPane.dock, .left)
        XCTAssertEqual(FinderPreviewGeometry.resize(leftPane, window: left, screen: screen, delta: 10), 280)
        XCTAssertEqual(FinderPreviewGeometry.resize(leftPane, window: left, screen: screen, delta: -15), 295)
        XCTAssertEqual(FinderPreviewGeometry.resize(leftPane, window: left, screen: screen, delta: -100), 300)
    }

    func testGeneratedLayoutsKeepThePaneOnOneScreenBesideOrOverFinder() throws {
        for seed in UInt64(1)...2_000 {
            var random = SeededRandom(seed: seed)
            let layout = Layout(&random)
            let (window, screen, width) = (layout.window, layout.screen, layout.paneWidth)
            let side: FinderPreviewGeometry.Dock = random.next() % 2 == 0 ? .right : .left
            let bottom = max(window.minY, screen.minY)
            let top = min(window.maxY, screen.maxY)
            guard
                let pane = FinderPreviewGeometry.placement(
                    window: window, screen: screen, width: width, preferring: side)
            else {
                XCTAssertLessThanOrEqual(top, bottom, "seed \(seed) hid a pane with room")
                continue
            }
            let frame = pane.frame
            XCTAssertTrue(screen.contains(frame), "seed \(seed) left the visible frame")
            XCTAssertEqual(frame.minY, bottom, "seed \(seed)")
            XCTAssertEqual(frame.maxY, top, "seed \(seed)")
            XCTAssertLessThanOrEqual(frame.height, window.height, "seed \(seed)")
            let rightFits = window.maxX >= screen.minX && window.maxX + frame.width <= screen.maxX
            let leftFits = window.minX - frame.width >= screen.minX && window.minX <= screen.maxX
            switch pane.dock {
            case .right:
                XCTAssertFalse(side == .left && leftFits, "seed \(seed) left its side")
                XCTAssertEqual(frame.minX, window.maxX, "seed \(seed)")
            case .left:
                XCTAssertFalse(side == .right && rightFits, "seed \(seed) left its side")
                XCTAssertEqual(frame.maxX, window.minX, "seed \(seed)")
            case .inset:
                XCTAssertFalse(rightFits || leftFits, "seed \(seed) overlapped with room beside")
                XCTAssertEqual(
                    frame.maxX, max(min(window.maxX, screen.maxX), screen.minX + frame.width), "seed \(seed)")
            }
            XCTAssertEqual(
                FinderPreviewGeometry.placement(window: window, screen: screen, width: width, preferring: side), pane,
                "seed \(seed)")
            XCTAssertEqual(
                FinderPreviewGeometry.placement(
                    window: window, screen: screen, width: frame.width, preferring: pane.dock), pane,
                "seed \(seed) is not idempotent")
            let dragged = FinderPreviewGeometry.resize(
                pane, window: window, screen: screen, delta: layout.value(&random, -400...400))
            let after = try XCTUnwrap(
                FinderPreviewGeometry.placement(window: window, screen: screen, width: dragged, preferring: pane.dock))
            XCTAssertEqual(after.frame.width, dragged, "seed \(seed)")
            if pane.dock != .inset { XCTAssertEqual(after.dock, pane.dock, "seed \(seed) flipped mid-drag") }
        }
    }

    func testHalfPointWobbleAtARoomEdgeChangesPlacementOnce() throws {
        let screen = CGRect(x: 0, y: 30, width: 1440, height: 870)
        let wobbles: [(CGFloat, CGFloat, FinderPreviewGeometry.Dock)] = [(360, 359.5, .left), (280, 280.5, .right)]
        for (fits, tight, side) in wobbles {
            var dock: FinderPreviewGeometry.Dock? = side
            var docks: [FinderPreviewGeometry.Dock] = []
            for x in [fits, tight, fits, tight, fits] {
                let window = CGRect(x: x, y: 80, width: 800, height: 720)
                let pane = try XCTUnwrap(
                    FinderPreviewGeometry.placement(window: window, screen: screen, width: 360, preferring: dock))
                docks.append(pane.dock)
                dock = pane.dock
            }
            XCTAssertEqual(docks, [side, .inset, .inset, .inset, .inset], "\(side)")
        }
    }

    func testOnePointWobbleBetweenDisplaysSwitchesOnce() throws {
        let displays = [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 1440, y: 0, width: 1920, height: 1080)]
        var current: CGRect?
        var chosen: [Int] = []
        // Equal shares at x = 1040.
        for x in [1039.5, 1040.5, 1039.5, 1040.5, 1050, 1039.5, 1040.5, 1030] {
            let window = CGRect(x: x, y: 100, width: 800, height: 600)
            let index = try XCTUnwrap(FinderPreviewGeometry.display(for: window, among: displays, current: current))
            chosen.append(index)
            current = displays[index]
        }
        XCTAssertEqual(chosen, [0, 0, 0, 0, 1, 1, 1, 0])
    }

    func testGeneratedSlowDragsChangeSidesOnlyAcrossTheWidenedBand() throws {
        let margin = FinderPreviewGeometry.hysteresis
        for seed in UInt64(1)...1_000 {
            var random = SeededRandom(seed: seed)
            let layout = Layout(&random)
            let (window, screen, width) = (layout.window, layout.screen, layout.paneWidth)
            guard let first = FinderPreviewGeometry.placement(window: window, screen: screen, width: width) else {
                continue
            }
            let pane = first.frame.width
            // Room test edges and their roomy direction.
            let edges: [(CGFloat, CGFloat)] = [
                (screen.minX - window.width, 1), (screen.maxX - pane - window.width, -1),
                (screen.minX + pane, 1), (screen.maxX, -1),
            ]
            let bands = edges.map { edge, roomy in roomy > 0 ? edge...(edge + margin) : (edge - margin)...edge }
            for (edge, _) in edges {
                let path = Self.slowDrag(across: edge, reach: 3 * margin, &random)
                var dock = [FinderPreviewGeometry.Dock.right, .left, .inset][Int(random.next() % 3)]
                var changes = 0
                for (step, x) in path.enumerated() {
                    let moved = CGRect(x: x, y: window.minY, width: window.width, height: window.height)
                    let placed = try XCTUnwrap(
                        FinderPreviewGeometry.placement(window: moved, screen: screen, width: width, preferring: dock))
                    XCTAssertTrue(screen.contains(placed.frame), "seed \(seed) left the visible frame")
                    XCTAssertEqual(
                        FinderPreviewGeometry.placement(window: moved, screen: screen, width: width, preferring: dock),
                        placed, "seed \(seed) is not deterministic")
                    if step > 0 && placed.dock != dock { changes += 1 }
                    dock = placed.dock
                }
                let crossings = bands.map { Self.crossings(of: $0, by: path) }.reduce(0, +)
                XCTAssertLessThanOrEqual(changes, crossings, "seed \(seed) flickered near \(edge)")
            }
        }
    }

    func testGeneratedSlowDragsSwitchDisplaysOnlyAcrossTheWidenedBand() throws {
        let margin = FinderPreviewGeometry.hysteresis
        for seed in UInt64(1)...1_000 {
            var random = SeededRandom(seed: seed)
            func value(_ range: ClosedRange<CGFloat>) -> CGFloat {
                (CGFloat.random(in: range, using: &random) * 2).rounded() / 2
            }
            let left = CGRect(
                x: value(-3000...0), y: value(-200...200), width: value(800...3000), height: value(600...1600))
            let right = CGRect(x: left.maxX, y: value(-200...200), width: value(800...3000), height: value(600...1600))
            let bottom = max(left.minY, right.minY)
            let height = value(100...(min(left.maxY, right.maxY) - bottom))
            let width = value(300...min(left.width, right.width) - 3 * margin)
            let y = bottom + value(0...(min(left.maxY, right.maxY) - bottom - height))
            // Equal shares: Finder centred on the seam.
            let edge = left.maxX - width / 2
            let path = Self.slowDrag(across: edge, reach: 3 * margin, &random)
            let frames = random.next() % 2 == 0 ? [left, right] : [right, left]
            var current = [nil, left, right][Int(random.next() % 3)]
            var changes = 0
            for (step, x) in path.enumerated() {
                let window = CGRect(x: x, y: y, width: width, height: height)
                let index = try XCTUnwrap(FinderPreviewGeometry.display(for: window, among: frames, current: current))
                XCTAssertEqual(
                    FinderPreviewGeometry.display(for: window, among: frames, current: current), index,
                    "seed \(seed) is not deterministic")
                if step > 0 && frames[index] != current { changes += 1 }
                current = frames[index]
            }
            let band = (edge - margin / 2)...(edge + margin / 2)
            XCTAssertLessThanOrEqual(changes, Self.crossings(of: band, by: path), "seed \(seed) flickered")
        }
    }

    // Sweeps both ways, then wanders.
    private static func slowDrag(across edge: CGFloat, reach: CGFloat, _ random: inout SeededRandom) -> [CGFloat] {
        // Quarter-point offsets never land on an edge.
        let start = edge - reach + [0.125, 0.375, 0.625, 0.875][Int(random.next() % 4)]
        let sweep = Array(stride(from: start, through: edge + reach, by: 1))
        var path = sweep + sweep.reversed() + stride(from: start, through: edge, by: 1)
        var x = path.last ?? start
        for _ in 0..<300 {
            x += random.next() % 2 == 0 ? 1 : -1
            path.append(x)
        }
        return path
    }

    // A start inside may pick either state.
    private static func crossings(of band: ClosedRange<CGFloat>, by path: [CGFloat]) -> Int {
        var side: Bool?
        var count = 0
        for (index, x) in path.enumerated() {
            let above: Bool? = x <= band.lowerBound ? false : x >= band.upperBound ? true : nil
            if index == 0 && above == nil { count += 1 }
            if let above, let previous = side, previous != above { count += 1 }
            if let above { side = above }
        }
        return count
    }

    func testFittedPlacementUsesAvailableAdjacentMarginDownToMinimumWidth() throws {
        let narrow = CGRect(x: 0, y: 0, width: 540, height: 640)
        let edge = CGRect(x: 0, y: 0, width: 260, height: 640)
        let minimum = try XCTUnwrap(FinderPreviewGeometry.fittedPlacement(window: edge, screen: narrow, width: 360))
        XCTAssertEqual(minimum, .init(frame: CGRect(x: 260, y: 0, width: 280, height: 640), dock: .right))
        let rightTight = CGRect(x: 100, y: 80, width: 1200, height: 720)
        XCTAssertEqual(
            FinderPreviewGeometry.placement(window: rightTight, screen: screen, width: 360)?.dock, .inset)
        let rightFitted = try XCTUnwrap(
            FinderPreviewGeometry.fittedPlacement(window: rightTight, screen: screen, width: 360))
        XCTAssertEqual(rightFitted, .init(frame: CGRect(x: 1300, y: 80, width: 300, height: 720), dock: .right))

        let leftRoomier = CGRect(x: 320, y: 80, width: 980, height: 720)
        let leftFitted = try XCTUnwrap(
            FinderPreviewGeometry.fittedPlacement(window: leftRoomier, screen: screen, width: 360))
        XCTAssertEqual(leftFitted, .init(frame: CGRect(x: 0, y: 80, width: 320, height: 720), dock: .left))

        // Equal flexible margins prefer the right side.
        let equalMargins = CGRect(x: 300, y: 80, width: 1000, height: 720)
        let tieFitted = try XCTUnwrap(
            FinderPreviewGeometry.fittedPlacement(window: equalMargins, screen: screen, width: 360))
        XCTAssertEqual(tieFitted, .init(frame: CGRect(x: 1300, y: 80, width: 300, height: 720), dock: .right))

        // Falls back to overlap below minimum width.
        let tooTight = CGRect(x: 260, y: 80, width: 1070, height: 720)
        let inset = try XCTUnwrap(
            FinderPreviewGeometry.fittedPlacement(window: tooTight, screen: screen, width: 360))
        XCTAssertEqual(inset, .init(frame: CGRect(x: 970, y: 80, width: 360, height: 720), dock: .inset))

        // Hides when there is no vertical overlap.
        let inDock = CGRect(x: 160, y: -600, width: 900, height: 620)
        XCTAssertNil(FinderPreviewGeometry.fittedPlacement(window: inDock, screen: screen, width: 360))
    }

    func testTabsUseTheExteriorUntilNeitherEdgeHasRoom() throws {
        let cases: [(CGFloat, CGFloat, FinderPreviewGeometry.Dock, CGFloat)] = [
            (100, 900, .right, 1000), (700, 900, .left, 672),
            (100, 1472, .right, 1572), (28, 1545, .left, 0), (27, 1546, .inset, 1545),
            (0, 1600, .inset, 1572),
        ]
        for (x, width, dock, tabX) in cases {
            let window = CGRect(x: x, y: -100, width: width, height: 1200)
            let pane = try XCTUnwrap(FinderPreviewGeometry.fittedPlacement(window: window, screen: screen, width: 360))
            let tab = FinderPreviewGeometry.tab(for: pane, window: window, screen: screen)
            XCTAssertEqual(tab.dock, dock, "\(window)")
            XCTAssertEqual(tab.frame, CGRect(x: tabX, y: 469, width: 28, height: 72), "\(window)")
        }
        let short = CGRect(x: 40, y: 940, width: 1000, height: 160)
        let pane = try XCTUnwrap(FinderPreviewGeometry.fittedPlacement(window: short, screen: screen, width: 360))
        XCTAssertEqual(
            FinderPreviewGeometry.tab(for: pane, window: short, screen: screen).frame,
            CGRect(x: 1040, y: 940, width: 28, height: 40))
    }

    func testPreferredWidthWinsOnceTheOtherSideGainsEightPoints() throws {
        let window = CGRect(x: 400, y: 80, width: 840, height: 720)
        var side = FinderPreviewGeometry.Dock.right
        for (shift, expected) in [(0.0, FinderPreviewGeometry.Dock.right), (7.5, .right), (8, .left), (7.5, .left)] {
            let pane = try XCTUnwrap(
                FinderPreviewGeometry.fittedPlacement(
                    window: window.offsetBy(dx: shift, dy: 0), screen: screen, width: 360, preferring: side))
            XCTAssertEqual(pane.dock, expected)
            side = pane.dock
        }
    }

    func testExteriorTabSwitchesBackOnlyAfterEightPointsOfClearance() throws {
        var side = FinderPreviewGeometry.Dock.right
        let positions: [(CGFloat, FinderPreviewGeometry.Dock)] = [
            (28, .right), (27.5, .left), (28.5, .left), (27.5, .left), (35.5, .left), (36, .right),
        ]
        for (space, expected) in positions {
            let window = CGRect(x: screen.maxX - space - 1480, y: 80, width: 1480, height: 700)
            let pane = try XCTUnwrap(FinderPreviewGeometry.fittedPlacement(window: window, screen: screen, width: 360))
            let tab = FinderPreviewGeometry.tab(for: pane, window: window, screen: screen, preferring: side)
            XCTAssertFalse(tab.frame.intersects(window))
            XCTAssertEqual(tab.dock, expected)
            side = tab.dock
        }
    }

    func testFittedPlacementHysteresisStopsWobbleAtMinimumAndSideEdges() throws {
        let display = CGRect(x: 0, y: 30, width: 1440, height: 870)
        var dock: FinderPreviewGeometry.Dock? = .right
        var docks: [FinderPreviewGeometry.Dock] = []
        for x in [160.0, 160.5, 160.0, 160.5, 152.0] {
            let window = CGRect(x: x, y: 80, width: 1000, height: 720)
            let pane = try XCTUnwrap(
                FinderPreviewGeometry.fittedPlacement(window: window, screen: display, width: 360, preferring: dock))
            docks.append(pane.dock)
            dock = pane.dock
        }
        XCTAssertEqual(docks, [.right, .inset, .inset, .inset, .right])

        dock = .right
        var sideDocks: [FinderPreviewGeometry.Dock] = []
        for x in [279.5, 280.5, 279.5, 280.5, 288.0] {
            let window = CGRect(x: x, y: 80, width: 880, height: 720)
            let pane = try XCTUnwrap(
                FinderPreviewGeometry.fittedPlacement(window: window, screen: display, width: 360, preferring: dock))
            sideDocks.append(pane.dock)
            dock = pane.dock
        }
        XCTAssertEqual(sideDocks, [.right, .inset, .inset, .inset, .left])
    }

    func testGeneratedFittedLayoutsKeepThePaneOnScreenWithoutOverlapWhenMarginFits() throws {
        for seed in UInt64(1)...1_000 {
            var random = SeededRandom(seed: seed)
            let layout = Layout(&random)
            let (window, screen, width) = (layout.window, layout.screen, layout.paneWidth)
            let side: FinderPreviewGeometry.Dock? = [nil, .right, .left, .inset][Int(random.next() % 4)]
            let bottom = max(window.minY, screen.minY)
            let top = min(window.maxY, screen.maxY)
            guard
                let pane = FinderPreviewGeometry.fittedPlacement(
                    window: window, screen: screen, width: width, preferring: side)
            else {
                XCTAssertLessThanOrEqual(top, bottom, "seed \(seed) hid a pane with room")
                continue
            }
            let frame = pane.frame
            XCTAssertTrue(screen.contains(frame), "seed \(seed) left the visible frame")
            XCTAssertEqual(frame.minY, bottom, "seed \(seed)")
            XCTAssertEqual(frame.maxY, top, "seed \(seed)")
            let tab = FinderPreviewGeometry.tab(for: pane, window: window, screen: screen)
            XCTAssertTrue(screen.contains(tab.frame), "seed \(seed)")
            XCTAssertEqual(tab.frame.size, CGSize(width: 28, height: min(top - bottom, 72)), "seed \(seed)")
            XCTAssertEqual(tab.frame.midY, (bottom + top) / 2, "seed \(seed)")
            switch tab.dock {
            case .right: XCTAssertEqual(tab.frame.minX, window.maxX, "seed \(seed)")
            case .left: XCTAssertEqual(tab.frame.maxX, window.minX, "seed \(seed)")
            case .inset:
                XCTAssertLessThan(screen.maxX - window.maxX, 28, "seed \(seed)")
                XCTAssertLessThan(window.minX - screen.minX, 28, "seed \(seed)")
            }
            let preferred = min(screen.width / 2, max(FinderPreviewGeometry.minimumWidth, width))
            let floor = min(preferred, FinderPreviewGeometry.minimumWidth)
            XCTAssertGreaterThanOrEqual(frame.width, floor, "seed \(seed)")
            XCTAssertLessThanOrEqual(frame.width, preferred, "seed \(seed)")
            switch pane.dock {
            case .right:
                XCTAssertEqual(frame.minX, window.maxX, "seed \(seed)")
                XCTAssertFalse(frame.intersects(window), "seed \(seed) overlapped Finder")
            case .left:
                XCTAssertEqual(frame.maxX, window.minX, "seed \(seed)")
                XCTAssertFalse(frame.intersects(window), "seed \(seed) overlapped Finder")
            case .inset:
                let enter = side == nil ? screen : screen.insetBy(dx: FinderPreviewGeometry.hysteresis, dy: 0)
                if !enter.isNull {
                    let rightFits = window.maxX >= enter.minX && enter.maxX - window.maxX >= floor
                    let leftFits = window.minX <= enter.maxX && window.minX - enter.minX >= floor
                    XCTAssertFalse(rightFits || leftFits, "seed \(seed) overlapped with room beside")
                }
            }
            XCTAssertEqual(
                FinderPreviewGeometry.fittedPlacement(
                    window: window, screen: screen, width: frame.width, preferring: pane.dock), pane,
                "seed \(seed) is not idempotent")
            let dragged = FinderPreviewGeometry.resize(
                pane, window: window, screen: screen, delta: layout.value(&random, -400...400))
            let after = try XCTUnwrap(
                FinderPreviewGeometry.fittedPlacement(
                    window: window, screen: screen, width: dragged, preferring: pane.dock))
            XCTAssertEqual(after.frame.width, dragged, "seed \(seed)")
            if pane.dock != .inset { XCTAssertEqual(after.dock, pane.dock, "seed \(seed) flipped mid-drag") }
        }
    }

    func testGeneratedSlowDragsWithFittedPlacementNeverFlicker() throws {
        let margin = FinderPreviewGeometry.hysteresis
        for seed in UInt64(1)...1_000 {
            var random = SeededRandom(seed: seed)
            let layout = Layout(&random)
            let (window, screen, width) = (layout.window, layout.screen, layout.paneWidth)
            guard
                FinderPreviewGeometry.fittedPlacement(window: window, screen: screen, width: width) != nil
            else { continue }
            let preferred = min(screen.width / 2, max(FinderPreviewGeometry.minimumWidth, width))
            let floor = min(preferred, FinderPreviewGeometry.minimumWidth)
            let edges: [(CGFloat, CGFloat)] = [
                (screen.minX - window.width, 1), (screen.maxX - floor - window.width, -1),
                (screen.minX + floor, 1), (screen.maxX, -1),
            ]
            let bands = edges.map { edge, roomy in roomy > 0 ? edge...(edge + margin) : (edge - margin)...edge }
            for (edge, _) in edges {
                let path = Self.slowDrag(across: edge, reach: 3 * margin, &random)
                var dock = [FinderPreviewGeometry.Dock.right, .left, .inset][Int(random.next() % 3)]
                var changes = 0
                for (step, x) in path.enumerated() {
                    let moved = CGRect(x: x, y: window.minY, width: window.width, height: window.height)
                    let placed = try XCTUnwrap(
                        FinderPreviewGeometry.fittedPlacement(
                            window: moved, screen: screen, width: width, preferring: dock))
                    XCTAssertTrue(screen.contains(placed.frame), "seed \(seed) left the visible frame")
                    if step > 0 && placed.dock != dock { changes += 1 }
                    dock = placed.dock
                }
                let crossings = bands.map { Self.crossings(of: $0, by: path) }.reduce(0, +)
                XCTAssertLessThanOrEqual(changes, crossings, "seed \(seed) flickered near \(edge)")
            }
        }
    }

    func testNoProductSourceMovesOrResizesFinderWindows() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let windowWrites = try Regex(
            #"\bAXUIElement(SetAttributeValue|PerformAction)\b|\b(CGS|SLS)(MoveWindow|SetWindow(Shape|Transform|Frame))\b"#
        )
        let addressesFinder = try Regex(
            #"(?i)(application|process)\s+(id\s+)?\\?"(Finder|com\.apple\.finder)\\?"|Application\(\\?"Finder\\?"\)|"com\.apple\.finder""#
        )
        let frameWrites = try Regex(
            #"(?i)\bset\s+(the\s+)?(bounds|position|size)\b|\bset(Bounds|Position|Size)\s*\(|forKey:\s*"(bounds|position|size)"|'(pbnd|posn|ptsz)'"#
        )
        let extensions: Set = ["swift", "m", "mm", "c", "cpp", "h", "hpp", "applescript", "js", "sh", "py"]
        var scanned: Set<String> = []
        for folder in ["App/Sources", "FinderSync", "Packages/MacEaseKit/Sources"] {
            let files = try XCTUnwrap(
                FileManager.default.enumerator(at: root.appending(path: folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where extensions.contains(file.pathExtension) {
                scanned.insert(file.lastPathComponent)
                let text = try String(contentsOf: file, encoding: .utf8)
                let scriptsFinder = text.contains(addressesFinder)
                for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let place = "\(file.lastPathComponent):\(index + 1)"
                    XCTAssertFalse(line.contains(windowWrites), "\(place) moves another app's window: \(line)")
                    XCTAssertFalse(scriptsFinder && line.contains(frameWrites), "\(place) sets a Finder frame: \(line)")
                }
            }
        }
        for expected in ["FinderWindowTracker.swift", "FinderSelectionReader.swift", "FinderSyncExtension.swift"] {
            XCTAssertTrue(scanned.contains(expected), "\(expected) was not scanned")
        }
    }

    // Side-by-side screens at 1x or 2x.
    private struct Layout {
        let scale: CGFloat
        var screen = CGRect.zero
        var window = CGRect.zero
        var paneWidth: CGFloat = 0

        init(_ random: inout SeededRandom) {
            scale = CGFloat(1 + random.next() % 2)
            var frames: [CGRect] = []
            var visible: [CGRect] = []
            var x = value(&random, -3000...0)
            for _ in 0...(random.next() % 3) {
                let frame = CGRect(
                    x: x, y: value(&random, -400...400), width: value(&random, 800...3000),
                    height: value(&random, 600...1600))
                frames.append(frame)
                let dock = value(&random, 0...90)
                let side = random.next() % 3
                visible.append(
                    CGRect(
                        x: frame.minX + (side == 1 ? dock : 0), y: frame.minY + (side == 0 ? dock : 0),
                        width: frame.width - (side == 0 ? 0 : dock),
                        height: frame.height - value(&random, 24...40) - (side == 0 ? dock : 0)))
                x = frame.maxX
            }
            let index = Int(random.next() % UInt64(visible.count))
            let home = visible[index]
            if random.next() % 5 == 0 {
                // Native full screen.
                window = frames[index]
            } else {
                let width = value(&random, 300...3200)
                let height = value(&random, 300...(home.height + 200))
                window = CGRect(
                    x: value(&random, (home.minX - width * 0.6)...(home.maxX - width * 0.4)),
                    y: value(&random, (home.minY - height * 0.5)...(home.maxY - height * 0.5)), width: width,
                    height: height)
            }
            let window = window
            let chosen = frames.indices.max { lhs, rhs in
                Self.overlap(frames[lhs], window) < Self.overlap(frames[rhs], window)
            }
            screen = visible[chosen ?? 0]
            paneWidth = value(&random, 100...2000)
        }

        func value(_ random: inout SeededRandom, _ range: ClosedRange<CGFloat>) -> CGFloat {
            (CGFloat.random(in: range, using: &random) * scale).rounded() / scale
        }

        private static func overlap(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
            let shared = lhs.intersection(rhs)
            return shared.isNull ? 0 : shared.width * shared.height
        }
    }
}
