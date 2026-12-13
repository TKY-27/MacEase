import AppKit
import Engine
import MenuCatalog
import XCTest

@testable import MacEase

@MainActor
final class FinderPreviewHeaderTests: XCTestCase {
    func testTuckedPaneIsATabCentredOnFindersEdge() {
        let pane = FinderPreviewGeometry.Placement(frame: CGRect(x: 1140, y: 80, width: 360, height: 720), dock: .inset)
        let tab = FinderPreviewGeometry.tucked(pane)
        XCTAssertEqual(tab.frame, CGRect(x: 1472, y: 404, width: 28, height: 72))
        XCTAssertEqual(tab.dock, .inset)
        let short = FinderPreviewGeometry.Placement(frame: CGRect(x: 0, y: 0, width: 300, height: 40), dock: .inset)
        XCTAssertEqual(FinderPreviewGeometry.tucked(short).frame.height, 40, "never taller than the pane")
    }

    func testFileActionsOfferTheDefaultAppAndTheEditorOnlyForMedia() throws {
        let folder = try makeTemporaryFolder()
        let photo = folder.appending(path: "photo.png")
        let image = try XCTUnwrap(
            CIContext().createCGImage(
                CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8)),
                from: CGRect(x: 0, y: 0, width: 8, height: 8)))
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithURL(photo as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let text = folder.appending(path: "notes.txt")
        try Data("hello".utf8).write(to: text)
        let directory = folder.appending(path: "Album", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)

        let photoActions = try FinderPreviewHeader.FileActions.of(photo)
        XCTAssertEqual(photoActions.editor, .imageEdit)
        XCTAssertEqual(photoActions.application, NSWorkspace.shared.urlForApplication(toOpen: photo))
        XCTAssertNotNil(photoActions.application)
        XCTAssertNil(try FinderPreviewHeader.FileActions.of(text).editor, "text is not edited in MacEase")
        let folderActions = try FinderPreviewHeader.FileActions.of(directory)
        XCTAssertNil(folderActions.application, "folders are already open in Finder")
        XCTAssertNil(folderActions.editor)
        XCTAssertThrowsError(try FinderPreviewHeader.FileActions.of(folder.appending(path: "gone.png")))
    }

    func testOnlyADockedOverlappingPaneShowsTheTab() {
        let state = FinderPreviewState()
        state.dock = .inset
        XCTAssertFalse(state.showsTab)
        state.tucked = true
        XCTAssertTrue(state.showsTab)
        state.dock = .right
        XCTAssertFalse(state.showsTab, "beside Finder the pane never tucks")
        state.dock = .inset
        state.docked = false
        XCTAssertFalse(state.showsTab, "the permission window never tucks")
    }

    func testCollapsingInOverlapModeLeavesATabAndRemembersIt() throws {
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.finderPreviewEnabled = true
        let reader = FinderSelectionReader(
            requestConsent: { _ in nil }, readSelection: { .success(.init(windowID: 0, urls: [])) })
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: try makeTemporaryFolder()),
            storageBar: FinderStorageBar(readsStatusBar: { true }), reader: reader, isTrusted: { true },
            finderIsFrontmost: { true }, frontWindowMatches: { false })
        addTeardownBlock { @MainActor in coordinator.stop() }
        // A stand-in Finder window, off every display.
        let screen = CGRect(x: -6_000, y: 0, width: 1_600, height: 1_000)
        coordinator.followTrackedWindow(.init(id: 1, frame: screen, screen: screen, visible: true))
        let panel = try XCTUnwrap(
            NSApp.windows.first { $0 is FinderPreviewPanel && $0.isVisible && screen.contains($0.frame) })
        XCTAssertEqual(coordinator.state.dock, .inset)
        XCTAssertTrue(coordinator.state.showsTab)
        XCTAssertEqual(panel.frame.size, FinderPreviewGeometry.tabSize)
        coordinator.tuck(false)
        let full = panel.frame
        XCTAssertGreaterThan(full.width, FinderPreviewGeometry.tabSize.width)
        XCTAssertEqual(full.height, screen.height)
        coordinator.tuck(true)
        XCTAssertEqual(panel.frame.size, FinderPreviewGeometry.tabSize)
        XCTAssertEqual(panel.frame.maxX, full.maxX)
        XCTAssertFalse(panel.isKeyWindow)
        coordinator.followTrackedWindow(.init(id: 1, frame: screen, screen: screen, visible: true))
        XCTAssertEqual(panel.frame.size, FinderPreviewGeometry.tabSize, "following Finder keeps it tucked")
        coordinator.tuck(false)
        XCTAssertEqual(panel.frame, full)
    }
}
