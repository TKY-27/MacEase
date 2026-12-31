import AppKit
import Engine
import Synchronization
import XCTest

@testable import MacEase

@MainActor
final class FinderPreviewToggleTests: XCTestCase {
    func testHistoricalTextEditRecordDisplaysLocalizedTitle() throws {
        let json = """
            {"id":"00000000-0000-0000-0000-000000000001","operation":"text.edit","date":0,"items":[],"undone":false}
            """
        let record = try JSONDecoder().decode(BatchRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.operation)
        XCTAssertEqual(record.legacyOperation, BatchRecord.legacyTextEdit)
        XCTAssertEqual(MenuStrings.operationName(record), String(localized: "Edit Text"))
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        XCTAssertEqual(japanese.localizedString(forKey: "Edit Text", value: nil, table: nil), "テキストを編集")
    }

    func testMenuTitleNamesTheNextAction() throws {
        XCTAssertEqual(MenuStrings.previewTitle(open: true), String(localized: "Hide Finder Preview"))
        XCTAssertEqual(MenuStrings.previewTitle(open: false), String(localized: "Show Finder Preview"))
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        XCTAssertEqual(
            japanese.localizedString(forKey: "Hide Finder Preview", value: nil, table: nil), "Finderプレビューを非表示")
        XCTAssertEqual(
            japanese.localizedString(forKey: "Show Finder Preview", value: nil, table: nil), "Finderプレビューを表示")
    }

    func testPreviewSettingDefaultsOffAndPersistsAcrossLaunches() throws {
        let defaults = try makeIsolatedDefaults()
        let store = SettingsStore(defaults: defaults)
        XCTAssertFalse(store.finderPreviewEnabled)
        store.finderPreviewEnabled = true
        XCTAssertTrue(defaults.bool(forKey: "finderPreview.enabled"))
        XCTAssertTrue(SettingsStore(defaults: defaults).finderPreviewEnabled)
        store.resetAll()
        XCTAssertFalse(SettingsStore(defaults: defaults).finderPreviewEnabled)
    }

    func testToggleFlipsTheSavedSettingAndTheMenuTitle() throws {
        let defaults = try makeIsolatedDefaults()
        let store = SettingsStore(defaults: defaults)
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: FileManager.default.temporaryDirectory))
        coordinator.toggle()
        XCTAssertTrue(store.finderPreviewEnabled)
        XCTAssertEqual(
            MenuStrings.previewTitle(open: store.finderPreviewEnabled), String(localized: "Hide Finder Preview"))
        coordinator.toggle()
        XCTAssertFalse(SettingsStore(defaults: defaults).finderPreviewEnabled)
        XCTAssertEqual(
            MenuStrings.previewTitle(open: store.finderPreviewEnabled), String(localized: "Show Finder Preview"))
    }

    func testPresenceDocksOnlyWhenEnabledTrustedAndAWindowIsVisible() {
        let cases: [(Bool, Bool, FinderPreviewPresence.Window, FinderPreviewPresence)] = [
            (false, false, .visible, .hidden), (false, true, .visible, .hidden), (false, true, .unavailable, .hidden),
            (true, false, .absent, .notice), (true, false, .visible, .notice), (true, true, .unavailable, .notice),
            (true, true, .absent, .hidden), (true, true, .visible, .docked),
        ]
        for (enabled, trusted, window, expected) in cases {
            XCTAssertEqual(
                FinderPreviewPresence(enabled: enabled, trusted: trusted, window: window), expected,
                "\(enabled) \(trusted) \(window)")
        }
    }

    func testOnlyCommandWClosesThePanel() throws {
        let defaults = try makeIsolatedDefaults()
        let panel = FinderPreviewPanel(content: NSView(), docked: true, defaults: defaults)
        var closeRequests = 0
        panel.closeRequested = { closeRequests += 1 }
        let keys: [(String, NSEvent.ModifierFlags, Int)] = [
            ("\u{1B}", [], 0), ("w", .command, 1), ("w", [], 1), ("\u{1B}", .shift, 1), ("q", .command, 1),
        ]
        for (characters, modifiers, expected) in keys {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0))
            _ = panel.performKeyEquivalent(with: event)
            XCTAssertEqual(closeRequests, expected, characters)
        }
    }

    func testCommandWClosesWithCapsLockButNotWithShift() throws {
        let defaults = try makeIsolatedDefaults()
        let panel = FinderPreviewPanel(content: NSView(), docked: true, defaults: defaults)
        var closeRequests = 0
        panel.closeRequested = { closeRequests += 1 }
        let keys: [(String, NSEvent.ModifierFlags, Int)] = [
            ("W", [.command, .capsLock], 1), ("w", [.command, .capsLock], 2), ("W", [.command, .shift], 2),
        ]
        for (characters, modifiers, expected) in keys {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                    windowNumber: panel.windowNumber, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 13))
            _ = panel.performKeyEquivalent(with: event)
            XCTAssertEqual(closeRequests, expected, "\(characters) \(modifiers)")
        }
    }

    func testClampedDockKeepsSavedPreferredWidthSeparateFromDisplayedWidth() throws {
        let defaults = try makeIsolatedDefaults()
        let panel = FinderPreviewPanel(content: NSView(), docked: true, defaults: defaults)
        addTeardownBlock { panel.close() }
        panel.setPreviewWidth(500)
        XCTAssertEqual(panel.previewWidth, 500)
        XCTAssertEqual(defaults.double(forKey: "finderPreviewWidth"), 500)

        let smallScreen = CGRect(x: 0, y: 0, width: 840, height: 600)
        let smallWindow = CGRect(x: 40, y: 40, width: 360, height: 500)
        let clamped = try XCTUnwrap(
            FinderPreviewGeometry.placement(window: smallWindow, screen: smallScreen, width: panel.previewWidth))
        XCTAssertEqual(clamped.frame.width, 420)
        panel.dock(clamped, above: 0)
        XCTAssertEqual(panel.displayedWidth, 420)
        XCTAssertEqual(panel.previewWidth, 500)
        XCTAssertEqual(defaults.double(forKey: "finderPreviewWidth"), 500)

        let largeScreen = CGRect(x: 0, y: 0, width: 2560, height: 1400)
        let largeWindow = CGRect(x: 100, y: 100, width: 900, height: 800)
        let restored = try XCTUnwrap(
            FinderPreviewGeometry.placement(window: largeWindow, screen: largeScreen, width: panel.previewWidth))
        XCTAssertEqual(restored.frame.width, 500)
        panel.dock(restored, above: 0)
        XCTAssertEqual(panel.displayedWidth, 500)
        XCTAssertEqual(panel.previewWidth, 500)
    }

    func testOriginOnlyDockMovesWithoutResizingContentOrBlockingGlass() throws {
        let defaults = try makeIsolatedDefaults()
        let probe = LayoutProbeView()
        let panel = FinderPreviewPanel(content: probe, docked: true, defaults: defaults)
        addTeardownBlock { panel.close() }
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.styleMask.contains(.titled))
        XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(panel.level, .normal)
        XCTAssertTrue(
            panel.collectionBehavior.isSuperset(of: [
                .moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications, .ignoresCycle,
            ]))
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor.alphaComponent, 0)
        let layer = try XCTUnwrap(panel.contentView?.layer)
        XCTAssertEqual(layer.backgroundColor?.alpha ?? 0, 0)

        let start = FinderPreviewGeometry.Placement(
            frame: CGRect(x: -5_400, y: 100, width: 360, height: 600), dock: .right)
        panel.dock(start, above: 0)
        XCTAssertEqual(panel.frame, start.frame)
        XCTAssertEqual(layer.cornerRadius, 16)
        XCTAssertEqual(layer.cornerCurve, .continuous)
        XCTAssertEqual(layer.maskedCorners, [.layerMaxXMinYCorner, .layerMaxXMaxYCorner])
        let initialResizes = probe.resizeCount

        for step in 1...20 {
            let moved = FinderPreviewGeometry.Placement(
                frame: CGRect(x: -5_400 + CGFloat(step * 8), y: 100 + CGFloat(step * 4), width: 360, height: 600),
                dock: .right)
            panel.dock(moved, above: 0)
            XCTAssertEqual(panel.frame, moved.frame)
        }
        XCTAssertEqual(probe.resizeCount, initialResizes)

        // Repeating the identical placement is a no-op.
        let finalPlacement = FinderPreviewGeometry.Placement(
            frame: CGRect(x: -5_240, y: 180, width: 360, height: 600), dock: .right)
        panel.dock(finalPlacement, above: 0)
        XCTAssertEqual(probe.resizeCount, initialResizes)

        // Resizing updates the frame and content size.
        let resized = FinderPreviewGeometry.Placement(
            frame: CGRect(x: -5_240, y: 180, width: 300, height: 600), dock: .right)
        panel.dock(resized, above: 0)
        XCTAssertEqual(panel.frame, resized.frame)
        XCTAssertGreaterThan(probe.resizeCount, initialResizes)
        panel.displayIfNeeded()
        XCTAssertEqual(layer.backgroundColor?.alpha ?? 0, 0)

        panel.orderOut(nil)
        XCTAssertFalse(panel.isVisible)
        panel.dock(resized, above: 0)
        XCTAssertTrue(panel.isVisible)
    }

    func testStandalonePermissionWindowUsesNativeChrome() throws {
        let panel = FinderPreviewPanel(content: NSView(), docked: false, defaults: try makeIsolatedDefaults())
        defer { panel.close() }
        XCTAssertTrue(panel.styleMask.isSuperset(of: [.titled, .closable, .resizable]))
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertEqual(panel.backgroundColor, .windowBackgroundColor)
        let standard = NSPanel(contentRect: .zero, styleMask: panel.styleMask, backing: .buffered, defer: true)
        XCTAssertEqual(panel.collectionBehavior, standard.collectionBehavior)
        XCTAssertFalse(panel.collectionBehavior.contains(.moveToActiveSpace))
        XCTAssertFalse(panel.collectionBehavior.contains(.canJoinAllApplications))
    }

    func testDockedPreviewYieldsEditingFocusWithoutLosingItsPosition() throws {
        let editor = NSTextView()
        let panel = FinderPreviewPanel(content: editor, docked: true, defaults: try makeIsolatedDefaults())
        defer { panel.close() }
        panel.level = .belowDesktop
        let frame = CGRect(x: -5000, y: 100, width: 360, height: 600)
        panel.dock(.init(frame: frame, dock: .right), above: 0)
        panel.makeKey()
        XCTAssertTrue(panel.makeFirstResponder(editor))
        XCTAssertTrue(panel.isKeyWindow)
        XCTAssertTrue(panel.firstResponder === editor)
        panel.yieldKeyboardFocus()
        XCTAssertFalse(panel.firstResponder === editor)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.frame, frame)
    }

    func testPreviewStaysFlushAndFlipsOutsideFinderWithoutRaisingSiblingWindows() throws {
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.finderPreviewEnabled = true
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: try PreviewFixtures.directory(self)),
            storageBar: FinderStorageBar(readsStatusBar: { false }), isTrusted: { true },
            finderIsFrontmost: { false }, frontWindowMatches: { false })
        let screen = CGRect(x: -6_000, y: 0, width: 1_600, height: 1_000)
        let window = CGRect(x: screen.minX + 100, y: 80, width: 900, height: 640)
        let sibling = NSWindow(contentRect: window, styleMask: [.titled], backing: .buffered, defer: false)
        let finder = NSWindow(contentRect: window, styleMask: [.borderless], backing: .buffered, defer: false)
        sibling.orderFrontRegardless()
        finder.orderFrontRegardless()
        defer {
            coordinator.stop()
            finder.orderOut(nil)
            sibling.orderOut(nil)
        }
        let key = NSApp.keyWindow
        let finderID = CGWindowID(finder.windowNumber)
        for dx in stride(from: 0, through: 500, by: 10) {
            let frame = window.offsetBy(dx: CGFloat(dx), dy: CGFloat(dx) / 10)
            finder.setFrameOrigin(frame.origin)
            coordinator.followTrackedWindow(.init(id: finderID, frame: frame, screen: screen, visible: true))
            let panel = try XCTUnwrap(
                NSApp.windows.compactMap { $0 as? FinderPreviewPanel }.first {
                    $0.isVisible && screen.contains($0.frame)
                })
            XCTAssertFalse(coordinator.state.showsTab)
            XCTAssertFalse(panel.frame.intersects(frame))
            XCTAssertEqual(panel.frame.minY, frame.minY)
            XCTAssertEqual(panel.frame.height, frame.height)
            XCTAssertGreaterThanOrEqual(panel.frame.width, 280)
            XCTAssertFalse(panel.hasShadow)
            let joint = try XCTUnwrap(panel.childWindows?.first)
            XCTAssertTrue(joint.ignoresMouseEvents)
            XCTAssertFalse(joint.hasShadow)
            XCTAssertTrue(joint.isVisible)
            XCTAssertTrue(frame.contains(joint.frame))
            XCTAssertEqual(joint.frame.height, frame.height)
            XCTAssertEqual(joint.frame.width, FinderPreviewPanel.finderCornerRadius * 2)
            XCTAssertEqual(
                coordinator.state.dock == .right ? joint.frame.maxX : joint.frame.minX,
                coordinator.state.dock == .right ? panel.frame.minX : panel.frame.maxX)
            XCTAssertFalse(panel.isKeyWindow)
            XCTAssertTrue(NSApp.keyWindow === key)
            let corners = try XCTUnwrap(panel.contentView?.layer?.maskedCorners)
            switch coordinator.state.dock {
            case .right:
                XCTAssertEqual(panel.frame.minX, frame.maxX)
                XCTAssertEqual(corners, [.layerMaxXMinYCorner, .layerMaxXMaxYCorner])
            case .left:
                XCTAssertEqual(panel.frame.maxX, frame.minX)
                XCTAssertEqual(corners, [.layerMinXMinYCorner, .layerMinXMaxYCorner])
            case .inset: XCTFail("There is always room beside Finder")
            }
            if dx == 0 || dx == 500 {
                let view = try XCTUnwrap(joint.contentView)
                let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let edge = dx == 0 ? bitmap.pixelsWide - 1 : 0
                let inside = bitmap.pixelsWide - 1 - edge
                for y in [1, bitmap.pixelsHigh - 2] {
                    XCTAssertEqual(bitmap.colorAt(x: edge, y: y)?.alphaComponent, 1)
                    XCTAssertEqual(bitmap.colorAt(x: inside, y: y)?.alphaComponent, 0)
                }
                XCTAssertEqual(bitmap.colorAt(x: edge, y: bitmap.pixelsHigh / 2)?.alphaComponent, 0)
            }
            if dx == 0 { XCTAssertEqual(coordinator.state.dock, .right) }
            if dx == 500 { XCTAssertEqual(coordinator.state.dock, .left) }
        }
        let stack = try XCTUnwrap(NSWindow.windowNumbers(options: .allApplications))
        let siblingIndex = try XCTUnwrap(stack.firstIndex(of: NSNumber(value: sibling.windowNumber)))
        let finderIndex = try XCTUnwrap(stack.firstIndex(of: NSNumber(value: finderID)))
        XCTAssertGreaterThan(siblingIndex, finderIndex)
        XCTAssertFalse(sibling.isKeyWindow)
    }

    func testTrackerWindowMatchingToleratesSmallAnimationDrift() {
        let pid: pid_t = 420
        let targetBounds = CGRect(x: 200, y: 120, width: 900, height: 600)
        let records: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: NSNumber(value: pid + 1),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowNumber as String: NSNumber(value: 1),
                kCGWindowBounds as String: targetBounds.dictionaryRepresentation,
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: pid),
                kCGWindowLayer as String: NSNumber(value: 25),
                kCGWindowNumber as String: NSNumber(value: 2),
                kCGWindowBounds as String: targetBounds.dictionaryRepresentation,
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: pid),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowNumber as String: NSNumber(value: 10),
                kCGWindowBounds as String: CGRect(x: 206, y: 124, width: 900, height: 600).dictionaryRepresentation,
            ],
            [
                kCGWindowOwnerPID as String: NSNumber(value: pid),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowNumber as String: NSNumber(value: 11),
                kCGWindowBounds as String: CGRect(x: 203, y: 121, width: 900, height: 600).dictionaryRepresentation,
            ],
        ]
        XCTAssertEqual(FinderWindowTracker.matchWindowID(bounds: targetBounds, pid: pid, in: records), 11)
        let farBounds = CGRect(x: 800, y: 500, width: 900, height: 600)
        XCTAssertNil(FinderWindowTracker.matchWindowID(bounds: farBounds, pid: pid, in: records))
    }

    func testTrackerFiltersSingleFrameDragGlitchesAndTransientAXErrors() {
        var glitches = 0
        XCTAssertTrue(
            FinderWindowTracker.resolveVisible(
                recordPresent: true, rawOnscreen: false, hiddenOrMinimized: false, dragging: true,
                previouslyVisible: true, offscreenGlitchCount: &glitches))
        XCTAssertEqual(glitches, 1)
        XCTAssertFalse(
            FinderWindowTracker.resolveVisible(
                recordPresent: true, rawOnscreen: false, hiddenOrMinimized: false, dragging: true,
                previouslyVisible: true, offscreenGlitchCount: &glitches))
        XCTAssertFalse(
            FinderWindowTracker.resolveVisible(
                recordPresent: true, rawOnscreen: false, hiddenOrMinimized: true, dragging: true,
                previouslyVisible: true, offscreenGlitchCount: &glitches))
        XCTAssertFalse(
            FinderWindowTracker.resolveVisible(
                recordPresent: true, rawOnscreen: false, hiddenOrMinimized: false, dragging: false,
                previouslyVisible: true, offscreenGlitchCount: &glitches))

        var errors = 0
        XCTAssertTrue(
            FinderWindowTracker.shouldIgnoreTransientError(
                .cannotComplete, hasTarget: true, trusted: true, dragging: true, consecutiveCount: &errors))
        XCTAssertEqual(errors, 0)
        for _ in 0..<3 {
            XCTAssertTrue(
                FinderWindowTracker.shouldIgnoreTransientError(
                    .cannotComplete, hasTarget: true, trusted: true, dragging: false, consecutiveCount: &errors))
        }
        XCTAssertFalse(
            FinderWindowTracker.shouldIgnoreTransientError(
                .cannotComplete, hasTarget: true, trusted: true, dragging: false, consecutiveCount: &errors))
        errors = 0
        XCTAssertFalse(
            FinderWindowTracker.shouldIgnoreTransientError(
                .apiDisabled, hasTarget: true, trusted: true, dragging: true, consecutiveCount: &errors))
        XCTAssertFalse(
            FinderWindowTracker.shouldIgnoreTransientError(
                .cannotComplete, hasTarget: true, trusted: false, dragging: true, consecutiveCount: &errors))
    }

    func testCoordinatorFlexiblyUsesAdjacentMarginWithoutChangingPreferredWidth() throws {
        let defaults = try makeIsolatedDefaults()
        let store = SettingsStore(defaults: defaults)
        store.finderPreviewEnabled = true
        let reader = FinderSelectionReader(
            requestConsent: { _ in nil }, readSelection: { .success(.init(windowID: 0, urls: [])) })
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: try PreviewFixtures.directory(self)),
            storageBar: FinderStorageBar(readsStatusBar: { false }), reader: reader, isTrusted: { true },
            finderIsFrontmost: { false }, frontWindowMatches: { false })
        addTeardownBlock { @MainActor in coordinator.stop() }

        let screen = CGRect(x: -6_000, y: 0, width: 1_600, height: 1_000)
        let tight = CGRect(x: -5_900, y: 100, width: 1_200, height: 700)
        coordinator.followTrackedWindow(.init(id: 77, frame: tight, screen: screen, visible: true))
        let panel = try XCTUnwrap(
            NSApp.windows.compactMap { $0 as? FinderPreviewPanel }.first { $0.isVisible && screen.contains($0.frame) })
        XCTAssertEqual(coordinator.state.dock, .right)
        XCTAssertEqual(panel.frame, CGRect(x: -4_700, y: 100, width: 300, height: 700))
        XCTAssertFalse(panel.frame.intersects(tight))
        XCTAssertEqual(panel.displayedWidth, 300)
        XCTAssertEqual(panel.previewWidth, FinderPreviewGeometry.defaultWidth)

        // Moving left restores full preferred width.
        let roomy = CGRect(x: -5_960, y: 100, width: 1_100, height: 700)
        coordinator.followTrackedWindow(.init(id: 77, frame: roomy, screen: screen, visible: true))
        XCTAssertEqual(coordinator.state.dock, .right)
        XCTAssertEqual(panel.frame, CGRect(x: -4_860, y: 100, width: 360, height: 700))

        // Vertical clip remembers left side on return.
        let leftSide = CGRect(x: -5_500, y: 100, width: 1_100, height: 700)
        coordinator.followTrackedWindow(.init(id: 77, frame: leftSide, screen: screen, visible: true))
        XCTAssertEqual(coordinator.state.dock, .left)
        let clipped = CGRect(x: -5_500, y: -800, width: 1_100, height: 700)
        coordinator.followTrackedWindow(.init(id: 77, frame: clipped, screen: screen, visible: true))
        XCTAssertFalse(panel.isVisible)
        let bothFit = CGRect(x: -5_600, y: 100, width: 800, height: 700)
        coordinator.followTrackedWindow(.init(id: 77, frame: bothFit, screen: screen, visible: true))
        XCTAssertEqual(coordinator.state.dock, .left)
    }

    func testMenuBarRestoresHiddenOrCollapsedPreviewFromAnotherApplication() throws {
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.finderPreviewEnabled = true
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: try PreviewFixtures.directory(self)),
            isTrusted: { true }, finderIsFrontmost: { false }, frontWindowMatches: { false })
        defer { coordinator.stop() }
        let screen = CGRect(x: -6000, y: 0, width: 1600, height: 1000)
        coordinator.followTrackedWindow(.init(id: 0, frame: screen, screen: screen, visible: true))
        XCTAssertTrue(coordinator.state.showsTab)
        coordinator.requestFromMenuBar()
        XCTAssertTrue(store.finderPreviewEnabled)
        XCTAssertFalse(coordinator.state.showsTab)
        let panel = try XCTUnwrap(
            NSApp.windows.first { $0 is FinderPreviewPanel && $0.isVisible && screen.contains($0.frame) })
        XCTAssertEqual(panel.contentView?.layer?.maskedCorners, [.layerMaxXMinYCorner, .layerMaxXMaxYCorner])
        XCTAssertNil(panel.childWindows?.first)
        panel.orderOut(nil)
        coordinator.requestFromMenuBar()
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(store.finderPreviewEnabled)
        XCTAssertFalse(panel.isKeyWindow)
    }

    func testOverlappingPaneLeftBehindFinderIsRaisedOnTheNextPoll() throws {
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.finderPreviewEnabled = true
        let reader = FinderSelectionReader(
            requestConsent: { _ in nil }, readSelection: { .success(.init(windowID: 0, urls: [])) })
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: try PreviewFixtures.directory(self)),
            storageBar: FinderStorageBar(readsStatusBar: { true }), reader: reader, isTrusted: { true },
            finderIsFrontmost: { true }, frontWindowMatches: { false })
        addTeardownBlock { @MainActor in coordinator.stop() }
        // A stand-in Finder window, off every display.
        let screen = CGRect(x: -6_000, y: 0, width: 1_600, height: 1_000)
        let finder = NSWindow(contentRect: screen, styleMask: [.borderless], backing: .buffered, defer: false)
        finder.isReleasedWhenClosed = false
        finder.orderFrontRegardless()
        addTeardownBlock { @MainActor in finder.orderOut(nil) }
        let finderID = CGWindowID(finder.windowNumber)
        coordinator.followTrackedWindow(.init(id: finderID, frame: screen, screen: screen, visible: true))
        let panel = try XCTUnwrap(
            NSApp.windows.first { $0 is FinderPreviewPanel && $0.isVisible && screen.contains($0.frame) })
        XCTAssertEqual(coordinator.state.dock, .inset)
        func panelIsBehind() throws -> Bool {
            let stack = try XCTUnwrap(NSWindow.windowNumbers(options: .allApplications))
            let finderIndex = try XCTUnwrap(stack.firstIndex(of: NSNumber(value: finderID)))
            return try XCTUnwrap(stack.firstIndex(of: NSNumber(value: panel.windowNumber))) > finderIndex
        }
        XCTAssertFalse(try panelIsBehind())

        // Ordering above a new Finder can fail.
        finder.orderFrontRegardless()
        XCTAssertTrue(try panelIsBehind())
        coordinator.pollSelectionForTesting()
        XCTAssertFalse(try panelIsBehind(), "the close button stays hidden behind Finder")
        XCTAssertFalse(panel.isKeyWindow)
    }

    func testPanelsReorderOnlyWhenBehindTheirFinderWindow() {
        let cases: [([Int], Bool)] = [([7, 3, 9], true), ([3, 7, 9], false), ([9, 3], false), ([7, 9], false)]
        for (stack, behind) in cases {
            XCTAssertEqual(
                NSWindow.isBehind(3, 7, frontToBack: stack.map { NSNumber(value: $0) }), behind, "\(stack)")
        }
    }

    func testTransientSelectionFailuresKeepPreviewUntilThresholdIsReached() async throws {
        let defaults = try makeIsolatedDefaults()
        let directory = try PreviewFixtures.directory(self)
        let note = directory.appendingPathComponent("note.txt")
        let other = directory.appendingPathComponent("other.txt")
        try Data("hello".utf8).write(to: note)
        try Data("world".utf8).write(to: other)

        let store = SettingsStore(defaults: defaults)
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: directory))
        coordinator.applySelectionResult(.success(.init(windowID: 42, urls: [note])), trackedWindowID: 42)
        try await waitUntil { coordinator.state.kind == .text }

        coordinator.applySelectionResult(.failure(.timedOut), trackedWindowID: 42)
        XCTAssertEqual(coordinator.state.selectedURL, note)
        XCTAssertEqual(coordinator.state.kind, .text)
        XCTAssertNil(coordinator.state.notice)
        XCTAssertEqual(coordinator.retryAfter, .distantPast)

        coordinator.applySelectionResult(.success(.init(windowID: 99, urls: [other])), trackedWindowID: 42)
        XCTAssertEqual(coordinator.state.selectedURL, note)
        XCTAssertEqual(coordinator.state.kind, .text)
        XCTAssertNil(coordinator.state.notice)
        XCTAssertEqual(coordinator.retryAfter, .distantPast)

        coordinator.applySelectionResult(.success(.init(windowID: 42, urls: [note])), trackedWindowID: 42)
        coordinator.applySelectionResult(.failure(.timedOut), trackedWindowID: 42)
        coordinator.applySelectionResult(.failure(.unavailable), trackedWindowID: 42)
        XCTAssertEqual(coordinator.state.selectedURL, note)
        XCTAssertNil(coordinator.state.notice)

        coordinator.applySelectionResult(.failure(.timedOut), trackedWindowID: 42)
        XCTAssertNil(coordinator.state.selectedURL)
        XCTAssertNil(coordinator.state.kind)
        XCTAssertEqual(coordinator.state.notice, .timedOut)
        XCTAssertGreaterThan(coordinator.retryAfter, Date())

        coordinator.applySelectionResult(.success(.init(windowID: 42, urls: [note])), trackedWindowID: 42)
        try await waitUntil { coordinator.state.kind == .text }
        coordinator.applySelectionResult(.failure(.automationDenied), trackedWindowID: 42)
        XCTAssertNil(coordinator.state.selectedURL)
        XCTAssertEqual(coordinator.state.notice, .automation)
    }

    func testSettingsChangesRefreshActivePreviewKindAndHTMLTrust() async throws {
        let defaults = try makeIsolatedDefaults()
        let directory = try PreviewFixtures.directory(self)
        let pdf = directory.appendingPathComponent("sample.pdf")
        try Data("%PDF-1.7\n".utf8).write(to: pdf)
        let page = directory.appendingPathComponent("index.html")
        try Data("<!doctype html><p>hi</p>".utf8).write(to: page)

        let store = SettingsStore(defaults: defaults)
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: directory))

        coordinator.applySelectionResult(.success(.init(windowID: 10, urls: [pdf])), trackedWindowID: 10)
        try await waitUntil { coordinator.state.kind == .pdf }
        let beforeDisable = coordinator.state.generation

        store.finderPreview.disabledKinds.insert(.pdf)
        try await waitUntil { coordinator.state.generation > beforeDisable && coordinator.state.kind == .quickLook }

        let beforeEnable = coordinator.state.generation
        store.finderPreview.disabledKinds.remove(.pdf)
        try await waitUntil { coordinator.state.generation > beforeEnable && coordinator.state.kind == .pdf }

        store.finderPreview.addTrustedFolder(directory)
        coordinator.applySelectionResult(.success(.init(windowID: 10, urls: [page])), trackedWindowID: 10)
        try await waitUntil { coordinator.state.kind == .html && coordinator.state.trust?.level == .trusted }
        XCTAssertEqual(
            try PreviewHTMLSnapshot.prepare(
                url: page, trustedFolders: store.finderPreview.trustedFolders,
                scriptConsent: coordinator.state.scriptConsent
            ).policy,
            .interactive)

        let beforeRevoke = coordinator.state.generation
        store.finderPreview.removeTrustedFolder(directory.path)
        try await waitUntil {
            coordinator.state.generation > beforeRevoke && coordinator.state.trust?.level == .standard
        }
        XCTAssertEqual(
            try PreviewHTMLSnapshot.prepare(
                url: page, trustedFolders: store.finderPreview.trustedFolders,
                scriptConsent: coordinator.state.scriptConsent
            ).policy,
            .staticPreview)

        let beforeTrustAgain = coordinator.state.generation
        store.finderPreview.addTrustedFolder(directory)
        try await waitUntil {
            coordinator.state.generation > beforeTrustAgain && coordinator.state.trust?.level == .trusted
        }

        let stableGeneration = coordinator.state.generation
        store.finderPreview.codeFontSize = 18
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(coordinator.state.generation, stableGeneration)
    }

    func testRewritingTheSelectedFileReloadsItsPreview() async throws {
        let directory = try PreviewFixtures.directory(self)
        let note = directory.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: note)
        let coordinator = FinderPreviewCoordinator(
            settings: SettingsStore(defaults: try makeIsolatedDefaults()),
            staging: StagingArea(supportDirectory: directory))
        let selection = FinderSelectionReader.Selection(windowID: 42, urls: [note])
        coordinator.applySelectionResult(.success(selection), trackedWindowID: 42)
        try await waitUntil { coordinator.state.kind == .text }

        let unchanged = coordinator.state.generation
        coordinator.applySelectionResult(.success(selection), trackedWindowID: 42)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(coordinator.state.generation, unchanged)

        try Data("HELLO".utf8).write(to: note, options: .atomic)
        coordinator.applySelectionResult(.success(selection), trackedWindowID: 42)
        try await waitUntil {
            coordinator.state.generation > unchanged
                && coordinator.state.shown?.generation == coordinator.state.generation
        }

        let replaced = coordinator.state.generation
        try FileManager.default.removeItem(at: note)
        try Data("world".utf8).write(to: note)
        coordinator.applySelectionResult(.success(selection), trackedWindowID: 42)
        try await waitUntil {
            coordinator.state.generation > replaced
                && coordinator.state.shown?.generation == coordinator.state.generation
        }
        XCTAssertEqual(coordinator.state.selectedURL, note)
    }

    func testGrowingFileReloadsAtMostOncePerSecond() async throws {
        let directory = try PreviewFixtures.directory(self)
        let log = directory.appendingPathComponent("build.log")
        try Data("start\n".utf8).write(to: log)
        let coordinator = FinderPreviewCoordinator(
            settings: SettingsStore(defaults: try makeIsolatedDefaults()),
            staging: StagingArea(supportDirectory: directory))
        let selection = FinderSelectionReader.Selection(windowID: 42, urls: [log])
        coordinator.applySelectionResult(.success(selection), trackedWindowID: 42)
        try await waitUntil { coordinator.state.kind == .text }

        let loaded = coordinator.state.generation
        let writer = try FileHandle(forWritingTo: log)
        defer { try? writer.close() }
        let started = ContinuousClock.now
        for line in 1...12 {
            try writer.seekToEnd()
            try writer.write(contentsOf: Data("line \(line)\n".utf8))
            coordinator.applySelectionResult(.success(selection), trackedWindowID: 42)
            try await Task.sleep(for: .milliseconds(100))
        }
        // Slow runners stretch the loop.
        let seconds: Double = (ContinuousClock.now - started) / .seconds(1)
        XCTAssertLessThanOrEqual(coordinator.state.generation - loaded, UInt64(seconds.rounded(.up)))
        try await waitUntil {
            coordinator.state.generation > loaded && coordinator.state.shown?.generation == coordinator.state.generation
        }
    }

    func testReadFailureRecoversWhenTheSameFileBecomesReadable() async throws {
        let directory = try PreviewFixtures.directory(self)
        let note = directory.appendingPathComponent("locked.txt")
        try Data("hello".utf8).write(to: note)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: note.path)
        addTeardownBlock {
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: note.path)
        }
        let coordinator = FinderPreviewCoordinator(
            settings: SettingsStore(defaults: try makeIsolatedDefaults()),
            staging: StagingArea(supportDirectory: directory))
        let selection = FinderSelectionReader.Selection(windowID: 42, urls: [note])
        coordinator.applySelectionResult(.success(selection), trackedWindowID: 42)
        try await waitUntil { coordinator.state.fileFailure != nil }

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: note.path)
        coordinator.applySelectionResult(.success(selection), trackedWindowID: 42)
        try await waitUntil { coordinator.state.kind == .text && coordinator.state.fileFailure == nil }
    }

    func testOffAndOnInOneTurnLetsTheInspectionFinish() async throws {
        let defaults = try makeIsolatedDefaults()
        let store = SettingsStore(defaults: defaults)
        store.finderPreviewEnabled = true
        let directory = try PreviewFixtures.directory(self)
        let note = directory.appendingPathComponent("note.txt")
        let other = directory.appendingPathComponent("other.txt")
        try Data("hello".utf8).write(to: note)
        try Data("world".utf8).write(to: other)
        let selected = Mutex([note])
        let reader = FinderSelectionReader(
            requestConsent: { _ in nil },
            readSelection: { .success(.init(windowID: 42, urls: selected.withLock { $0 })) })
        let coordinator = FinderPreviewCoordinator(
            settings: store, staging: StagingArea(supportDirectory: directory),
            storageBar: FinderStorageBar(readsStatusBar: { true }),
            reader: reader, isTrusted: { true }, finderIsFrontmost: { true }, frontWindowMatches: { true })
        addTeardownBlock { @MainActor in coordinator.stop() }
        coordinator.followTrackedWindow(
            .init(
                id: 42, frame: CGRect(x: 100, y: 100, width: 900, height: 600),
                screen: CGRect(x: 0, y: 0, width: 1600, height: 1000), visible: true))
        coordinator.start()
        try await waitUntil { coordinator.state.kind == .text }

        selected.withLock { $0 = [other] }
        coordinator.applySelectionResult(.success(.init(windowID: 42, urls: [other])), trackedWindowID: 42)
        store.finderPreviewEnabled = false
        store.finderPreviewEnabled = true
        try await waitUntil { coordinator.state.selectedURL == other && coordinator.state.kind == .text }
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline {
                XCTFail("Condition was not met before timeout")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class LayoutProbeView: NSView {
    private(set) var resizeCount = 0

    override func setFrameSize(_ newSize: NSSize) {
        if frame.size != newSize { resizeCount += 1 }
        super.setFrameSize(newSize)
    }
}
