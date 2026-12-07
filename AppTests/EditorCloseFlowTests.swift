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
            session: model.editingSession(fileName: "photo.png", run: held.run(model)), onClose: { cleanups += 1 }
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
        let quit = Task { await host.confirmClosingEditedWindows() }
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

    private func closeFlowEventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out waiting for the close flow")
    }
}
