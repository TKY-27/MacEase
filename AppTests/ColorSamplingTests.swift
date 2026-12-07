import AppKit
import XCTest

@testable import MacEase

@MainActor
final class ColorSamplingTests: XCTestCase {
    func testFormatsRedInEveryNotation() throws {
        let red = try XCTUnwrap(SampledColor(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)))
        XCTAssertEqual(red.hex, "#FF0000")
        XCTAssertEqual(red.rgb, "rgb(255, 0, 0)")
        XCTAssertEqual(red.hsl, "hsl(0, 100%, 50%)")
    }

    func testFormatsGreyBlueAndEdgeValues() {
        XCTAssertEqual(SampledColor(red: 128, green: 128, blue: 128).hsl, "hsl(0, 0%, 50%)")
        XCTAssertEqual(SampledColor(red: 0, green: 0, blue: 0).hex, "#000000")
        XCTAssertEqual(SampledColor(red: 255, green: 255, blue: 255).hsl, "hsl(0, 0%, 100%)")
        XCTAssertEqual(SampledColor(red: 0, green: 0, blue: 255).hsl, "hsl(240, 100%, 50%)")
        XCTAssertEqual(SampledColor(red: 255, green: 0, blue: 128).hsl, "hsl(330, 100%, 50%)")
        XCTAssertEqual(SampledColor(red: 18, green: 52, blue: 86).hex, "#123456")
    }

    func testDisplayP3RedClampsIntoSRGB() throws {
        let p3 = try XCTUnwrap(SampledColor(NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)))
        XCTAssertEqual(p3.hex, "#FF0000")
    }

    func testPickCopiesHexAndOffersOtherFormatsOnlyAfterward() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("MacEaseColorSamplingTests-\(UUID())"))
        defer { pasteboard.releaseGlobally() }
        var banners: [[String]] = []
        let sampling = ColorSampling(pasteboard: pasteboard) { banners.append([$0, $1]) }
        XCTAssertEqual(sampling.menuItems().map(\.title), ["Pick Color from Screen"])
        sampling.record(SampledColor(red: 255, green: 0, blue: 0))
        XCTAssertEqual(banners, [["Copied as HEX", "#FF0000"]], "the pick says what was copied, in which format")
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
        XCTAssertEqual(pasteboard.string(forType: .string), "#FF0000")
        let items = sampling.menuItems()
        XCTAssertEqual(items.map(\.title), ["Pick Color from Screen", "Last Color: #FF0000"])
        let formats = try XCTUnwrap(items.last?.submenu?.items)
        XCTAssertEqual(formats.map(\.title), ["Copy as HEX", "Copy as RGB", "Copy as HSL"])
        let rgb = try XCTUnwrap(formats[1] as? ClosureMenuItem)
        _ = rgb.target?.perform(rgb.action, with: rgb)
        XCTAssertEqual(pasteboard.string(forType: .string), "rgb(255, 0, 0)")
        XCTAssertEqual(pasteboard.pasteboardItems?.count, 1)
        XCTAssertEqual(banners.last, ["Copied as RGB", "rgb(255, 0, 0)"])
    }
}
