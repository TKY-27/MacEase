import Foundation
import XCTest

@testable import MacEase

final class PreviewLineStartTests: XCTestCase {
    func testLineStartsKeepUTF16OffsetsAndMixedLineEndings() throws {
        let cases: [(String, [Int])] = [
            ("", [0]), ("a", [0]), ("\r", [0, 1]), ("\n", [0, 1]), ("\r\n", [0, 2]),
            ("\r\r", [0, 1, 2]), ("\n\r", [0, 1, 2]), ("\n\n", [0, 1, 2]),
            ("\r\r\n\n\rX", [0, 1, 3, 4, 5]),
            ("😀\re\u{0301}\r\n字\n", [0, 3, 7, 9]),
            ("😀e\u{0301}\r", [0, 5]),
        ]
        for (text, expected) in cases {
            let rendering = try PreviewTextRendering.make(
                source: PreviewTextSource(bytes: Data(text.utf8), truncated: false),
                encoding: .utf8, rich: false, kind: .text,
                url: URL(fileURLWithPath: "/preview.txt"), restricted: false)
            XCTAssertEqual(rendering.text, text)
            XCTAssertEqual(rendering.lineStarts, expected, text.debugDescription)
        }
    }
}
