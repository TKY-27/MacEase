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
    var isWaiting: Bool { waiting != nil }

    func run(_ model: MediaEditorModel) -> (Batch, Engine.Settings) -> Task<BatchOutcome?, Never> {
        { batch, _ in
            self.runs += 1
            if model.isVideo { self.savedEnds.append(model.values.segments.last?.end ?? -1) }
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
        result = succeeding ? .succeeded(outputs: [output], warnings: []) : .failed(.protectionDiskFull)
        waiting?.resume()
        waiting = nil
    }
}

extension MediaEditorModelTests {
    func testClosingOrQuittingDuringASaveWaitsForItAndKeepsFailedEdits() async throws {
        let model = try await photoModel()
        let output = model.url.deletingLastPathComponent().appending(path: "photo_edited.png")
        let held = HeldSave()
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
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.isVisible, "a running save holds the close")
        XCTAssertNil(window.attachedSheet)
        held.finish(succeeding: false, output: output)
        try await closeFlowEventually { model.savingBatchID == nil && model.saveFailure != nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.isVisible, "a failed save keeps the editor and its edits")
        XCTAssertEqual(cleanups, 0)
        XCTAssertTrue(model.hasUnsavedEdits)

        Task { _ = await model.save(replacingOriginal: false, run: run) }
        try await closeFlowEventually { held.isWaiting }
        let quit = Task { await host.requestQuit() }
        try await Task.sleep(for: .milliseconds(200))
        held.finish(succeeding: false, output: output)
        let quitAfterFailure = await quit.value
        XCTAssertFalse(quitAfterFailure, "a failed save cancels quitting")
        XCTAssertTrue(window.isVisible)

        Task { _ = await model.save(replacingOriginal: false, run: run) }
        try await closeFlowEventually { held.isWaiting }
        window.performClose(nil)
        held.finish(succeeding: true, output: output)
        try await closeFlowEventually { cleanups == 1 }
        XCTAssertFalse(window.isVisible, "a successful save then closes")
    }

    func testQuitNeverClosesAWindowEditedWhileAnotherWindowAsks() async throws {
        // Some other window was checked earlier.
        for askingIndex in 0..<3 {
            let host = FeatureWindowHost()
            var entries: [(model: MediaEditorModel, window: NSWindow)] = []
            for index in 0..<3 {
                let model = try await photoModel()
                let window = host.show(
                    title: "photo \(index)", minimumSize: NSSize(width: 300, height: 200),
                    session: model.editingSession(
                        fileName: "photo \(index)", run: HeldSave().run(model), runFrame: HeldSave().run(model)),
                    onClose: {}
                ) { _ in Color.clear.frame(width: 300, height: 200) }
                entries.append((model, window))
            }
            let asking = entries[askingIndex]
            asking.model.setAdjustment(.exposure, to: 0.5)
            var quitFinished = false
            let quit = Task {
                let mayQuit = await host.requestQuit()
                quitFinished = true
                return mayQuit
            }
            let first = try await closeFlowSheet(of: asking.window)
            for (index, other) in entries.enumerated() where index != askingIndex {
                other.model.setAdjustment(.contrast, to: 0.3)
            }
            var answered: Set<ObjectIdentifier> = [ObjectIdentifier(asking.window)]
            asking.window.endSheet(first, returnCode: .alertThirdButtonReturn)
            let deadline = ContinuousClock.now + .seconds(20)
            while !quitFinished, ContinuousClock.now < deadline {
                for entry in entries {
                    if let sheet = entry.window.attachedSheet {
                        answered.insert(ObjectIdentifier(entry.window))
                        entry.window.endSheet(sheet, returnCode: .alertThirdButtonReturn)
                    }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let mayQuit = await quit.value
            XCTAssertTrue(mayQuit)
            for entry in entries {
                XCTAssertTrue(
                    entry.window.isVisible || answered.contains(ObjectIdentifier(entry.window)),
                    "\(entry.window.title) closed with edits nobody answered for")
            }
            await host.closeAll()
        }
    }

    func testCloseSheetSaveSettlesPendingTrimsLikeTheToolbar() async throws {
        let model = try await videoModel()
        let held = HeldSave()
        let session = model.editingSession(fileName: "clip-0.mp4", run: held.run(model), runFrame: held.run(model))
        model.position = model.duration / 2
        model.setTrimBoundaryAtPlayhead(start: false)
        let saving = Task { await session.save() }
        try await closeFlowEventually { held.isWaiting || model.saveFailure != nil }
        held.finish(succeeding: false, output: model.url)
        _ = await saving.value
        let settled = try XCTUnwrap(model.values.segments.last?.end)
        XCTAssertLessThan(settled, model.duration, "O moved the end")
        XCTAssertEqual(held.savedEnds, [settled], "the sheet saves the settled end, as the toolbar does")
        model.invalidFields.insert("speed")
        await session.save()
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
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        first.performClose(nil)
        try await closeFlowEventually { gate != nil }
        XCTAssertEqual(NSApp.activationPolicy(), .regular, "the first editor is still closing")
        let second = host.show(
            title: "second", minimumSize: NSSize(width: 300, height: 200),
            session: other.editingSession(
                fileName: "second", run: HeldSave().run(other), runFrame: HeldSave().run(other)), onClose: {}
        ) { _ in Color.clear.frame(width: 300, height: 200) }
        gate?.resume()
        try await closeFlowEventually { cleanedUp }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(NSApp.activationPolicy(), .regular, "the second editor keeps the menu bar")
        second.performClose(nil)
        try await closeFlowEventually { NSApp.activationPolicy() == .accessory }
    }

    func testSaveProgressAndProblemsUseTheViewerStatusArea() async throws {
        let model = try await photoModel()
        model.inspectorShown = false
        model.setAdjustment(.exposure, to: 0.5)
        let held = HeldSave()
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

    private func closeFlowEventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out waiting for the close flow")
    }

    private static func texts(in view: NSView?) -> [String] {
        guard let view else { return [] }
        let own = (view as? NSTextField).map { [$0.stringValue] } ?? []
        return own + view.subviews.flatMap { texts(in: $0) }
    }
}
