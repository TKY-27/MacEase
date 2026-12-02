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
        XCTAssertEqual(split.restoring(window, current: split.finder), window)
    }

    func testSettledWindowUsesVisibleSideAfterDragAndReservesSpaceAfterZoom() {
        let moved = CGRect(x: 760, y: 80, width: 840, height: 720)
        let switched = FinderPreviewGeometry.attach(window: moved, screen: screen, width: 360, currentDock: .right)
        XCTAssertEqual(switched.finder, moved)
        XCTAssertEqual(switched.dock, .left)
        let zoomed = FinderPreviewGeometry.attach(window: screen, screen: screen, width: 360, currentDock: .right)
        XCTAssertEqual(zoomed.finder, CGRect(x: 0, y: 30, width: 1240, height: 950))
        XCTAssertEqual(zoomed.restoring(screen, current: zoomed.finder), screen)
    }

    func testSmallDisplayGivesFinderItsFloorAndPaneTheRemainder() {
        let window = CGRect(x: 0, y: 0, width: 800, height: 600)
        let split = FinderPreviewGeometry.attach(window: window, screen: window, width: 360)
        let pane = FinderPreviewGeometry.placement(window: split.finder, screen: window, width: 360, dock: split.dock)
        XCTAssertEqual(split.finder.width, 600)
        XCTAssertEqual(pane.frame, CGRect(x: 600, y: 0, width: 200, height: 600))
    }

    func testRestorationPreservesDragAndLeavesUserResizeAlone() {
        let original = CGRect(x: 100, y: 30, width: 1200, height: 800)
        let split = FinderPreviewGeometry.attach(window: original, screen: screen, width: 360)
        let moved = split.finder.offsetBy(dx: -60, dy: 120)
        XCTAssertEqual(split.restoring(original, current: moved), original.offsetBy(dx: -60, dy: 120))
        XCTAssertNil(split.restoring(original, current: moved.insetBy(dx: 0, dy: 1)))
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
}
