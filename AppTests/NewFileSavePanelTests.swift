import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import MacEase

@MainActor
final class NewFileSavePanelTests: XCTestCase {
    func testTakenNamesAreRefusedWithFoundationsMessageBeforeReplace() throws {
        let folder = try makeTemporaryFolder()
        try Data("kept".utf8).write(to: folder.appending(path: "Report.txt"))
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "Dangling.txt"), withDestinationURL: folder.appending(path: "missing"))
        let types = [UTType.plainText]

        let taken = try XCTUnwrap(NewFileSavePanel.takenNameError("Report", in: folder, contentTypes: types))
        XCTAssertEqual(taken.code, .fileWriteFileExists)
        XCTAssertEqual(taken.userInfo[NSFilePathErrorKey] as? String, folder.appending(path: "Report.txt").path)
        XCTAssertTrue(taken.localizedDescription.contains("Report.txt"), taken.localizedDescription)
        XCTAssertEqual((taken as NSError).localizedRecoverySuggestion, "Choose another name.")
        XCTAssertNotNil(
            NewFileSavePanel.takenNameError("Report.txt", in: folder, contentTypes: types), "typed extension")
        XCTAssertNotNil(
            NewFileSavePanel.takenNameError("Dangling", in: folder, contentTypes: types), "a dangling link counts")
        XCTAssertNil(NewFileSavePanel.takenNameError("Report 2", in: folder, contentTypes: types))
        XCTAssertNil(
            NewFileSavePanel.takenNameError("Report", in: folder, contentTypes: []), "archive members keep their name")
        XCTAssertEqual(try String(contentsOf: folder.appending(path: "Report.txt"), encoding: .utf8), "kept")
    }

    func testThePanelSaysOneThingAndAcceptsFreeNames() throws {
        let folder = try makeTemporaryFolder()
        let save = NewFileSavePanel(suggestedName: "Report.txt", contentType: .plainText)
        XCTAssertEqual(save.panel.message, "Existing files are never replaced. Choose a name that isn’t taken.")
        XCTAssertEqual(save.panel.nameFieldStringValue, "Report.txt")
        XCTAssertEqual(save.panel.allowedContentTypes, [.plainText])
        save.panel.directoryURL = folder
        XCTAssertEqual(save.panel(save.panel, userEnteredFilename: "Report", confirmed: true), "Report")
        XCTAssertEqual(
            save.panel(save.panel, userEnteredFilename: "Rep", confirmed: false), "Rep", "typing is not judged")
    }
}
