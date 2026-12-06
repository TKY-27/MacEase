import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    func testSelectedRedactionChangesStyleInPlaceAsOneUndoStep() async throws {
        let model = try await videoModel()
        model.category = .markup
        model.seek(0.5)
        let rect = EditCrop(x: 0.2, y: 0.2, width: 0.3, height: 0.3)
        let id = try XCTUnwrap(model.addOverlay(.redaction(rect: rect, style: .mosaic)))
        model.setOverlayRange(id, start: 0.25, end: 1.5)
        let ranged = try XCTUnwrap(model.selectedTimedOverlay)
        XCTAssertEqual(model.activeRedactionStyle, .mosaic)

        model.setActiveRedactionStyle(.solid)
        let restyled = try XCTUnwrap(model.selectedTimedOverlay)
        XCTAssertEqual(restyled.overlay.mark, .redaction(rect: rect, style: .solid))
        XCTAssertEqual(restyled.start, ranged.start)
        XCTAssertEqual(restyled.end, ranged.end)
        XCTAssertEqual(model.activeRedactionStyle, .solid)
        XCTAssertEqual(model.redactionStyle, .mosaic, "the next mask keeps the tool's style")
        model.undo()
        XCTAssertEqual(model.selectedTimedOverlay, ranged, "one Undo step")

        model.selectOverlay(nil)
        model.setActiveRedactionStyle(.blur)
        XCTAssertEqual(model.redactionStyle, .blur)
        XCTAssertEqual(model.selectedTimedOverlay, nil)
        XCTAssertEqual(model.markupOverlays.first?.mark, .redaction(rect: rect, style: .mosaic))
    }
}
