import XCTest

@testable import MacEase

@MainActor
final class FinderMenuNoteTests: XCTestCase {
    func testDownloadNoteDescribesBothFolderContexts() throws {
        let key = "One selected folder or folder background."
        XCTAssertEqual(FinderMenuSettingsView.mediaDownloadNote, key)
        let path = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj"))
        let japanese = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(
            japanese.localizedString(forKey: key, value: nil, table: nil),
            "フォルダを1つ選択したとき、またはフォルダ内の余白を右クリックしたときに表示されます。")
    }
}
