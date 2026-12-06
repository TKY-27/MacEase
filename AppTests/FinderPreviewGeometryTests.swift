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

    func testFullScreenOverlayClampsWidth() {
        for (proposed, expected) in [(100.0, 280.0), (360.0, 360.0), (2000.0, 800.0)] {
            let pane = FinderPreviewGeometry.placement(window: screen, screen: screen, width: proposed, dock: .inset)
            XCTAssertEqual(pane.frame, CGRect(x: 1600 - expected, y: 30, width: expected, height: 950))
            let width = FinderPreviewGeometry.resize(placement: pane, screen: screen, delta: -60)
            XCTAssertEqual(width, min(800, expected + 60))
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
