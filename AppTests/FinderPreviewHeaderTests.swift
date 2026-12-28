import AppKit
import Engine
import MenuCatalog
import XCTest

@testable import MacEase

@MainActor
final class FinderPreviewHeaderTests: XCTestCase {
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

    private let screen = CGRect(x: -6_000, y: 0, width: 1_600, height: 1_000)

    private func makeCoordinator() throws -> FinderPreviewCoordinator {
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.finderPreviewEnabled = true
        let reader = FinderSelectionReader(
            requestConsent: { _ in nil }, readSelection: { .success(.init(windowID: 0, urls: [])) })
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: try makeTemporaryFolder()),
            storageBar: FinderStorageBar(readsStatusBar: { true }), reader: reader, isTrusted: { true },
            finderIsFrontmost: { true }, frontWindowMatches: { false })
        addTeardownBlock { @MainActor in coordinator.stop() }
        return coordinator
    }

    private func visiblePanel() throws -> NSWindow {
        try XCTUnwrap(NSApp.windows.first { $0 is FinderPreviewPanel && $0.isVisible && screen.contains($0.frame) })
    }

    func testExteriorPanesCollapseTowardFinderAndReopenOnTheSameSide() throws {
        let coordinator = try makeCoordinator()
        for (x, side) in [(100, FinderPreviewGeometry.Dock.right), (600, .left)] {
            let frame = CGRect(x: screen.minX + CGFloat(x), y: 80, width: 900, height: 720)
            let target = FinderWindowTracker.Target(id: 1, frame: frame, screen: screen, visible: true)
            coordinator.followTrackedWindow(target)
            let panel = try visiblePanel()
            let full = panel.frame
            XCTAssertEqual(coordinator.state.mode, .automatic)
            XCTAssertEqual(coordinator.state.dock, side)
            XCTAssertFalse(coordinator.state.showsTab)
            coordinator.tuck(true)
            XCTAssertTrue(coordinator.state.showsTab)
            XCTAssertEqual(coordinator.state.mode, .collapsed)
            let tabX = side == .right ? frame.maxX : frame.minX - 28
            XCTAssertEqual(panel.frame, CGRect(x: tabX, y: 404, width: 28, height: 72))
            XCTAssertFalse(panel.frame.intersects(frame))
            coordinator.followTrackedWindow(target)
            XCTAssertEqual(panel.frame.size, FinderPreviewGeometry.tabSize)
            coordinator.tuck(false)
            XCTAssertEqual(coordinator.state.mode, .automatic)
            XCTAssertFalse(coordinator.state.showsTab)
            XCTAssertEqual(panel.frame, full)
        }
    }

    func testExplicitOverlayExpiresWhenMinimumExteriorWidthReturns() throws {
        let coordinator = try makeCoordinator()
        let maximized = FinderWindowTracker.Target(id: 1, frame: screen, screen: screen, visible: true)
        coordinator.followTrackedWindow(maximized)
        let panel = try visiblePanel()
        XCTAssertEqual(coordinator.state.mode, .automatic)
        XCTAssertEqual(coordinator.state.dock, .inset)
        XCTAssertTrue(coordinator.state.showsTab)
        XCTAssertEqual(panel.frame, CGRect(x: screen.maxX - 28, y: 464, width: 28, height: 72))
        coordinator.tuck(false)
        let full = panel.frame
        XCTAssertEqual(coordinator.state.mode, .expanded)
        XCTAssertGreaterThanOrEqual(full.width, 280)
        XCTAssertEqual(full.height, screen.height)
        XCTAssertEqual(full.maxX, screen.maxX)
        coordinator.tuck(true)
        XCTAssertEqual(panel.frame.size, FinderPreviewGeometry.tabSize)
        XCTAssertEqual(panel.frame.maxX, full.maxX)
        XCTAssertFalse(panel.isKeyWindow)
        coordinator.followTrackedWindow(maximized)
        XCTAssertEqual(coordinator.state.mode, .collapsed)
        XCTAssertEqual(panel.frame.size, FinderPreviewGeometry.tabSize)
        coordinator.tuck(false)
        XCTAssertEqual(panel.frame, full)
        var narrower = screen
        narrower.size.width -= 280
        coordinator.followTrackedWindow(.init(id: 1, frame: narrower, screen: screen, visible: true))
        XCTAssertEqual(coordinator.state.mode, .automatic)
        XCTAssertEqual(panel.frame.minX, narrower.maxX)
        XCTAssertEqual(panel.frame.width, 280)
        coordinator.followTrackedWindow(maximized)
        XCTAssertTrue(coordinator.state.showsTab)
        XCTAssertEqual(panel.frame.size, FinderPreviewGeometry.tabSize)
    }

    func testAutomaticExteriorTabAndWindowSwitchResetBothOverrides() throws {
        let coordinator = try makeCoordinator()
        let tight = screen.insetBy(dx: 80, dy: 120)
        coordinator.followTrackedWindow(.init(id: 1, frame: tight, screen: screen, visible: true))
        let panel = try visiblePanel()
        XCTAssertTrue(coordinator.state.showsTab)
        XCTAssertEqual(panel.frame.minX, tight.maxX)
        XCTAssertEqual(panel.frame.size, FinderPreviewGeometry.tabSize)
        coordinator.tuck(false)
        XCTAssertEqual(coordinator.state.dock, .inset)
        XCTAssertEqual(panel.frame.maxX, tight.maxX)
        XCTAssertGreaterThanOrEqual(panel.frame.width, 280)
        coordinator.followTrackedWindow(.init(id: 2, frame: screen, screen: screen, visible: true))
        XCTAssertEqual(coordinator.state.mode, .automatic)
        XCTAssertTrue(coordinator.state.showsTab)
        let roomy = CGRect(x: screen.minX, y: 100, width: 900, height: 700)
        coordinator.followTrackedWindow(.init(id: 2, frame: roomy, screen: screen, visible: true))
        coordinator.tuck(true)
        XCTAssertTrue(coordinator.state.showsTab)
        coordinator.followTrackedWindow(.init(id: 3, frame: roomy, screen: screen, visible: true))
        XCTAssertEqual(coordinator.state.mode, .automatic)
        XCTAssertFalse(coordinator.state.showsTab)
        XCTAssertEqual(panel.frame.height, roomy.height)
    }
}
