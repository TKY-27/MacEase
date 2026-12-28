import AppKit
import SwiftUI
import XCTest

@testable import Engine
@testable import MacEase

extension MediaEditorModelTests {
    func testShortcutsFollowPhotosAndNeverCollideWithMarkupOrVideoKeys() async throws {
        let photo = try await photoModel()
        let video = try await videoModel()
        for model in [photo, video] {
            let keys = EditorCommand.allCases.compactMap { command -> String? in
                let key = command.keyEquivalent(in: model)
                return key.isEmpty ? nil : "\(command.modifiers.rawValue)-\(key)"
            }
            XCTAssertEqual(Set(keys).count, keys.count, "two commands share a shortcut")
            let plain = Set(
                EditorCommand.allCases.filter { $0.modifiers.isEmpty && $0.menu != .markup }.map {
                    $0.keyEquivalent(in: model)
                })
            let markupKeys = Set(MarkupTool.allCases.map { String($0.key) } + ["r", "t"])
            XCTAssertTrue(plain.isDisjoint(with: markupKeys), "a plain key would steal a Markup tool")
            let markupCommandKeys = EditorCommand.allCases.filter { $0.menu == .markup }.map(\.keyEquivalent)
            XCTAssertEqual(Set(markupCommandKeys), markupKeys, "Markup Tools lists every tool key")
            if model.isVideo {
                XCTAssertTrue(plain.isDisjoint(with: ["i", "o", "c", " ", "j", "k", "l"]), "video keys stay")
            }
        }
        let photos: [(EditorCommand, String, NSEvent.ModifierFlags)] = [
            (.adjust, "a", []), (.styles, "s", []), (.crop, "c", []), (.compare, "m", []), (.actualSize, "z", []),
            (.rotateLeft, "r", .command), (.rotateRight, "r", [.option, .command]), (.autoEnhance, "e", .command),
            (.zoomIn, "+", .command), (.zoomOut, "-", .command), (.toggleInspector, "i", [.option, .command]),
        ]
        for (command, key, modifiers) in photos {
            XCTAssertEqual(command.keyEquivalent(in: photo), key, "\(command)")
            XCTAssertEqual(command.modifiers, modifiers, "\(command)")
        }
        XCTAssertEqual(EditorCommand.crop.keyEquivalent(in: video), "", "C selects the segment in video")
    }

    func testPhotosKeysSwitchToolsRotateEnhanceAndZoom() async throws {
        let model = try await photoModel()
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let window = hostedWindow(shortcut, frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        defer { shortcut.stopMonitoring(); window.close() }
        model.category = .markup
        try sendEditorKey("a", window: window)
        XCTAssertEqual(model.category, .adjust)
        try sendEditorKey("s", window: window)
        XCTAssertEqual(model.category, .styles)
        try sendEditorKey("c", window: window)
        XCTAssertEqual(model.category, .crop)
        let before = model.values
        model.change { $0.photo.geometry.crop = EditCrop(x: 0.125, y: 0.25, width: 0.25, height: 0.5) }
        let cropped = model.values
        try sendEditorKey("r", modifiers: .command, window: window)
        XCTAssertEqual(model.values.photo.geometry.quarterTurns, 3, "Command-R turns counterclockwise")
        XCTAssertEqual(model.values.photo.geometry.crop, EditCrop(x: 0.25, y: 0.625, width: 0.5, height: 0.25))
        try sendEditorKey("r", modifiers: [.option, .command], window: window)
        XCTAssertEqual(model.values, cropped, "Option-Command-R turns back")
        model.undo()
        model.undo()
        model.undo()
        XCTAssertEqual(model.values, before)
        try sendEditorKey("e", modifiers: .command, window: window)
        XCTAssertTrue(model.values.photo.autoEnhance)

        model.category = .adjust
        model.updatePhotoFitScale(0.5)
        model.setPhotoZoomStep(.double)
        try sendEditorKey("z", window: window)
        XCTAssertEqual(model.photoZoomStep, .actual)
        try sendEditorKey("z", window: window)
        XCTAssertEqual(model.photoZoomStep, .double, "Z returns to the previous level")
        try sendEditorKey("0", modifiers: .command, window: window)
        XCTAssertEqual(model.photoZoom, .fit)
    }

    func testHoldingMShowsTheOriginalOnlyWhileHeld() async throws {
        let model = try await photoModel()
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let window = hostedWindow(shortcut, frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        defer { shortcut.stopMonitoring(); window.close() }
        try sendEditorKey("m", window: window)
        XCTAssertTrue(model.original)
        try sendEditorKey("m", window: window, type: .keyUp)
        XCTAssertFalse(model.original)
        model.original = true
        try sendEditorKey("m", window: window, type: .keyUp)
        XCTAssertTrue(model.original, "releasing M leaves the toolbar toggle alone")
    }

    func testArrowKeysStepPhotosOnlyWithoutASelectedItem() async throws {
        let model = try await photoModel(additionalPhoto: true)
        let urls = model.photoURLs
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let window = hostedWindow(shortcut, frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        defer { shortcut.stopMonitoring(); window.close() }
        let right = String(Character(try XCTUnwrap(UnicodeScalar(NSRightArrowFunctionKey))))
        let left = String(Character(try XCTUnwrap(UnicodeScalar(NSLeftArrowFunctionKey))))
        try sendEditorKey(left, window: window)
        XCTAssertEqual(model.url, urls[0], "nothing before the first photo")
        try sendEditorKey(right, window: window)
        XCTAssertEqual(model.url, urls[1])
        XCTAssertEqual(model.selectedPhotos, [urls[1]])
        try sendEditorKey(left, window: window)
        XCTAssertEqual(model.url, urls[0])

        model.category = .markup
        model.insert(.rectangle)
        try sendEditorKey(right, window: window)
        XCTAssertEqual(model.url, urls[0], "a selected item takes the arrows")
        model.category = .crop
        model.selectOverlay(nil)
        try sendEditorKey(right, window: window)
        XCTAssertEqual(model.url, urls[0], "Crop keeps the arrows")
    }

    func testSingleKeyCommandsNeverFireWhileTyping() async throws {
        let model = try await photoModel()
        model.category = .markup
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 150, height: 24))
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 100))
        container.addSubview(shortcut)
        container.addSubview(field)
        let window = hostedWindow(container, frame: CGRect(x: 0, y: 0, width: 400, height: 100))
        defer { shortcut.stopMonitoring(); window.close() }
        XCTAssertTrue(window.makeFirstResponder(field))
        for key in ["a", "s", "c", "z", "m"] { try sendEditorKey(key, window: window) }
        XCTAssertEqual(model.category, .markup)
        XCTAssertFalse(model.original)
        XCTAssertEqual(model.photoZoom, .fit)
    }

    func testMenuBarListsEditorCommandsWithTheirShortcuts() throws {
        let menu = MainMenu.make(openSettings: {}, openActivity: {})
        let titles = menu.items.map(\.title)
        let view = try XCTUnwrap(menu.items.first { $0.title == String(localized: "View") }?.submenu)
        let image = try XCTUnwrap(menu.items.first { $0.title == String(localized: "Image") }?.submenu)
        XCTAssertEqual(
            titles.firstIndex(of: String(localized: "View")).map { $0 + 1 },
            titles.firstIndex(of: String(localized: "Image")))
        func items(_ menu: NSMenu) -> [NSMenuItem] { menu.items + menu.items.compactMap(\.submenu).flatMap(items) }
        let listed = items(menu).compactMap { $0.identifier.flatMap { EditorCommand(rawValue: $0.rawValue) } }
        XCTAssertEqual(listed.count, EditorCommand.allCases.count, "each command is listed once")
        XCTAssertEqual(Set(listed), Set(EditorCommand.allCases))
        XCTAssertFalse(view.items.isEmpty)
        let rotate = try XCTUnwrap(image.items.first { $0.identifier?.rawValue == EditorCommand.rotateLeft.rawValue })
        XCTAssertEqual(rotate.keyEquivalent, "r")
        XCTAssertEqual(rotate.keyEquivalentModifierMask, .command)
        let edit = try XCTUnwrap(menu.items.first { $0.title == String(localized: "Edit") }?.submenu)
        XCTAssertNotNil(edit.items.first { $0.action == #selector(NSText.delete(_:)) })
    }

    func testMenuItemsEnableAndRetitleWithTheEditor() async throws {
        let model = try await photoModel()
        let commands = EditorCommandResponder(model: model) {}
        let menu = MainMenu.make(openSettings: {}, openActivity: {})
        func menuItem(_ command: EditorCommand) throws -> NSMenuItem {
            try XCTUnwrap(
                menu.items.compactMap(\.submenu).flatMap(\.items).first { $0.identifier?.rawValue == command.rawValue })
        }
        let undo = NSMenuItem(title: "Undo", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        let delete = NSMenuItem(
            title: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: "")
        XCTAssertFalse(commands.validateMenuItem(undo))
        model.setAdjustment(.exposure, to: 0.5)
        XCTAssertTrue(commands.validateMenuItem(undo))

        let inspector = try menuItem(.toggleInspector)
        XCTAssertTrue(commands.validateMenuItem(inspector))
        XCTAssertEqual(inspector.title, String(localized: "Hide Inspector"))
        commands.performEditorCommand(inspector)
        XCTAssertFalse(model.inspectorShown)
        XCTAssertTrue(commands.validateMenuItem(inspector))
        XCTAssertEqual(inspector.title, String(localized: "Show Inspector"))

        let markup = try menuItem(.markup)
        commands.performEditorCommand(markup)
        XCTAssertEqual(model.category, .markup)
        XCTAssertTrue(commands.validateMenuItem(markup))
        XCTAssertEqual(markup.state, .on)
        XCTAssertFalse(commands.validateMenuItem(inspector), "photo Markup has no inspector")
        XCTAssertFalse(commands.validateMenuItem(delete))
        model.insert(.rectangle)
        XCTAssertTrue(commands.validateMenuItem(delete))
        XCTAssertTrue(commands.tryToPerform(#selector(NSText.delete(_:)), with: nil))
        XCTAssertTrue(model.markupOverlays.isEmpty)
        XCTAssertFalse(commands.validateMenuItem(try menuItem(.previousPhoto)), "one photo has no neighbours")
        XCTAssertFalse(commands.validateMenuItem(try menuItem(.video)), "photos have no Video tool")
    }

    func testEditorWindowPutsItsCommandsInTheResponderChain() async throws {
        let model = try await photoModel()
        let host = FeatureWindowHost()
        let commands = EditorCommandResponder(model: model) {}
        let session = FeatureWindowHost.EditingSession(
            fileName: nil, readiness: { model.closeReadiness }, save: { true }, commands: commands)
        let window = host.show(
            title: "Edit", minimumSize: NSSize(width: 400, height: 300), session: session, onClose: {}
        ) { _ in Color.clear.frame(width: 400, height: 300) }
        addTeardownBlock { await host.closeAll() }
        XCTAssertEqual(host.wantedActivationPolicy, .regular, "the editor brings the menu bar")
        XCTAssertEqual(NSApp.activationPolicy(), .accessory, "the test host never shows in the Dock")
        model.setAdjustment(.exposure, to: 0.5)
        let content = try XCTUnwrap(window.contentView)
        XCTAssertTrue(content.tryToPerform(NSSelectorFromString("undo:"), with: nil))
        XCTAssertFalse(model.canUndo, "Edit ▸ Undo reaches the editor before the window")
        var responder: NSResponder? = content
        var chain: [NSResponder] = []
        while let next = responder {
            chain.append(next)
            responder = next.nextResponder
        }
        let commandsIndex = try XCTUnwrap(chain.firstIndex { $0 === commands })
        let windowIndex = try XCTUnwrap(chain.firstIndex { $0 === window })
        XCTAssertLessThan(commandsIndex, windowIndex)
        await host.closeAll()
        XCTAssertEqual(host.wantedActivationPolicy, .accessory, "closing the last editor hides the menu bar")
    }

    func testCompareEndsWhenTheWindowOrAppLosesFocus() async throws {
        let model = try await photoModel()
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let window = hostedWindow(shortcut, frame: CGRect(x: 0, y: 0, width: 200, height: 80))
        defer { shortcut.stopMonitoring(); window.close() }
        try sendEditorKey("m", window: window)
        XCTAssertTrue(model.original)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(model.original, "switching windows never delivers the key-up")
        try sendEditorKey("m", window: window)
        XCTAssertTrue(model.original)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        XCTAssertFalse(model.original, "switching apps ends Compare")
        model.original = true
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertTrue(model.original, "the toolbar toggle stays on")
    }

    func testEscapeAfterUndoLeavesTheHistoryExactlyAsItWas() async throws {
        let model = try await photoModel()
        model.category = .crop
        model.setAdjustment(.exposure, to: 0.5)
        model.undo()
        let before = model.values
        let drag = model.beginPointerDrag()
        model.change(in: drag) { $0.photo.geometry.crop = EditCrop(x: 0.2, y: 0.2, width: 0.5, height: 0.5) }
        XCTAssertTrue(model.cancelPointerDrag())
        XCTAssertEqual(model.values, before)
        XCTAssertTrue(model.canRedo, "a cancelled drag keeps Redo")
        XCTAssertFalse(model.canUndo)
        model.redo()
        XCTAssertEqual(model.adjustments[.exposure], 0.5)
    }

    func testMenuBarListsVideoAndMarkupCommandsWithTheirKeys() throws {
        let menu = MainMenu.make(openSettings: {}, openActivity: {})
        let items = menu.items.compactMap(\.submenu).flatMap { menu in
            menu.items + menu.items.compactMap(\.submenu).flatMap(\.items)
        }
        func listed(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> Bool {
            items.contains {
                $0.keyEquivalent == key && $0.keyEquivalentModifierMask == modifiers && $0.identifier != nil
            }
        }
        XCTAssertTrue(listed("b", .command), "Split")
        XCTAssertTrue(listed("f", .option), "Freeze Frame")
        XCTAssertTrue(listed("S", .command) || listed("s", [.shift, .command]), "Save Frame")
        for tool in MarkupTool.allCases { XCTAssertTrue(listed(String(tool.key), []), "\(tool)") }
        XCTAssertTrue(listed("r", []), "Ruler")
        XCTAssertTrue(listed("t", []), "Text")
    }

    func testMenuValidationAndKeysShareTheTypingRule() async throws {
        let model = try await photoModel()
        let host = FeatureWindowHost()
        let commands = EditorCommandResponder(model: model) {}
        let session = FeatureWindowHost.EditingSession(
            fileName: nil, readiness: { .closable }, save: { true }, commands: commands)
        let shortcut = EditorKeyboardShortcuts.ShortcutView()
        shortcut.model = model
        let control = FocusableControl(frame: CGRect(x: 0, y: 0, width: 80, height: 20))
        let window = host.show(
            title: "Edit", minimumSize: NSSize(width: 400, height: 300), session: session, onClose: {}
        ) { _ in TestResponders(views: [shortcut, control]).frame(width: 400, height: 300) }
        addTeardownBlock { await host.closeAll() }
        defer { shortcut.stopMonitoring() }
        window.layoutIfNeeded()
        XCTAssertTrue(control.window === window && shortcut.window === window)
        XCTAssertTrue(window.makeFirstResponder(control))
        let menu = MainMenu.make(openSettings: {}, openActivity: {})
        let adjust = try XCTUnwrap(
            menu.items.compactMap(\.submenu).flatMap(\.items).first {
                $0.identifier?.rawValue == EditorCommand.adjust.rawValue
            })
        model.category = .crop
        XCTAssertFalse(commands.validateMenuItem(adjust), "a focused control keeps its plain keys")
        try sendEditorKey("a", window: window)
        XCTAssertEqual(model.category, .crop)
        window.makeFirstResponder(nil)
        XCTAssertTrue(commands.validateMenuItem(adjust))
    }

    func testEditorMenusUseMacOSJapanese() {
        XCTAssertEqual(japanese("Image"), "イメージ")
        XCTAssertEqual(japanese("Show Inspector"), "インスペクタを表示")
        XCTAssertEqual(japanese("Hide Inspector"), "インスペクタを非表示")
        XCTAssertEqual(japanese("Rotate Left"), "左に90度回転")
        XCTAssertEqual(japanese("Show Original (hold M)"), "元の画像を表示（Mキーを長押し）")
    }
}

/// Takes focus like a keyboard-focused slider.
private final class FocusableControl: NSControl {
    override var acceptsFirstResponder: Bool { true }
}
