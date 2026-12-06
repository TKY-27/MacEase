import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    func testDraggingAnArrowEndpointFollowsThePointerUnderRotationAndFlip() async throws {
        let model = try await photoModel()
        model.category = .markup
        model.change {
            $0.photo.geometry.quarterTurns = 1
            $0.photo.geometry.flipHorizontal = true
        }
        model.insert(.arrow)
        guard case .line(let from, let to, true, _, _) = model.selectedOverlay?.mark else {
            return XCTFail("no selected arrow")
        }
        let size = CGSize(width: 400, height: 300)
        let overlay = EditorMarkupOverlay(model: model)
        let output = model.outputPoint(to)
        let grab = CGPoint(x: output.x * size.width + 3, y: output.y * size.height - 2)
        guard case .endpoint(let id, let mark, from: false) = overlay.target(at: grab, size: size) else {
            return XCTFail("the arrowhead handle isn't where it is drawn")
        }
        let target = CGPoint(x: 320, y: 60)
        let drag = model.beginInteraction()
        model.moveEndpoint(id, of: mark, from: false, to: CGPoint(x: 300 / size.width, y: 80 / size.height), in: drag)
        model.moveEndpoint(
            id, of: mark, from: false, to: CGPoint(x: target.x / size.width, y: target.y / size.height), in: drag)
        model.endInteraction(drag)
        guard case .line(let movedFrom, let moved, true, _, _) = model.selectedOverlay?.mark else {
            return XCTFail("the arrow is no longer selected")
        }
        let landed = model.outputPoint(moved)
        XCTAssertEqual(landed.x * size.width, target.x, accuracy: 1)
        XCTAssertEqual(landed.y * size.height, target.y, accuracy: 1)
        XCTAssertEqual(movedFrom, from, "the other end stays")
        model.undo()
        guard case .line(_, let restored, _, _, _) = model.selectedOverlay?.mark else { return XCTFail("no arrow") }
        XCTAssertEqual(restored, to, "the drag is one Undo step")
    }
}
