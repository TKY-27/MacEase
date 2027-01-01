import AppKit
import MenuCatalog
import XCTest

@testable import MacEase

@MainActor
final class FinderWindowsSettingsTests: XCTestCase {
    func testRightClickShortcutsDefaultToPlainAndKeepIndependentChoices() throws {
        let defaults = try makeIsolatedDefaults()
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.doubleRightClick, .plain)
        XCTAssertEqual(store.holdRightClick, .plain)
        store.doubleRightClick = .off
        store.holdRightClick = .option
        store.finderGestures.size = .large
        store.finderGestures.doubleSpeed = .fast
        store.finderGestures.holdSpeed = .slow
        store.finderGestures[.image][2] = .entry(.imageConvert, "jpeg")
        store.finderGestures[nil][0] = .command(.copyPath, nil)
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.doubleRightClick, .off)
        XCTAssertEqual(restored.holdRightClick, .option)
        XCTAssertEqual(restored.finderGestures, store.finderGestures)
        XCTAssertEqual(restored.finderGestures[.video], FinderGestureSettings.automatic)
        XCTAssertEqual(FinderMenuTrigger(flags: []), .plain)
        XCTAssertEqual(FinderMenuTrigger(flags: [.maskAlternate, .maskAlphaShift]), .option)
        XCTAssertNil(FinderMenuTrigger(flags: [.maskAlternate, .maskCommand]))
        XCTAssertNil(FinderMenuTrigger(flags: .maskControl))
        restored.resetAll()
        let reset = SettingsStore(defaults: defaults)
        XCTAssertEqual(reset.doubleRightClick, .plain)
        XCTAssertEqual(reset.holdRightClick, .plain)
        XCTAssertEqual(reset.finderGestures, FinderGestureSettings())
    }

    func testQuickMenuUsesOnlyTheClickedFileUnlessItIsSelected() throws {
        let first = URL(filePath: "/a.png")
        let second = URL(filePath: "/b.png")
        let third = URL(filePath: "/c.png")
        let file = MenuFile(
            token: "test", hostAvailable: true,
            entries: [MenuEntry(op: .imageCompress, preset: nil, path: ["Compress"])], kinds: [:])
        let selection = FinderSelectionReader.Selection(windowID: 7, urls: [first, second])
        for (target, paths) in [(second, [first.path, second.path]), (third, [third.path])] {
            var sent: URL?
            let menu = try XCTUnwrap(
                FinderQuickMenu(file: file, hit: .file(target), selection: selection) { sent = $0 })
            menu.show(try XCTUnwrap(menu.radialNodes.first))
            let run = try RunRequest(url: XCTUnwrap(sent), scheme: HostConfiguration.current.urlScheme)
            XCTAssertEqual(run.paths, paths)
            XCTAssertEqual(run.entryIndex, 0)
        }
        let incomplete = FinderSelectionReader.Selection(windowID: 7, urls: [first], skipped: 1)
        XCTAssertNil(FinderQuickMenu(file: file, hit: .selected, selection: incomplete) { _ in XCTFail() })
        XCTAssertNil(FinderQuickMenu(file: file, hit: .file(second), selection: incomplete) { _ in XCTFail() })
        let target = FinderMenuGestures.Target(hit: .file(second), selection: incomplete)
        XCTAssertFalse(target.matches(.file(second), incomplete))
    }

    func testBackgroundMenuTargetsOnlyTheFolderAndRechecksTheSurface() throws {
        let entry = MenuEntry(op: .folderDownloadMedia, preset: nil, path: ["yt-dlp…"])
        let download = MenuCommandItem(
            group: MenuGroupID(rawValue: entry.resolvedGroupID), title: "yt-dlp…", placement: .finder)
        let file = MenuFile(
            token: "test", hostAvailable: true, entries: [entry], kinds: [.folder: "Folder"], commands: [download])
        for folder in [URL.documentsDirectory, URL.desktopDirectory] {
            let selected = folder.appending(path: "selected.png")
            for urls in [[], [selected]] {
                let selection = FinderSelectionReader.Selection(windowID: 7, urls: urls, folder: folder)
                var sent: URL?
                let menu = try XCTUnwrap(
                    FinderQuickMenu(file: file, hit: .background, selection: selection) { sent = $0 })
                let action = MenuNode.action(title: "yt-dlp…", entryIndex: 0)
                XCTAssertEqual(menu.nodes, [action])
                XCTAssertEqual(menu.radialNodes.first ?? nil, action)
                menu.show(action)
                let run = try RunRequest(url: XCTUnwrap(sent), scheme: HostConfiguration.current.urlScheme)
                XCTAssertEqual(run.paths, [folder.path])
                let target = FinderMenuGestures.Target(hit: .background, selection: selection, desktop: true)
                XCTAssertTrue(target.matches(.background, selection, desktop: true))
                XCTAssertFalse(target.matches(.background, selection))
                XCTAssertFalse(target.matches(.file(selected), selection, desktop: true))
                var moved = selection
                moved.folder = .downloadsDirectory
                XCTAssertFalse(target.matches(.background, moved, desktop: true))
            }
        }
        let search = FinderSelectionReader.Selection(windowID: 7, urls: [.desktopDirectory])
        XCTAssertNil(FinderQuickMenu(file: file, hit: .background, selection: search) { _ in XCTFail() })
    }

    func testDesktopSelectionRequiresAnUnambiguousLiveFinderDesktop() throws {
        let frame = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let iconLayer = CGWindowLevelForKey(.desktopIconWindow)
        func record(_ id: CGWindowID, pid: pid_t, layer: Int32) -> [String: Any] {
            [
                kCGWindowOwnerPID as String: NSNumber(value: pid),
                kCGWindowLayer as String: NSNumber(value: layer),
                kCGWindowNumber as String: NSNumber(value: id),
                kCGWindowBounds as String: frame.dictionaryRepresentation,
            ]
        }
        let desktop = record(42, pid: 100, layer: iconLayer)
        let window = record(7, pid: 100, layer: 0)
        let other = record(8, pid: 101, layer: iconLayer)
        let file = URL.desktopDirectory.appending(path: "selected.png")
        let selection = try XCTUnwrap(
            FinderWindowTracker.desktopSelection([file], bounds: frame, pid: 100, in: [window, other, desktop]))
        XCTAssertEqual(selection.windowID, 42)
        XCTAssertEqual(selection.folder, .desktopDirectory)
        XCTAssertEqual(selection.urls, [file])
        XCTAssertNil(FinderWindowTracker.desktopSelection([], bounds: frame, pid: 100, in: [window, other]))
        XCTAssertNil(FinderWindowTracker.desktopSelection([], bounds: .zero, pid: 100, in: [desktop]))

        let replacement = record(43, pid: 100, layer: iconLayer)
        XCTAssertNil(FinderWindowTracker.desktopSelection([], bounds: frame, pid: 100, in: [desktop, replacement]))
        let current = try XCTUnwrap(
            FinderWindowTracker.desktopSelection([file], bounds: frame, pid: 100, in: [replacement]))
        let target = FinderMenuGestures.Target(hit: .background, selection: selection, desktop: true)
        XCTAssertFalse(target.matches(.background, current, desktop: true))
    }

    func testGaugeAndWheelStayInsideThePointedDisplay() {
        let visible = CGRect(x: -1920, y: 80, width: 1920, height: 1000)
        for radius: CGFloat in [16, 198] {
            for point in [CGPoint(x: -1919, y: 61), CGPoint(x: -1, y: 1079)] {
                let frame = FinderRadialMenu.frame(center: point, radius: radius, in: visible)
                XCTAssertTrue(visible.contains(frame))
                XCTAssertEqual(frame.size, CGSize(width: 2 * radius, height: 2 * radius))
            }
        }
        let gauge = FinderRadialMenu.frame(center: CGPoint(x: -400, y: 380), radius: 16, in: visible)
        XCTAssertEqual(gauge, CGRect(x: -416, y: 364, width: 32, height: 32))
    }

    func testRadialReleaseRequiresAVisibleSector() {
        XCTAssertEqual(FinderRadialMenu.segment(x: 0, y: -120, count: 6), 0)
        XCTAssertEqual(FinderRadialMenu.segment(x: -104, y: -60, count: 6), 5)
        XCTAssertNil(FinderRadialMenu.segment(x: 0, y: 0, count: 6))
        XCTAssertNil(FinderRadialMenu.segment(x: 120, y: 0, count: 6))
        XCTAssertNil(FinderRadialMenu.segment(x: 0, y: 200, count: 6))
    }

    func testRadialPinsResolvePresetsByIdentityAndLeaveUnavailableSlotsBlank() throws {
        let photo = URL(filePath: "/a.png")
        let movie = URL(filePath: "/a.mov")
        let file = MenuFile(
            token: "test", hostAvailable: true,
            entries: [
                MenuEntry(op: .imageConvert, preset: "png", path: ["Convert", "PNG"]),
                MenuEntry(op: .imageConvert, preset: "jpeg", path: ["Convert", "JPEG"]),
            ], kinds: [:],
            commands: [
                MenuCommandItem(group: MenuGroupID(.copyPath), title: "Copy", placement: .finder)
            ])
        var settings = FinderGestureSettings()
        settings[.image][0] = .entry(.imageConvert, "png")
        settings[.image][4] = .entry(.imageConvert, "jpeg")
        settings[nil][1] = .command(.copyPath, nil)
        func menu(_ urls: [URL]) throws -> FinderQuickMenu {
            try XCTUnwrap(
                FinderQuickMenu(
                    file: file, hit: .selected, selection: .init(windowID: 7, urls: urls), settings: settings
                ) { _ in XCTFail("Building the wheel must not run an action") })
        }
        let single = try menu([photo])
        XCTAssertNil(single.radialNodes[0])
        XCTAssertEqual(single.radialNodes[4], .action(title: "Convert › JPEG", entryIndex: 1))
        let mixed = try menu([movie, photo])
        XCTAssertEqual(mixed.radialNodes[1], .command(.copyPath, title: "Copy"))
        XCTAssertNil(mixed.radialNodes[4])
    }

    func testUpdateIsExcludedAndHatchZipRequiresASecondChoice() throws {
        let zip = URL(filePath: "/a.zip")
        let file = MenuFile(
            token: "test", hostAvailable: true,
            entries: [MenuEntry(op: .archiveHatchExtract, preset: nil, path: ["HatchZip"], placement: .primary)],
            kinds: [:], moreTitle: "More",
            commands: [
                MenuCommandItem(group: MenuGroupID(.update), title: "Update", placement: .more),
                MenuCommandItem(group: MenuGroupID(.preview), title: "Preview", placement: .finder),
            ])
        let menu = try XCTUnwrap(
            FinderQuickMenu(file: file, hit: .file(zip), selection: .init(windowID: 1, urls: [zip])) { _ in
                XCTFail()
            })
        let hatch = MenuNode.action(title: "HatchZip", entryIndex: 0)
        XCTAssertEqual(menu.nodes, [hatch, .separator, .command(.preview, title: "Preview")])
        XCTAssertEqual(menu.radialNodes.compactMap { $0 }, [.submenu(title: "More", children: [hatch])])
        for unsafe in [FinderGestureSettings.Slot.entry(.archiveHatchExtract, nil), .command(.update, nil)] {
            var settings = FinderGestureSettings()
            settings[.archive][0] = unsafe
            let encoded = try JSONEncoder().encode(settings)
            XCTAssertThrowsError(try JSONDecoder().decode(FinderGestureSettings.self, from: encoded))
        }
    }

    func testDelayedActionRequiresTheSameFinderWindowHitAndSelection() {
        let first = URL(filePath: "/a.png")
        let second = URL(filePath: "/b.png")
        let target = FinderMenuGestures.Target(hit: .file(first), selection: .init(windowID: 7, urls: [first]))
        XCTAssertTrue(target.matches(.file(first), .init(windowID: 7, urls: [first])))
        XCTAssertFalse(target.matches(.file(first), .init(windowID: 8, urls: [first])))
        XCTAssertFalse(target.matches(.file(second), .init(windowID: 7, urls: [first])))
        XCTAssertFalse(target.matches(.file(first), .init(windowID: 7, urls: [first, second])))
        XCTAssertFalse(target.matches(.file(first), .init(windowID: 7, urls: [first], skipped: 1)))
    }

    func testShiftedWheelRequiresCenterAndDeliberateMovement() {
        let nodes: [MenuNode?] = [.command(.copyPath, title: "Copy"), nil, nil, nil, nil, nil]
        XCTAssertNil(FinderRadialMenu.highlight(x: 0, y: -120, travel: 90, armed: false, nodes: nodes))
        XCTAssertNil(FinderRadialMenu.highlight(x: 0, y: -60, travel: 12, armed: true, nodes: nodes))
        XCTAssertNil(FinderRadialMenu.highlight(x: 0, y: 120, travel: 120, armed: true, nodes: nodes))
        XCTAssertEqual(FinderRadialMenu.highlight(x: 0, y: -120, travel: 120, armed: true, nodes: nodes), 0)
    }

    func testRightDragKeepsBufferedMotionInOrderWithoutCountingItAsAnotherClick() throws {
        func mouse(_ type: CGEventType, _ x: CGFloat, _ timestamp: UInt64) throws -> CGEvent {
            let event = try XCTUnwrap(
                CGEvent(
                    mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: 10),
                    mouseButton: .right))
            event.flags = []
            event.timestamp = timestamp
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 42)
            return event
        }
        let press = try FinderMenuGestures.Press(mouse(.rightMouseDown, 10, 10), trigger: .plain)
        XCTAssertTrue(try press.accept(mouse(.rightMouseDragged, 11, 20), interval: 0.25))
        XCTAssertFalse(try press.accept(mouse(.rightMouseDragged, 25, 30), interval: 0.25))
        XCTAssertEqual(press.events.map(\.type), [.rightMouseDown, .rightMouseDragged])
        XCTAssertTrue(press.replayEvents(before: .rightMouseDragged, rightButtonHeld: false).isEmpty)
        XCTAssertEqual(
            press.replayEvents(before: .rightMouseDragged, rightButtonHeld: true).map(\.type),
            [.rightMouseDown, .rightMouseDragged])
        let second = try FinderMenuGestures.Press(mouse(.rightMouseDown, 10, 10), trigger: .plain)
        XCTAssertTrue(try second.accept(mouse(.rightMouseDragged, 11, 20), interval: 0.25))
        XCTAssertTrue(try second.accept(mouse(.rightMouseUp, 11, 30), interval: 0.25))
        XCTAssertTrue(try second.accept(mouse(.rightMouseDown, 10, 150_000_000), interval: 0.25))
        XCTAssertTrue(try second.accept(mouse(.rightMouseUp, 10, 160_000_000), interval: 0.25))
        XCTAssertEqual(second.phase, .doubleClicked)
    }

    func testDoubleIntervalOnlyLimitsTheGapBetweenReleaseAndSecondPress() throws {
        func mouse(_ type: CGEventType, _ milliseconds: UInt64) throws -> CGEvent {
            let event = try XCTUnwrap(
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .right))
            event.flags = []
            event.timestamp = milliseconds * 1_000_000
            return event
        }
        let press = try FinderMenuGestures.Press(mouse(.rightMouseDown, 0), trigger: .plain)
        XCTAssertGreaterThan(press.expirationDelay(doubleInterval: 0.25), 0.4)
        XCTAssertTrue(try press.accept(mouse(.rightMouseUp, 400), interval: 0.25))
        XCTAssertEqual(press.expirationDelay(doubleInterval: 0.25), 0.25)
        XCTAssertFalse(try press.accept(mouse(.rightMouseDown, 651), interval: 0.25))
        XCTAssertTrue(try press.accept(mouse(.rightMouseDown, 650), interval: 0.25))
        XCTAssertGreaterThan(press.expirationDelay(doubleInterval: 0.25), 0.4)
        XCTAssertTrue(try press.accept(mouse(.rightMouseUp, 1050), interval: 0.25))
        XCTAssertEqual(press.phase, .doubleClicked)
    }

    func testInterruptedRightClickReplaysOnlyPairedEventsAndRejectsForeignReleases() throws {
        func mouse(_ type: CGEventType) throws -> CGEvent {
            let event = try XCTUnwrap(
                CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .right))
            event.flags = []
            event.timestamp = 10
            return event
        }
        let press = try FinderMenuGestures.Press(mouse(.rightMouseDown), trigger: .plain)
        for kind in [CGEventType.rightMouseDragged, .rightMouseUp] {
            let event = try mouse(kind)
            XCTAssertTrue(press.matchesInput(event))
            event.setIntegerValueField(.eventSourceUserData, value: 42)
            XCTAssertFalse(press.matchesInput(event))
            XCTAssertFalse(press.accept(event, interval: 0.25))
        }
        XCTAssertTrue(press.replayEvents(before: .scrollWheel, rightButtonHeld: false).isEmpty)
        XCTAssertTrue(press.replayEvents(before: .leftMouseDown, rightButtonHeld: false).isEmpty)
        XCTAssertEqual(press.replayEvents(before: .rightMouseUp, rightButtonHeld: false).map(\.type), [.rightMouseDown])
        XCTAssertEqual(press.replayEvents(before: .scrollWheel, rightButtonHeld: true).map(\.type), [.rightMouseDown])
        XCTAssertTrue(try press.accept(mouse(.rightMouseUp), interval: 0.25))
        XCTAssertTrue(try press.accept(mouse(.rightMouseDown), interval: 0.25))
        XCTAssertEqual(
            press.replayEvents(before: .rightMouseDragged, rightButtonHeld: false).map(\.type),
            [.rightMouseDown, .rightMouseUp])
        XCTAssertEqual(
            press.replayEvents(before: .scrollWheel, rightButtonHeld: false).map(\.type),
            [.rightMouseDown, .rightMouseUp])
    }

    func testReplayedRightClickDoesNotSuppressCompanionsAgain() throws {
        let event = try XCTUnwrap(
            CGEvent(mouseEventSource: nil, mouseType: .rightMouseDown, mouseCursorPosition: .zero, mouseButton: .right))
        let monitor = FinderContextClickMonitor()
        var count = 0
        monitor.onSuppressCompanionSurface = { _ in count += 1 }
        monitor.receivedTap(.init(event))
        event.setIntegerValueField(.eventSourceUserData, value: FinderMenuGestures.replayTag)
        monitor.receivedTap(.init(event))
        XCTAssertEqual(count, 1)
    }

    func testCodeFontUsesTheChosenMonospacedFamilyAndSize() {
        XCTAssertTrue(PreviewCodeFont.families.contains("Menlo"))
        XCTAssertFalse(PreviewCodeFont.families.contains("Helvetica"))
        let menlo = PreviewCodeFont.font(family: "Menlo", size: 16)
        XCTAssertEqual(menlo.familyName, "Menlo")
        XCTAssertEqual(menlo.pointSize, 16)
    }

    func testSystemOrMissingFamilyUsesTheSystemMonospacedFont() {
        let system = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        XCTAssertEqual(PreviewCodeFont.font(family: "", size: 14), system)
        XCTAssertEqual(PreviewCodeFont.font(family: "No Such Family 12345", size: 14), system)
    }

    func testAutomationStatusMapsAppleEventPermissionCodes() {
        XCTAssertEqual(FinderPermissionStatus(automation: OSStatus(noErr)), .allowed)
        XCTAssertEqual(FinderPermissionStatus(automation: OSStatus(errAEEventWouldRequireUserConsent)), .notAsked)
        XCTAssertEqual(FinderPermissionStatus(automation: OSStatus(errAEEventNotPermitted)), .denied)
        XCTAssertEqual(FinderPermissionStatus(automation: OSStatus(procNotFound)), .unknown)
    }

}
