import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    func testDragsWithAnInkToolNeverMoveARedactionEvenWhenTheBudgetIsSpent() async throws {
        let model = try await photoModel()
        model.category = .markup
        let rect = EditCrop(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        _ = try XCTUnwrap(model.addOverlay(.redaction(rect: rect, style: .solid)))
        let size = CGSize(width: 400, height: 300)
        let overlay = EditorMarkupOverlay(model: model)
        let starts = [CGPoint(x: 200, y: 150), CGPoint(x: 160, y: 120), CGPoint(x: 300, y: 250)]
        guard case .handle = overlay.target(at: starts[1], size: size) else {
            return XCTFail("the second start is the mask's corner handle")
        }

        for spent in [false, true] {
            if spent { spendStrokeBudget(model, leaving: 0) }
            for ruler in [false, true] {
                if ruler != (model.ruler != nil) { model.toggleRuler() }
                for tool in [MarkupTool.pen, .marker, .pencil, .eraser] {
                    model.markupTool = tool
                    for start in starts {
                        let before = model.values
                        let started = overlay.begin(at: start, size: size)
                        if let token = started.interaction { model.endInteraction(token) }
                        let context = "\(tool), spent \(spent), ruler \(ruler), from \(start)"
                        switch started {
                        case .inking: XCTAssertNotEqual(tool, .eraser, context)
                        case .erasing: XCTAssertEqual(tool, .eraser, context)
                        default: XCTFail("an ink drag became \(started): \(context)")
                        }
                        XCTAssertEqual(model.values, before, context)
                    }
                }
            }
        }
        XCTAssertEqual(model.markupOverlays.first?.mark, .redaction(rect: rect, style: .solid))
        XCTAssertNotNil(model.inkUnavailableReason)
    }
}
