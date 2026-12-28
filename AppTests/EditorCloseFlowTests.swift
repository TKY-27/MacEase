import AppKit
import SwiftUI
import XCTest

@testable import Engine
@testable import MacEase

/// Holds a save until released.
@MainActor
final class HeldSave {
    private var waiting: CheckedContinuation<Void, Never>?
    private var result = ItemOutcome.failed(.protectionDiskFull)
    private(set) var runs = 0
    private(set) var savedEnds: [Double] = []
    private(set) var savedOverlayEnds: [Double] = []
    var isWaiting: Bool { waiting != nil }

    func run(_ model: MediaEditorModel) -> (Batch, Engine.Settings) -> Task<BatchOutcome?, Never> {
        { batch, _ in
            self.runs += 1
            if model.isVideo { self.savedEnds.append(model.values.segments.last?.end ?? -1) }
            if let overlay = model.values.overlays.first { self.savedOverlayEnds.append(overlay.end) }
            return Task {
                await withCheckedContinuation { self.waiting = $0 }
                return BatchOutcome(
                    batchID: batch.id, operation: batch.operation, inputs: batch.items.map(\.inputs),
                    outcomes: batch.items.map { _ in self.result }, clipboardText: nil, reportText: nil,
                    record: nil, historyFailed: false, details: batch.items.map { _ in ItemDetails() })
            }
        }
    }

    func finish(succeeding: Bool, output: URL) {
        end(succeeding ? .succeeded(outputs: [output], warnings: []) : .failed(.protectionDiskFull))
    }

    /// What JobCenter's cancellation reports.
    func cancel() { end(.failed(.cancelled)) }

    private func end(_ outcome: ItemOutcome) {
        result = outcome
        waiting?.resume()
        waiting = nil
    }
}

extension MediaEditorModelTests {
    func testClosingOrQuittingDuringASaveIsRefusedAndKeepsTheEdits() async throws {
        let model = try await photoModel()
        let output = model.url.deletingLastPathComponent().appending(path: "photo_edited.png")
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        let host = FeatureWindowHost()
        var cleanups = 0
        let window = host.show(
            title: "photo.png", minimumSize: NSSize(width: 400, height: 300),
            session: model.editingSession(fileName: "photo.png", run: held.run(model), runFrame: held.run(model)),
            onClose: { cleanups += 1 }
        ) { _ in Color.clear.frame(width: 400, height: 300) }
        addTeardownBlock { await host.closeAll() }
        model.setAdjustment(.exposure, to: 0.5)

        let run = held.run(model)
        Task { _ = await model.save(replacingOriginal: false, run: run) }
        try await closeFlowEventually { held.isWaiting }
        window.performClose(nil)
        XCTAssertTrue(window.isVisible, "a running save refuses the close")
        XCTAssertNil(window.attachedSheet)
        XCTAssertEqual(host.quitReview(), FeatureWindowHost.QuitReview(editors: 1, saving: true))
        let titles = FeatureWindowHost.quitAlert(FeatureWindowHost.QuitReview(editors: 1, saving: true)).buttons
            .map(\.title)
        XCTAssertFalse(titles.contains("Discard Changes"), "nothing can be discarded during a save")
        XCTAssertFalse(host.resolveQuit(.discard))
        held.finish(succeeding: false, output: output)
        try await closeFlowEventually { model.savingBatchID == nil && model.saveFailure != nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.isVisible, "a refused close is not queued")
        XCTAssertEqual(cleanups, 0)
        XCTAssertTrue(model.hasUnsavedEdits)

        window.performClose(nil)
        window.endSheet(try await closeFlowSheet(of: window), returnCode: .alertFirstButtonReturn)
        try await closeFlowEventually { held.isWaiting }
        window.performClose(nil)
        XCTAssertNil(window.attachedSheet, "a close during the sheet's save does nothing")
        held.finish(succeeding: true, output: output)
        try await closeFlowEventually { cleanups == 1 }
        XCTAssertFalse(window.isVisible, "the sheet's successful save closes")
    }

    func testCancellingTheSheetsSaveKeepsTheEditorAndItsEdits() async throws {
        let model = try await photoModel()
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        let host = FeatureWindowHost()
        var cleanups = 0
        let window = host.show(
            title: "photo.png", minimumSize: NSSize(width: 400, height: 300),
            session: model.editingSession(fileName: "photo.png", run: held.run(model), runFrame: held.run(model)),
            onClose: { cleanups += 1 }
        ) { _ in Color.clear.frame(width: 400, height: 300) }
        addTeardownBlock { await host.closeAll() }
        model.setAdjustment(.exposure, to: 0.5)
        let edited = model.values
        window.performClose(nil)
        window.endSheet(try await closeFlowSheet(of: window), returnCode: .alertFirstButtonReturn)
        try await closeFlowEventually { held.isWaiting }
        held.cancel()
        try await closeFlowEventually { model.savingBatchID == nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.isVisible)
        XCTAssertEqual(cleanups, 0)
        XCTAssertEqual(model.values, edited)
        XCTAssertNil(model.saveFailure, "cancelling is not a failure")
        window.performClose(nil)
        let again = try await closeFlowSheet(of: window)
        window.endSheet(again, returnCode: .alertSecondButtonReturn)
    }

    func testSavingStateShowsACancelControlTheDisabledEditorKeepsUsable() async throws {
        var presses = 0
        let view = NSHostingView(
            rootView: EditorSaveProgress(batch: nil, title: Text("Saving…")) { presses += 1 }.disabled(true))
        view.frame.size = view.fittingSize
        let window = hostedWindow(view, frame: CGRect(origin: .zero, size: view.fittingSize))
        window.level = .belowDesktop
        window.orderFront(nil)
        defer { window.close() }
        view.layoutSubtreeIfNeeded()
        // macOS 26 drops same-turn clicks.
        try await Task.sleep(for: .milliseconds(100))
        let point = NSPoint(x: view.bounds.maxX - 8, y: view.bounds.midY)
        let button = try XCTUnwrap(view.hitTest(view.convert(point, to: view.superview)) as? NSButton)
        XCTAssertTrue(button.isEnabled)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: type, location: view.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let down = try event(.leftMouseDown)
        // AppKit may track synchronously until mouse-up.
        NSApp.postEvent(try event(.leftMouseUp), atStart: false)
        window.sendEvent(down)
        try await closeFlowEventually { presses == 1 }

        let model = try await photoModel()
        model.inspectorShown = false
        model.setAdjustment(.exposure, to: 0.5)
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        Task { _ = await model.save(replacingOriginal: false, run: held.run(model)) }
        try await closeFlowEventually { held.isWaiting }
        XCTAssertEqual(EditorViewerStatus.content(model), model.savingBatchID.map(EditorViewerStatus.Content.saving))
        held.cancel()
        try await closeFlowEventually { model.savingBatchID == nil }
        XCTAssertTrue(model.hasUnsavedEdits, "a cancelled save keeps the edits")
        XCTAssertNil(model.saveFailure)
    }

    func testCloseSheetSaveSettlesPendingTrimsLikeTheToolbar() async throws {
        let model = try await videoModel()
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        let session = model.editingSession(fileName: "clip-0.mp4", run: held.run(model), runFrame: held.run(model))
        model.position = model.duration / 2
        model.setTrimBoundaryAtPlayhead(start: false)
        let saving = Task { await session.save() }
        try await closeFlowEventually { held.isWaiting || model.saveFailure != nil }
        held.finish(succeeding: false, output: model.url)
        let failed = await saving.value
        XCTAssertFalse(failed)
        let settled = try XCTUnwrap(model.values.segments.last?.end)
        XCTAssertLessThan(settled, model.duration, "O moved the end")
        XCTAssertEqual(held.savedEnds, [settled], "the sheet saves the settled end, as the toolbar does")
        model.invalidFields.insert("speed")
        let refused = await session.save()
        XCTAssertFalse(refused)
        XCTAssertEqual(held.runs, 1, "an invalid field refuses the save")
        XCTAssertEqual(model.saveFailure, String(localized: "Enter a valid number first."))
    }

    func testCloseSheetUsesTheStandardMacOSWording() async throws {
        XCTAssertEqual(
            japanese("Do you want to save the changes made to the document “%@”?"), "書類“%@”に加えた変更を保存しますか?")
        XCTAssertEqual(japanese("Your changes will be lost if you don’t save them."), "保存しないと、変更内容は失われます。")
        let model = try await photoModel()
        let host = FeatureWindowHost()
        let window = host.show(
            title: "photo.png", minimumSize: NSSize(width: 400, height: 300),
            session: model.editingSession(
                fileName: "photo.png", run: HeldSave().run(model), runFrame: HeldSave().run(model)), onClose: {}
        ) { _ in Color.clear.frame(width: 400, height: 300) }
        addTeardownBlock { await host.closeAll() }
        model.setAdjustment(.exposure, to: 0.5)
        window.performClose(nil)
        let sheet = try await closeFlowSheet(of: window)
        let texts = Self.texts(in: sheet.contentView)
        XCTAssertTrue(texts.contains("Do you want to save the changes made to the document “photo.png”?"), "\(texts)")
        XCTAssertTrue(texts.contains("Your changes will be lost if you don’t save them."), "\(texts)")
        window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
    }

    func testQuitAlertUsesAppKitsQuitWording() {
        let alert = FeatureWindowHost.quitAlert(FeatureWindowHost.QuitReview(editors: 2, saving: false))
        XCTAssertEqual(
            alert.messageText,
            "You have 2 MacEase documents with unsaved changes. Do you want to review these changes before quitting?")
        XCTAssertEqual(alert.informativeText, "If you don’t review your documents, all your changes will be lost.")
        XCTAssertEqual(alert.buttons.map(\.title), ["Review Changes…", "Cancel", "Discard Changes"])
        XCTAssertTrue(alert.buttons[2].hasDestructiveAction)
        let one = FeatureWindowHost.quitAlert(FeatureWindowHost.QuitReview(editors: 1, saving: true))
        XCTAssertTrue(one.messageText.hasPrefix("You have 1 MacEase document with"), one.messageText)
        XCTAssertEqual(one.informativeText, "A save is in progress. Quit again when it finishes.")
        XCTAssertEqual(one.buttons.map(\.title), ["Review Changes…", "Cancel"])
        XCTAssertEqual(
            japanese(
                "You have %lld MacEase documents with unsaved changes. Do you want to review these changes before quitting?"
            ), "変更内容を保存していない%lld個のMacEase書類があります。終了する前にこれらの変更内容を確認しますか?")
        XCTAssertEqual(
            japanese("If you don’t review your documents, all your changes will be lost."), "書類を確認しないと、すべての変更内容が失われます。")
        XCTAssertEqual(japanese("Review Changes…"), "変更内容を確認…")
        XCTAssertEqual(japanese("Discard Changes"), "変更内容を破棄")
        XCTAssertEqual(japanese("A save is in progress. Quit again when it finishes."), "保存中です。完了してから、もう一度終了してください。")
        XCTAssertEqual(japanese("Cancel Saving"), "保存をキャンセル")
    }

    func testNeutralStyleIntensityAndHalfTurnFlipsAreNotUnsavedAndCloseAtOnce() async throws {
        let model = try await photoModel()
        model.adjustmentBinding(\.style).wrappedValue = .vivid
        model.adjustmentBinding(\.styleIntensity).wrappedValue = 0.4
        model.adjustmentBinding(\.style).wrappedValue = .original
        XCTAssertFalse(model.hasUnsavedEdits, "intensity without a style writes nothing")
        XCTAssertFalse(model.canSave)
        let unused = HeldSave()
        let savedNothing = await model.saveEdits(replacingOriginal: false, run: unused.run(model))
        XCTAssertTrue(savedNothing, "Save with nothing to write lets the window close")
        XCTAssertEqual(unused.runs, 0)
        XCTAssertNil(model.saveFailure)
        model.flip(horizontal: true)
        model.flip(horizontal: false)
        model.rotate(clockwise: true)
        model.rotate(clockwise: true)
        XCTAssertFalse(model.hasUnsavedEdits, "both flips and a half turn give the original picture")
        XCTAssertFalse(model.canSave)
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        let host = FeatureWindowHost()
        var cleanups = 0
        let window = host.show(
            title: "photo.png", minimumSize: NSSize(width: 400, height: 300),
            session: model.editingSession(fileName: "photo.png", run: held.run(model), runFrame: held.run(model)),
            onClose: { cleanups += 1 }
        ) { _ in Color.clear.frame(width: 400, height: 300) }
        addTeardownBlock { await host.closeAll() }
        window.performClose(nil)
        try await closeFlowEventually { cleanups == 1 }
        XCTAssertEqual(held.runs, 0, "nothing to write creates no job")

        let video = try await videoModel()
        video.adjustmentBinding(\.style).wrappedValue = .warm
        video.adjustmentBinding(\.styleIntensity).wrappedValue = 0.3
        video.adjustmentBinding(\.style).wrappedValue = .original
        XCTAssertFalse(video.hasUnsavedEdits)
        XCTAssertFalse(video.canSave)
    }

    func testComparisonHostKeepsTheOpenEditorsActivationPolicy() async {
        let editors = FeatureWindowHost()
        let comparisons = FeatureWindowHost()
        let session = FeatureWindowHost.EditingSession(
            fileName: "photo.png", readiness: { .closable }, save: { true }, commands: NSResponder())
        editors.show(title: "Photo", session: session, onClose: {}) { _ in Color.clear }
        let policy = NSApp.activationPolicy()
        XCTAssertEqual(editors.wantedActivationPolicy, .regular)
        if HostConfiguration.current.interactive { XCTAssertEqual(policy, .regular) }
        comparisons.show(title: "Comparison", onClose: {}) { _ in Color.clear }
        XCTAssertEqual(comparisons.wantedActivationPolicy, .regular)
        XCTAssertEqual(NSApp.activationPolicy(), policy)
        await comparisons.closeAll()
        XCTAssertEqual(comparisons.wantedActivationPolicy, .regular)
        XCTAssertEqual(NSApp.activationPolicy(), policy)
        await editors.closeAll()
        XCTAssertEqual(comparisons.wantedActivationPolicy, .accessory)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
    }

    func testEditorActivationWaitsUntilTheLastEditorHasClosed() async throws {
        XCTAssertEqual(FeatureWindowHost.activationPolicy(openEditors: 0), .accessory)
        XCTAssertEqual(FeatureWindowHost.activationPolicy(openEditors: 1), .regular)
        XCTAssertEqual(FeatureWindowHost.activationPolicy(openEditors: 2), .regular)
        let model = try await photoModel()
        let other = try await photoModel()
        let host = FeatureWindowHost()
        addTeardownBlock { await host.closeAll() }
        var gate: CheckedContinuation<Void, Never>?
        var cleanedUp = false
        let first = host.show(
            title: "first", minimumSize: NSSize(width: 300, height: 200),
            session: model.editingSession(
                fileName: "first", run: HeldSave().run(model), runFrame: HeldSave().run(model)),
            onClose: {
                await withCheckedContinuation { gate = $0 }
                cleanedUp = true
            }
        ) { _ in Color.clear.frame(width: 300, height: 200) }
        XCTAssertEqual(host.wantedActivationPolicy, .regular)
        first.performClose(nil)
        try await closeFlowEventually { gate != nil }
        XCTAssertEqual(host.wantedActivationPolicy, .regular, "the first editor is still closing")
        XCTAssertEqual(FeatureWindowHost().wantedActivationPolicy, .regular)
        let second = host.show(
            title: "second", minimumSize: NSSize(width: 300, height: 200),
            session: other.editingSession(
                fileName: "second", run: HeldSave().run(other), runFrame: HeldSave().run(other)), onClose: {}
        ) { _ in Color.clear.frame(width: 300, height: 200) }
        gate?.resume()
        try await closeFlowEventually { cleanedUp }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(host.wantedActivationPolicy, .regular, "the second editor keeps the menu bar")
        second.performClose(nil)
        try await closeFlowEventually { host.wantedActivationPolicy == .accessory }
        XCTAssertEqual(NSApp.activationPolicy(), .accessory, "the test host never shows in the Dock")
    }

    func testSaveProgressAndProblemsUseTheViewerStatusArea() async throws {
        let model = try await photoModel()
        model.inspectorShown = false
        model.setAdjustment(.exposure, to: 0.5)
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        Task { _ = await model.save(replacingOriginal: false, run: held.run(model)) }
        try await closeFlowEventually { held.isWaiting }
        XCTAssertEqual(EditorViewerStatus.content(model), model.savingBatchID.map(EditorViewerStatus.Content.saving))
        model.inspectorShown = true
        XCTAssertNil(EditorViewerStatus.content(model), "the inspector foot shows it")
        model.inspectorShown = false
        held.finish(succeeding: false, output: model.url)
        try await closeFlowEventually { model.saveFailure != nil }
        XCTAssertEqual(EditorViewerStatus.content(model), model.saveFailure.map(EditorViewerStatus.Content.problem))
    }

    private func closeFlowSheet(of window: NSWindow) async throws -> NSWindow {
        try await closeFlowEventually { window.attachedSheet != nil }
        return try XCTUnwrap(window.attachedSheet)
    }

    private func closeFlowEventually(
        file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out waiting for the close flow", file: file, line: line)
    }

    private static func texts(in view: NSView?) -> [String] {
        guard let view else { return [] }
        let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
        return own + view.subviews.flatMap { texts(in: $0) }
    }
}
