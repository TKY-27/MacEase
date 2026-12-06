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

    func testOpeningAndDraggingDividerKeepOriginalFootprint() {
        let window = CGRect(x: 160, y: 80, width: 1200, height: 720)
        let split = FinderPreviewGeometry.attach(window: window, screen: screen, width: 360)
        XCTAssertEqual(split.finder, CGRect(x: 160, y: 80, width: 840, height: 720))
        let pane = FinderPreviewGeometry.placement(window: split.finder, screen: screen, width: 360, dock: split.dock)
        XCTAssertEqual(pane.frame, CGRect(x: 1000, y: 80, width: 360, height: 720))
        let (resized, width) = FinderPreviewGeometry.resize(
            window: split.finder, placement: pane, screen: screen, delta: -80)
        XCTAssertEqual(resized, CGRect(x: 160, y: 80, width: 760, height: 720))
        XCTAssertEqual(width, 440)
        let (floor, maximum) = FinderPreviewGeometry.resize(
            window: split.finder, placement: pane, screen: screen, delta: -800)
        XCTAssertEqual(floor.width, 600)
        XCTAssertEqual(maximum, 600)
    }

    func testNarrowFinderGrowsOnAvailableSideWithoutMoving() {
        let screen = self.screen.offsetBy(dx: -1600, dy: 0)
        for (x, dock, paneX) in [(-1550.0, FinderPreviewGeometry.Dock.right, -790.0), (-760.0, .left, -1120.0)] {
            let window = CGRect(x: x, y: 50, width: 760, height: 820)
            let split = FinderPreviewGeometry.attach(window: window, screen: screen, width: 360)
            XCTAssertEqual(split.finder, window)
            XCTAssertEqual(split.dock, dock)
            let pane = FinderPreviewGeometry.placement(window: window, screen: screen, width: 360, dock: split.dock)
            XCTAssertEqual(pane.frame, CGRect(x: paneX, y: 50, width: 360, height: 820))
            if dock == .left {
                let (resized, width) = FinderPreviewGeometry.resize(
                    window: window, placement: pane, screen: screen, delta: 60)
                XCTAssertEqual(resized, CGRect(x: -700, y: 50, width: 700, height: 820))
                XCTAssertEqual(width, 420)
            }
        }
    }

    func testGrowthMovesFinderOnlyAsFarAsScreenRequires() {
        let screen = CGRect(x: 0, y: 30, width: 1100, height: 800)
        let window = CGRect(x: 140, y: 50, width: 740, height: 600)
        let split = FinderPreviewGeometry.attach(window: window, screen: screen, width: 360)
        XCTAssertEqual(split.finder, CGRect(x: 0, y: 50, width: 740, height: 600))
        XCTAssertEqual(split.dock, .right)
        XCTAssertEqual(reservation(window, split).restoring(split.finder), window)
    }

    func testSettledWindowUsesVisibleSideAfterDragAndReservesSpaceAfterZoom() {
        let moved = CGRect(x: 760, y: 80, width: 840, height: 720)
        let held = FinderPreviewGeometry.Reservation(
            finder: 1, window: 7, original: moved.insetBy(dx: -180, dy: 0), applied: moved, dock: .right)
        let switched = FinderPreviewGeometry.reserve(
            held, finder: 1, window: 7, current: moved, screen: screen, width: 360)
        XCTAssertEqual(switched.applied, moved)
        XCTAssertEqual(switched.dock, .left)
        XCTAssertEqual(switched.original, held.original)
        let zoomed = FinderPreviewGeometry.reserve(
            held, finder: 1, window: 7, current: screen, screen: screen, width: 360)
        XCTAssertEqual(zoomed.applied, CGRect(x: 0, y: 30, width: 1240, height: 950))
        XCTAssertEqual(zoomed.restoring(zoomed.applied), screen)
    }

    func testSmallDisplayGivesFinderItsFloorAndPaneTheRemainder() {
        let window = CGRect(x: 0, y: 0, width: 800, height: 600)
        let split = FinderPreviewGeometry.attach(window: window, screen: window, width: 360)
        let pane = FinderPreviewGeometry.placement(window: split.finder, screen: window, width: 360, dock: split.dock)
        XCTAssertEqual(split.finder.width, 600)
        XCTAssertEqual(pane.frame, CGRect(x: 600, y: 0, width: 200, height: 600))
    }

    func testRestorationPreservesDragAndLeavesUserWidthResizeAlone() {
        let original = CGRect(x: 100, y: 30, width: 1200, height: 800)
        let split = FinderPreviewGeometry.attach(window: original, screen: screen, width: 360)
        let moved = split.finder.offsetBy(dx: -60, dy: 120)
        XCTAssertEqual(reservation(original, split).restoring(moved), original.offsetBy(dx: -60, dy: 120))
        XCTAssertNil(reservation(original, split).restoring(moved.insetBy(dx: 1, dy: 0)))
    }

    func testHeightOnlyResizeStillReturnsReservedWidth() {
        let original = CGRect(x: 100, y: 100, width: 1300, height: 600)
        let split = FinderPreviewGeometry.attach(window: original, screen: screen, width: 360)
        XCTAssertEqual(split.finder, CGRect(x: 100, y: 100, width: 940, height: 600))
        let taller = CGRect(x: 100, y: 50, width: 940, height: 650)
        XCTAssertEqual(reservation(original, split).restoring(taller), CGRect(x: 100, y: 50, width: 1300, height: 650))
        let shifted = FinderPreviewGeometry.Reservation(
            finder: 1, window: 7, original: CGRect(x: 100, y: 100, width: 1300, height: 600),
            applied: CGRect(x: 460, y: 100, width: 940, height: 600), dock: .left)
        XCTAssertEqual(
            shifted.restoring(CGRect(x: 400, y: 80, width: 940, height: 700)),
            CGRect(x: 40, y: 80, width: 1300, height: 700))
    }

    func testFailedPositionWriteKeepsAcceptedSizeRestorable() {
        let original = CGRect(x: 100, y: 100, width: 750, height: 600)
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 900)
        var finder = original
        let planned = FinderPreviewGeometry.reserve(
            nil, finder: 1, window: 7, current: finder, screen: screen, width: 360)
        XCTAssertEqual(planned.applied, CGRect(x: 0, y: 100, width: 640, height: 600))
        let accepted = Self.commit(planned, to: &finder, failing: .origin)
        XCTAssertEqual(finder.size, planned.applied.size)
        XCTAssertEqual(accepted.applied, finder)
        XCTAssertEqual(accepted.restoring(finder), original)
    }

    func testReservationSurvivesLostAccessWithoutShrinkingTwice() throws {
        let original = CGRect(x: 100, y: 100, width: 1300, height: 600)
        var finder = original
        let first = FinderPreviewGeometry.reserve(
            nil, finder: 1, window: 7, current: finder, screen: screen, width: 360)
        let accepted = Self.commit(first, to: &finder, failing: nil)
        // Refused restore; record read back later.
        let saved = try JSONDecoder().decode(
            [FinderPreviewGeometry.Reservation].self, from: JSONEncoder().encode([accepted]))
        let adopted = FinderPreviewGeometry.reserve(
            saved.first, finder: 1, window: 7, current: finder, screen: screen, width: 360)
        XCTAssertEqual(adopted.applied, finder)
        XCTAssertEqual(adopted.restoring(finder), original)
        let otherFinder = FinderPreviewGeometry.reserve(
            saved.first, finder: 2, window: 7, current: finder, screen: screen, width: 360)
        XCTAssertEqual(otherFinder.original, finder)
    }

    func testFirstPlacementStaysOnTheChosenDisplayWhenFinderSpansTwo() {
        let cases: [(CGRect, CGRect, CGRect, FinderPreviewGeometry.Dock)] = [
            (
                CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: 770, y: 100, width: 1000, height: 600),
                CGRect(x: 770, y: 100, width: 640, height: 600), .left
            ),
            (
                CGRect(x: -1440, y: 0, width: 1440, height: 900), CGRect(x: -670, y: 100, width: 1000, height: 600),
                CGRect(x: -670, y: 100, width: 640, height: 600), .left
            ),
            (
                CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: -330, y: 100, width: 1000, height: 600),
                CGRect(x: 0, y: 100, width: 640, height: 600), .right
            ),
        ]
        for (screen, window, finder, dock) in cases {
            let planned = FinderPreviewGeometry.reserve(
                nil, finder: 1, window: 7, current: window, screen: screen, width: 360)
            XCTAssertEqual(planned.applied, finder, "\(window)")
            XCTAssertEqual(planned.dock, dock, "\(window)")
            let pane = FinderPreviewGeometry.placement(window: finder, screen: screen, width: 360, dock: dock)
            XCTAssertTrue(FinderPreviewGeometry.fits(pane.frame, on: screen), "\(pane.frame)")
            XCTAssertEqual(planned.restoring(finder), window)
        }
    }

    func testFullScreenOverlayClampsWidthAndPreservesFinder() {
        for (proposed, expected) in [(100.0, 280.0), (360.0, 360.0), (2000.0, 800.0)] {
            let pane = FinderPreviewGeometry.placement(window: screen, screen: screen, width: proposed, dock: .inset)
            XCTAssertEqual(pane.frame, CGRect(x: 1600 - expected, y: 30, width: expected, height: 950))
            let (finder, width) = FinderPreviewGeometry.resize(
                window: screen, placement: pane, screen: screen, delta: -60)
            XCTAssertEqual(finder, screen)
            XCTAssertEqual(width, min(800, expected + 60))
        }
    }

    func testGeneratedLayoutsGiveBackEveryPointTaken() throws {
        for seed in UInt64(1)...2_000 {
            var random = SeededRandom(seed: seed)
            let layout = Layout(&random)
            let window = layout.window
            var finder = window
            let failing = [Write.size, .origin, nil, nil, nil][Int(random.next() % 5)]
            let planned = FinderPreviewGeometry.reserve(
                nil, finder: 1, window: 7, current: finder, screen: layout.screen, width: layout.paneWidth)
            var held = Self.commit(planned, to: &finder, failing: failing)
            if failing == nil {
                let pane = FinderPreviewGeometry.placement(
                    window: finder, screen: layout.screen, width: layout.paneWidth, dock: held.dock)
                XCTAssertTrue(
                    FinderPreviewGeometry.fits(pane.frame, on: layout.screen), "seed \(seed) left the screen")
            }
            if random.next() % 3 == 0 {
                // Access lost; record read back later.
                let saved = try JSONDecoder().decode(
                    FinderPreviewGeometry.Reservation.self, from: JSONEncoder().encode(held))
                let adopted = FinderPreviewGeometry.reserve(
                    saved, finder: 1, window: 7, current: finder, screen: layout.screen, width: layout.paneWidth)
                if failing == nil { XCTAssertEqual(adopted.applied, finder, "seed \(seed) shrank twice") }
                held = Self.commit(adopted, to: &finder, failing: nil)
            }
            var expected = window
            let action = random.next() % 4
            let delta = layout.value(&random, 20...300)
            switch action {
            case 1:
                finder.origin.x -= delta
                finder.origin.y += delta / 2
                expected = expected.offsetBy(dx: -delta, dy: delta / 2)
            case 2:
                finder.size.height += delta
                finder.origin.y -= delta
                expected.size.height += delta
                expected.origin.y -= delta
            case 3:
                finder.size.width += delta
            default: break
            }
            let resizedByUser = finder
            if let restored = held.restoring(finder) { finder = restored }
            if action == 3 {
                XCTAssertEqual(finder, resizedByUser, "seed \(seed) undid a user resize")
            } else {
                XCTAssertEqual(finder, expected, "seed \(seed) did not return Finder's frame")
            }
        }
    }

    private func reservation(
        _ original: CGRect, _ split: FinderPreviewGeometry.Split
    ) -> FinderPreviewGeometry.Reservation {
        .init(finder: 1, window: 7, original: original, applied: split.finder, dock: split.dock)
    }

    enum Write { case size, origin }

    struct WriteRefused: Error {}

    // Mirrors FinderWindowTracker.commit against a simulated window.
    static func commit(
        _ planned: FinderPreviewGeometry.Reservation, to finder: inout CGRect, failing: Write?
    ) -> FinderPreviewGeometry.Reservation {
        var accepted = planned
        accepted.applied = finder
        do {
            try FinderPreviewGeometry.write(
                planned.applied, over: &accepted.applied,
                size: { size in
                    guard failing != .size else { throw WriteRefused() }
                    finder.size = size
                },
                origin: { origin in
                    guard failing != .origin else { throw WriteRefused() }
                    finder.origin = origin
                })
        } catch {
            XCTAssertNotNil(failing, "\(error)")
        }
        return accepted
    }

    // Side-by-side screens at 1x or 2x.
    private struct Layout {
        let scale: CGFloat
        var visible: [CGRect] = []
        var screen = CGRect.zero
        var window = CGRect.zero
        var paneWidth: CGFloat = 0

        init(_ random: inout SeededRandom) {
            scale = CGFloat(1 + random.next() % 2)
            var frames: [CGRect] = []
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
            let home = visible[Int(random.next() % UInt64(visible.count))]
            let width = value(&random, 300...3200)
            let height = value(&random, 300...home.height)
            window = CGRect(
                x: value(&random, (home.minX - width * 0.6)...(home.maxX - width * 0.4)),
                y: home.maxY - height - value(&random, 0...(home.height - height)), width: width, height: height)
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

private struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
