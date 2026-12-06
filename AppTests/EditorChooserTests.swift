import UniformTypeIdentifiers
import XCTest

@testable import MacEase

@MainActor
final class EditorChooserTests: XCTestCase {
    func testVideoChooserAcceptsMatroska() throws {
        let matroska = try XCTUnwrap(UTType(filenameExtension: "mkv"))
        XCTAssertTrue(MediaEditorModel.videoTypes.contains { matroska.conforms(to: $0) })
    }
}
