import AppKit
import SwiftUI
import XCTest

@testable import Engine
@testable import MacEase

extension MediaEditorModelTests {
    func testEveryPhotoEditKindIsUnsavedUntilUndone() async throws {
        let model = try await photoModel(additionalPhoto: true)
        XCTAssertFalse(model.hasUnsavedEdits)
        let edits: [(String, () -> Void)] = [
            ("adjustment", { model.setAdjustment(.exposure, to: 0.5) }),
            ("style", { model.adjustmentBinding(\.style).wrappedValue = .vivid }),
            ("auto enhance", { model.binding(\.photo.autoEnhance).wrappedValue = true }),
            ("rotation", { model.change { $0.photo.geometry.quarterTurns = 1 } }),
            ("flip", { model.change { $0.photo.geometry.flipHorizontal = true } }),
            ("crop", { model.change { $0.photo.geometry.crop = EditCrop(x: 0.1, y: 0.1, width: 0.5, height: 0.5) } }),
            ("markup", { model.insert(.rectangle) }),
        ]
        for (name, edit) in edits {
            edit()
            XCTAssertTrue(model.hasUnsavedEdits, name)
            model.undo()
            XCTAssertFalse(model.hasUnsavedEdits, "undoing the \(name) returns to the saved state")
        }
        model.applyPhotoEdits(toAll: true)
        XCTAssertFalse(model.hasUnsavedEdits, "copying no edits changes nothing")
        model.setAdjustment(.contrast, to: 0.3)
        model.applyPhotoEdits(toAll: true)
        XCTAssertTrue(model.hasUnsavedEdits)
        model.undo()
        XCTAssertTrue(model.hasUnsavedEdits, "the first photo's edit remains")
        model.redo()
        model.reset()
        XCTAssertFalse(model.hasUnsavedEdits, "Reset All Edits returns to the saved state")
    }

    func testSavingClearsUnsavedEditsOnlyOnSuccess() async throws {
        let model = try await photoModel()
        model.setAdjustment(.exposure, to: 0.5)
        func finishing(with result: ItemOutcome) -> (Batch, Engine.Settings) -> Task<BatchOutcome?, Never> {
            { batch, _ in
                Task {
                    BatchOutcome(
                        batchID: batch.id, operation: batch.operation, inputs: [[model.url]], outcomes: [result],
                        clipboardText: nil, reportText: nil, record: nil, historyFailed: false,
                        details: [ItemDetails()])
                }
            }
        }
        let failed = await model.save(replacingOriginal: false, run: finishing(with: .failed(.protectionDiskFull)))
        XCTAssertFalse(failed)
        XCTAssertTrue(model.hasUnsavedEdits)
        let output = model.url.deletingLastPathComponent().appending(path: "photo_edited.png")
        let saved = await model.save(
            replacingOriginal: false, run: finishing(with: .succeeded(outputs: [output], warnings: [])))
        XCTAssertTrue(saved)
        XCTAssertFalse(model.hasUnsavedEdits)
    }

    func testVideoSessionsStartSavedEvenWithPrefilledRangesOrJoinedSources() async throws {
        let prefilled = try await videoModel(range: 0.5...1.5)
        XCTAssertFalse(prefilled.hasUnsavedEdits)
        let joined = try await videoModel(count: 2)
        XCTAssertFalse(joined.hasUnsavedEdits)
        joined.change { $0.speed = 2 }
        XCTAssertTrue(joined.hasUnsavedEdits)
        joined.undo()
        XCTAssertFalse(joined.hasUnsavedEdits)
    }

    func testCancellingAPointerDragRestoresTheValuesAndIgnoresTheRestOfTheDrag() async throws {
        let model = try await photoModel()
        model.category = .crop
        let before = model.values
        let token = model.beginPointerDrag()
        model.change(in: token) { $0.photo.geometry.crop = EditCrop(x: 0.2, y: 0.2, width: 0.5, height: 0.5) }
        XCTAssertTrue(model.hasUnsavedEdits)
        XCTAssertTrue(model.cancelPointerDrag())
        XCTAssertEqual(model.values, before)
        XCTAssertFalse(model.canUndo)
        XCTAssertFalse(model.hasUnsavedEdits)
        model.change(in: token) { $0.photo.geometry.crop = EditCrop(x: 0.3, y: 0.3, width: 0.5, height: 0.5) }
        model.endInteraction(token)
        XCTAssertEqual(model.values, before, "the rest of a cancelled drag is ignored")
        XCTAssertFalse(model.cancelPointerDrag(), "nothing left to cancel")
        model.change { $0.photo.geometry.quarterTurns = 1 }
        XCTAssertTrue(model.canUndo)
    }

    func testCloseAsksOnlyWithUnsavedEditsAndNeverInterruptsASave() {
        XCTAssertEqual(FeatureWindowHost.closeDecision(hasUnsavedEdits: false, isSaving: false), .close)
        XCTAssertEqual(FeatureWindowHost.closeDecision(hasUnsavedEdits: true, isSaving: false), .confirm)
        XCTAssertEqual(FeatureWindowHost.closeDecision(hasUnsavedEdits: true, isSaving: true), .close)
        XCTAssertEqual(FeatureWindowHost.closeDecision(hasUnsavedEdits: false, isSaving: true), .close)
    }

    func testEditorWindowShowsEditsKeepsEscapeAndAsksBeforeClosing() async throws {
        let model = try await photoModel()
        model.category = .markup
        let host = FeatureWindowHost()
        var saves = 0
        var cleanups = 0
        let session = FeatureWindowHost.EditingSession(
            fileName: model.url.lastPathComponent, hasUnsavedEdits: { model.hasUnsavedEdits },
            isSaving: { model.savingBatchID != nil },
            save: {
                saves += 1
                return false
            }, commands: EditorCommandResponder(model: model))
        let window = host.show(
            title: model.url.lastPathComponent, minimumSize: NSSize(width: 400, height: 300), session: session,
            onClose: { cleanups += 1 }
        ) { _ in
            EditorKeyboardShortcuts(model: model, save: {}, saveFrame: {}).frame(width: 400, height: 300)
        }
        addTeardownBlock { await host.closeAll() }
        XCTAssertFalse(window.isDocumentEdited)

        model.insert(.rectangle)
        model.markupTool = .pen
        model.toggleRuler()
        try await unsavedEventually { window.isDocumentEdited }
        let edited = model.values
        let drag = model.beginPointerDrag()
        model.change(in: drag) { $0.photo.geometry.quarterTurns = 2 }
        for _ in 0..<5 { try sendEditorKey("\u{1b}", window: window) }
        window.cancelOperation(nil)
        XCTAssertTrue(window.isVisible, "Escape never closes the editor")
        XCTAssertEqual(model.values, edited, "the first Escape cancelled the drag")
        XCTAssertNil(model.ruler)
        XCTAssertEqual(model.markupTool, .select)
        XCTAssertNil(window.attachedSheet)

        window.performClose(nil)
        let asked = try await sheet(of: window)
        window.endSheet(asked, returnCode: .alertSecondButtonReturn)
        try await unsavedEventually { window.attachedSheet == nil }
        XCTAssertTrue(window.isVisible, "Cancel keeps the editor open")

        window.performClose(nil)
        window.endSheet(try await sheet(of: window), returnCode: .alertFirstButtonReturn)
        try await unsavedEventually { saves == 1 && window.attachedSheet == nil }
        XCTAssertTrue(window.isVisible, "a failed save keeps the editor open")

        model.undo()
        try await unsavedEventually { !window.isDocumentEdited }
        model.insert(.rectangle)
        window.performClose(nil)
        window.endSheet(try await sheet(of: window), returnCode: .alertThirdButtonReturn)
        try await unsavedEventually { cleanups == 1 }
        XCTAssertFalse(window.isVisible, "Don’t Save closes")
        XCTAssertEqual(saves, 1)
    }

    func testUneditedEditorWindowClosesWithoutAsking() async throws {
        let model = try await photoModel()
        let host = FeatureWindowHost()
        var cleanups = 0
        let session = FeatureWindowHost.EditingSession(
            fileName: nil, hasUnsavedEdits: { model.hasUnsavedEdits }, isSaving: { false }, save: { false },
            commands: EditorCommandResponder(model: model))
        let window = host.show(
            title: "Edit", minimumSize: NSSize(width: 400, height: 300), session: session,
            onClose: { cleanups += 1 }
        ) { _ in Color.clear.frame(width: 400, height: 300) }
        addTeardownBlock { await host.closeAll() }
        let mayQuit = await host.confirmClosingEditedWindows()
        XCTAssertTrue(mayQuit, "quitting does not ask")
        window.performClose(nil)
        try await unsavedEventually { cleanups == 1 }
        XCTAssertNil(window.attachedSheet)
    }

    func testJapaneseCloseSheetUsesMacOSWording() {
        XCTAssertEqual(japanese("Don’t Save"), "保存しない")
        XCTAssertEqual(japanese("Save"), "保存")
        XCTAssertEqual(japanese("Cancel"), "キャンセル")
        XCTAssertEqual(japanese("Your edits will be lost if you don’t save them."), "保存しないと、編集内容は失われます。")
    }

    private func sheet(of window: NSWindow) async throws -> NSWindow {
        try await unsavedEventually { window.attachedSheet != nil }
        return try XCTUnwrap(window.attachedSheet)
    }

    private func unsavedEventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out waiting for the editor window")
    }
}
