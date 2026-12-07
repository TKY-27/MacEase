import AppKit
import Engine

/// Shared by the menu bar and keys.
@MainActor
enum EditorCommand: String, CaseIterable {
    case toggleInspector, zoomIn, zoomOut, actualSize, zoomToFit, compare, previousPhoto, nextPhoto
    case video, adjust, styles, crop, markup
    case rotateLeft, rotateRight, flipHorizontal, flipVertical, autoEnhance, resetEdits, saveFrame
    case split, freezeFrame, duplicate
    case bringToFront, bringForward, sendBackward, sendToBack
    case selectTool, penTool, markerTool, pencilTool, eraserTool, redactTool, ruler, text

    /// Clipboard items follow Paste.
    enum Menu { case edit, clipboard, view, image, markup, arrange }

    var menu: Menu {
        switch self {
        case .toggleInspector, .zoomIn, .zoomOut, .actualSize, .zoomToFit, .compare, .previousPhoto, .nextPhoto:
            .view
        case .video, .adjust, .styles, .crop, .markup, .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical,
            .autoEnhance, .resetEdits, .saveFrame:
            .image
        case .split, .freezeFrame: .edit
        case .duplicate: .clipboard
        case .bringToFront, .bringForward, .sendBackward, .sendToBack: .arrange
        case .selectTool, .penTool, .markerTool, .pencilTool, .eraserTool, .redactTool, .ruler, .text: .markup
        }
    }

    /// Separators follow these items.
    var endsGroup: Bool {
        [.toggleInspector, .zoomToFit, .compare, .markup, .flipVertical, .resetEdits, .redactTool].contains(self)
    }

    var arrangement: MarkupArrangement? {
        switch self {
        case .bringToFront: .front
        case .bringForward: .forward
        case .sendBackward: .backward
        case .sendToBack: .back
        default: nil
        }
    }

    var markupTool: MarkupTool? {
        switch self {
        case .selectTool: .select
        case .penTool: .pen
        case .markerTool: .marker
        case .pencilTool: .pencil
        case .eraserTool: .eraser
        case .redactTool: .redact
        default: nil
        }
    }

    var title: String {
        switch self {
        case .toggleInspector: String(localized: "Show Inspector", comment: "View menu item")
        case .zoomIn: String(localized: "Zoom In", comment: "View menu item")
        case .zoomOut: String(localized: "Zoom Out", comment: "View menu item")
        case .actualSize: String(localized: "Actual Size", comment: "View menu item")
        case .zoomToFit: String(localized: "Zoom to Fit", comment: "View menu item")
        case .compare: String(localized: "Compare with Original")
        case .previousPhoto: String(localized: "Previous Photo", comment: "View menu item")
        case .nextPhoto: String(localized: "Next Photo", comment: "View menu item")
        case .video, .adjust, .styles, .crop, .markup: category?.title ?? ""
        case .rotateLeft: String(localized: "Rotate Left")
        case .rotateRight: String(localized: "Rotate Right")
        case .flipHorizontal: String(localized: "Flip Horizontal")
        case .flipVertical: String(localized: "Flip Vertical")
        case .autoEnhance: String(localized: "Auto Enhance")
        case .resetEdits: String(localized: "Reset All Edits")
        case .saveFrame: String(localized: "Save Frame")
        case .split: String(localized: "Split")
        case .freezeFrame: String(localized: "Freeze Frame")
        case .duplicate: String(localized: "Duplicate", comment: "Edit menu item")
        case .bringToFront, .bringForward, .sendBackward, .sendToBack: arrangement?.title ?? ""
        case .selectTool, .penTool, .markerTool, .pencilTool, .eraserTool, .redactTool: markupTool?.title ?? ""
        case .ruler: String(localized: "Ruler")
        case .text: String(localized: "Text")
        }
    }

    /// Photos keys; Keynote's for items.
    var keyEquivalent: String {
        switch self {
        case .toggleInspector: "i"
        case .zoomIn: "+"
        case .zoomOut: "-"
        case .actualSize: "z"
        case .zoomToFit: "0"
        case .compare: "m"
        case .previousPhoto: Self.functionKey(NSLeftArrowFunctionKey)
        case .nextPhoto: Self.functionKey(NSRightArrowFunctionKey)
        case .adjust: "a"
        case .styles: "s"
        case .crop: "c"
        case .rotateLeft, .rotateRight: "r"
        case .autoEnhance: "e"
        case .saveFrame: "s"
        case .split: "b"
        case .freezeFrame: "f"
        case .duplicate: "d"
        case .bringToFront, .bringForward: "f"
        case .sendBackward, .sendToBack: "b"
        case .selectTool, .penTool, .markerTool, .pencilTool, .eraserTool, .redactTool:
            markupTool.map { String($0.key) } ?? ""
        case .ruler: "r"
        case .text: "t"
        case .video, .markup, .flipHorizontal, .flipVertical, .resetEdits: ""
        }
    }

    private static func functionKey(_ code: Int) -> String {
        UnicodeScalar(code).map { String(Character($0)) } ?? ""
    }

    var modifiers: NSEvent.ModifierFlags {
        switch self {
        case .toggleInspector, .rotateRight: [.option, .command]
        case .zoomIn, .zoomOut, .zoomToFit, .rotateLeft, .autoEnhance, .split, .duplicate: .command
        case .saveFrame, .bringToFront, .sendToBack: [.shift, .command]
        case .bringForward, .sendBackward: [.option, .shift, .command]
        case .freezeFrame: .option
        default: []
        }
    }

    /// The key this model accepts.
    func keyEquivalent(in model: MediaEditorModel?) -> String {
        // Video keeps C for segments.
        self == .crop && model?.isVideo == true ? "" : keyEquivalent
    }

    var category: EditorCategory? {
        switch self {
        case .video: .video
        case .adjust: .adjust
        case .styles: .styles
        case .crop: .crop
        case .markup: .markup
        default: nil
        }
    }

    static func matching(
        _ character: String?, modifiers: NSEvent.ModifierFlags, in model: MediaEditorModel
    ) -> EditorCommand? {
        guard let character, !character.isEmpty else { return nil }
        let keys: [String] = character == "=" && modifiers.contains(.command) ? ["+"] : [character]
        return allCases.first { command in
            keys.contains(command.keyEquivalent(in: model))
                && (command.modifiers == modifiers || command == .zoomIn && modifiers == [.command, .shift])
        }
    }

    func isEnabled(_ model: MediaEditorModel) -> Bool {
        guard model.ready, !model.editingLocked else { return false }
        let photo = !model.isVideo
        switch self {
        case .toggleInspector: return model.inspectorAvailable
        case .zoomIn, .zoomOut: return model.isVideo || model.category != .crop
        case .actualSize, .zoomToFit: return photo && model.category != .crop
        case .compare: return true
        case .previousPhoto: return model.adjacentPhoto(-1) != nil
        case .nextPhoto: return model.adjacentPhoto(1) != nil
        case .video: return model.isVideo
        case .adjust, .styles, .crop, .markup, .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical:
            return true
        case .autoEnhance: return photo
        case .resetEdits: return model.canUndo
        case .saveFrame: return model.canSaveFrame
        case .split: return model.isVideo && model.canSplit
        case .freezeFrame: return model.isVideo && model.canInsertFreezeFrame
        case .duplicate: return model.canCopyMarkup
        case .bringToFront, .bringForward, .sendBackward, .sendToBack:
            return arrangement.map(model.canArrange) ?? false
        case .selectTool, .penTool, .markerTool, .pencilTool, .eraserTool, .redactTool, .ruler:
            return model.category == .markup && !model.original
        case .text: return model.category == .markup && !model.original && model.canAddOverlay
        }
    }

    /// Checkmark state in the menu.
    func isOn(_ model: MediaEditorModel) -> Bool {
        switch self {
        case .compare: model.original
        case .actualSize: model.photoZoomStep == .actual
        case .autoEnhance: !model.isVideo && model.values.photo.autoEnhance
        case .ruler: model.ruler != nil
        case .selectTool, .penTool, .markerTool, .pencilTool, .eraserTool, .redactTool: markupTool == model.markupTool
        default: category.map { $0 == model.category } ?? false
        }
    }

    /// Saving a frame needs the job runner.
    func perform(_ model: MediaEditorModel, saveFrame: () -> Void) {
        guard isEnabled(model) else { return }
        switch self {
        case .toggleInspector: model.inspectorShown.toggle()
        case .zoomIn:
            if model.isVideo { model.zoomTimeline(by: 2) } else { model.setPhotoZoom(model.zoom * 2) }
        case .zoomOut:
            if model.isVideo { model.zoomTimeline(by: 0.5) } else { model.setPhotoZoom(model.zoom / 2) }
        case .actualSize: model.toggleActualSize()
        case .zoomToFit: model.setPhotoZoomStep(.fit)
        case .compare: model.original.toggle()
        case .previousPhoto: model.adjacentPhoto(-1).map { model.showPhoto($0) }
        case .nextPhoto: model.adjacentPhoto(1).map { model.showPhoto($0) }
        case .video, .adjust, .styles, .crop, .markup: category.map { model.category = $0 }
        case .rotateLeft: model.rotate(clockwise: false)
        case .rotateRight: model.rotate(clockwise: true)
        case .flipHorizontal: model.flip(horizontal: true)
        case .flipVertical: model.flip(horizontal: false)
        case .autoEnhance: model.change { $0.photo.autoEnhance.toggle() }
        case .resetEdits: model.reset()
        case .saveFrame: saveFrame()
        case .split: model.split()
        case .freezeFrame: model.insertFreezeFrame()
        case .duplicate: model.duplicateMarkup()
        case .bringToFront, .bringForward, .sendBackward, .sendToBack: arrangement.map(model.arrange)
        case .selectTool, .penTool, .markerTool, .pencilTool, .eraserTool, .redactTool:
            markupTool.map { model.markupTool = $0 }
        case .ruler: model.toggleRuler()
        case .text: model.insert(.text)
        }
    }

    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: title, action: #selector(EditorCommandResponder.performEditorCommand(_:)),
            keyEquivalent: keyEquivalent)
        item.keyEquivalentModifierMask = modifiers
        item.identifier = NSUserInterfaceItemIdentifier(rawValue)
        return item
    }
}

/// Puts the editor in the responder chain.
final class EditorCommandResponder: NSResponder, NSMenuItemValidation {
    private let model: MediaEditorModel
    private let saveFrame: () -> Void

    init(model: MediaEditorModel, saveFrame: @escaping () -> Void) {
        self.model = model
        self.saveFrame = saveFrame
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    @objc func performEditorCommand(_ sender: NSMenuItem) {
        command(of: sender)?.perform(model, saveFrame: saveFrame)
    }

    /// The window whose chain holds this responder.
    private var window: NSWindow? {
        var responder = nextResponder
        while let next = responder, !(next is NSWindow) { responder = next.nextResponder }
        return responder as? NSWindow
    }

    @objc private func undo(_ sender: Any?) { model.undo() }
    @objc private func redo(_ sender: Any?) { model.redo() }
    @objc private func delete(_ sender: Any?) { model.deleteSelectedItem() }
    @objc private func cut(_ sender: Any?) { model.cutMarkup() }
    @objc private func copy(_ sender: Any?) { model.copyMarkup() }
    @objc private func paste(_ sender: Any?) { model.pasteMarkup() }
    @objc override func selectAll(_ sender: Any?) { model.selectAllMarkup() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let editable = model.ready && !model.editingLocked
        switch menuItem.action {
        case #selector(undo(_:)): return editable && model.canUndo
        case #selector(redo(_:)): return editable && model.canRedo
        case #selector(delete(_:)): return editable && model.canDeleteSelectedItem
        case #selector(cut(_:)), #selector(copy(_:)): return model.canCopyMarkup
        case #selector(paste(_:)): return model.canPasteMarkup()
        case #selector(selectAll(_:)): return model.canSelectAllMarkup
        default: break
        }
        guard let command = command(of: menuItem) else { return false }
        if command == .toggleInspector {
            menuItem.title =
                model.inspectorShown && model.inspectorAvailable
                ? String(localized: "Hide Inspector", comment: "View menu item")
                : String(localized: "Show Inspector", comment: "View menu item")
        }
        menuItem.keyEquivalent = command.keyEquivalent(in: model)
        menuItem.state = command.isOn(model) ? .on : .off
        let typing =
            menuItem.keyEquivalentModifierMask.subtracting(.shift).isEmpty && !menuItem.keyEquivalent.isEmpty
            && model.focusOwnsPlainKeys(window?.firstResponder)
        return !typing && command.isEnabled(model)
    }

    private func command(of item: NSMenuItem) -> EditorCommand? {
        item.identifier.flatMap { EditorCommand(rawValue: $0.rawValue) }
    }
}

extension MediaEditorModel {
    func editingSession(
        fileName: String?, run: @escaping (Batch, Engine.Settings) -> Task<BatchOutcome?, Never>,
        runFrame: @escaping (Batch, Engine.Settings) -> Task<BatchOutcome?, Never>
    ) -> FeatureWindowHost.EditingSession {
        FeatureWindowHost.EditingSession(
            fileName: fileName, readiness: { self.closeReadiness },
            save: { await self.saveEdits(replacingOriginal: false, run: run) },
            commands: EditorCommandResponder(model: self) { Task { await self.saveFrame(run: runFrame) } })
    }

    /// Menus and keys share this.
    func focusOwnsPlainKeys(_ responder: NSResponder?) -> Bool {
        markupPaletteFocused || responder is NSText || responder is NSControl
    }

    func rotate(clockwise: Bool) {
        change { $0.photo.geometry.rotate(clockwise: clockwise) }
        synchronizeCropAspect()
    }

    func flip(horizontal: Bool) {
        change { $0.photo.geometry.flip(horizontal: horizontal) }
    }

    /// Photos' Z key toggles 100%.
    func toggleActualSize() {
        if photoZoomStep == .actual {
            let restored = zoomBeforeActualSize ?? .fit
            zoomBeforeActualSize = nil
            if case .fit = restored { setPhotoZoomStep(.fit) } else { photoZoom = restored }
        } else {
            zoomBeforeActualSize = photoZoom
            setPhotoZoomStep(.actual)
        }
    }

    /// Arrows step photos without a selection.
    func adjacentPhoto(_ offset: Int) -> URL? {
        guard !isVideo, category != .crop, values.selectedOverlayIDs.isEmpty,
            let index = photoURLs.firstIndex(of: url), photoURLs.indices.contains(index + offset)
        else { return nil }
        return photoURLs[index + offset]
    }

    func showPhoto(_ photo: URL) {
        selectedPhotos = [photo]
        selectPhoto(photo)
    }

    var canDeleteSelectedItem: Bool {
        category == .markup ? !values.selectedOverlayIDs.isEmpty : isVideo && hasSelection
    }

    func deleteSelectedItem() {
        if category == .markup {
            deleteOverlays(values.selectedOverlayIDs)
        } else if isVideo {
            deleteSelection()
        }
    }
}
