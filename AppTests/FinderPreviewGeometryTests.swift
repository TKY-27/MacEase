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
