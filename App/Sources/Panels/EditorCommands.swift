import AppKit
import Engine

/// Shared by the menu bar and keys.
@MainActor
enum EditorCommand: String, CaseIterable {
    case toggleInspector, zoomIn, zoomOut, actualSize, zoomToFit, compare, previousPhoto, nextPhoto
    case video, adjust, styles, crop, markup
    case rotateLeft, rotateRight, flipHorizontal, flipVertical, autoEnhance, resetEdits

    enum Menu { case view, image }

    var menu: Menu {
        switch self {
        case .toggleInspector, .zoomIn, .zoomOut, .actualSize, .zoomToFit, .compare, .previousPhoto, .nextPhoto:
            .view
        case .video, .adjust, .styles, .crop, .markup, .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical,
            .autoEnhance, .resetEdits:
            .image
        }
    }

    /// Separators follow these items.
    var endsGroup: Bool { [.toggleInspector, .zoomToFit, .compare, .markup, .flipVertical].contains(self) }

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
        }
    }

    /// Photos for Mac keys where defined.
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
        case .video, .markup, .flipHorizontal, .flipVertical, .resetEdits: ""
        }
    }

    private static func functionKey(_ code: Int) -> String {
        UnicodeScalar(code).map { String(Character($0)) } ?? ""
    }

    var modifiers: NSEvent.ModifierFlags {
        switch self {
        case .toggleInspector, .rotateRight: [.option, .command]
        case .zoomIn, .zoomOut, .zoomToFit, .rotateLeft, .autoEnhance: .command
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
        }
    }

    /// Checkmark state in the menu.
    func isOn(_ model: MediaEditorModel) -> Bool {
        switch self {
        case .compare: model.original
        case .actualSize: model.photoZoomStep == .actual
        case .autoEnhance: !model.isVideo && model.values.photo.autoEnhance
        default: category.map { $0 == model.category } ?? false
        }
    }

    func perform(_ model: MediaEditorModel) {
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
        case .flipHorizontal: model.change { $0.photo.geometry.flipHorizontal.toggle() }
        case .flipVertical: model.change { $0.photo.geometry.flipVertical.toggle() }
        case .autoEnhance: model.change { $0.photo.autoEnhance.toggle() }
        case .resetEdits: model.reset()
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

    init(model: MediaEditorModel) {
        self.model = model
        super.init()
    }

    required init?(coder: NSCoder) { nil }

    @objc func performEditorCommand(_ sender: NSMenuItem) {
        command(of: sender)?.perform(model)
    }

    @objc private func undo(_ sender: Any?) { model.undo() }
    @objc private func redo(_ sender: Any?) { model.redo() }
    @objc private func delete(_ sender: Any?) { model.deleteSelectedItem() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let editable = model.ready && !model.editingLocked
        switch menuItem.action {
        case #selector(undo(_:)): return editable && model.canUndo
        case #selector(redo(_:)): return editable && model.canRedo
        case #selector(delete(_:)): return editable && model.canDeleteSelectedItem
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
        // Plain keys belong to text fields.
        let typing =
            menuItem.keyEquivalentModifierMask.isEmpty && !menuItem.keyEquivalent.isEmpty
            && (model.markupPaletteFocused || NSApp.keyWindow?.firstResponder is NSText)
        return !typing && command.isEnabled(model)
    }

    private func command(of item: NSMenuItem) -> EditorCommand? {
        item.identifier.flatMap { EditorCommand(rawValue: $0.rawValue) }
    }
}

extension MediaEditorModel {
    func editingSession(
        fileName: String?, run: @escaping (Batch, Engine.Settings) -> Task<BatchOutcome?, Never>
    ) -> FeatureWindowHost.EditingSession {
        FeatureWindowHost.EditingSession(
            fileName: fileName, hasUnsavedEdits: { self.hasUnsavedEdits }, isSaving: { self.savingBatchID != nil },
            finishSaving: { await self.finishSaving() },
            save: { _ = await self.saveEdits(replacingOriginal: false, run: run) },
            commands: EditorCommandResponder(model: self))
    }

    func rotate(clockwise: Bool) {
        change {
            let crop = $0.photo.geometry.crop
            $0.photo.geometry.quarterTurns = ($0.photo.geometry.quarterTurns + (clockwise ? 1 : 3)) % 4
            $0.photo.geometry.crop =
                clockwise
                ? EditCrop(x: 1 - crop.y - crop.height, y: crop.x, width: crop.height, height: crop.width)
                : EditCrop(x: crop.y, y: 1 - crop.x - crop.width, width: crop.height, height: crop.width)
        }
        synchronizeCropAspect()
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
        guard !isVideo, category != .crop, values.selectedOverlayID == nil,
            let index = photoURLs.firstIndex(of: url), photoURLs.indices.contains(index + offset)
        else { return nil }
        return photoURLs[index + offset]
    }

    func showPhoto(_ photo: URL) {
        selectedPhotos = [photo]
        selectPhoto(photo)
    }

    var canDeleteSelectedItem: Bool {
        category == .markup ? values.selectedOverlayID != nil : isVideo && hasSelection
    }

    func deleteSelectedItem() {
        if category == .markup {
            if let selected = values.selectedOverlayID { deleteOverlay(selected) }
        } else if isVideo {
            deleteSelection()
        }
    }
}
