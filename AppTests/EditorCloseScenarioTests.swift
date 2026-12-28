import AppKit
import SwiftUI
import XCTest

@testable import Engine
@testable import MacEase

/// The interleavings a reviewer found losing work.
extension MediaEditorModelTests {
    func testScenarioCancellingQuitKeepsEveryEditedWindowOpen() async throws {
        let host = FeatureWindowHost()
        addTeardownBlock { await host.closeAll() }
        var windows: [NSWindow] = []
        for index in 0..<2 {
            let model = try await photoModel()
            windows.append(scenarioWindow(host, model, HeldSave(), title: "photo \(index)"))
            model.setAdjustment(.exposure, to: 0.5)
        }
        XCTAssertEqual(host.quitReview(), FeatureWindowHost.QuitReview(editors: 2, saving: false))
        XCTAssertFalse(host.resolveQuit(.cancel))
        XCTAssertFalse(host.resolveQuit(.review))
        XCTAssertTrue(windows.allSatisfy { $0.isVisible && $0.attachedSheet == nil }, "Quit closes nothing itself")

        windows[0].performClose(nil)
        try await scenarioEventually { windows[0].attachedSheet != nil }
        windows[0].endSheet(try XCTUnwrap(windows[0].attachedSheet), returnCode: .alertThirdButtonReturn)
        windows[1].performClose(nil)
        try await scenarioEventually { windows[1].attachedSheet != nil }
        windows[1].endSheet(try XCTUnwrap(windows[1].attachedSheet), returnCode: .alertSecondButtonReturn)
        try await scenarioEventually { !windows[0].isVisible }
        XCTAssertTrue(windows[1].isVisible, "Cancel keeps the second editor")
        XCTAssertEqual(host.quitReview(), FeatureWindowHost.QuitReview(editors: 1, saving: false))
    }

    func testScenarioPressingOThenClosingAnUneditedVideoAsks() async throws {
        let model = try await videoModel()
        let host = FeatureWindowHost()
        addTeardownBlock { await host.closeAll() }
        let window = scenarioWindow(host, model, HeldSave(), title: "clip-0.mp4")
        model.position = model.duration / 2
        model.setTrimBoundaryAtPlayhead(start: false)
        window.performClose(nil)
        try await scenarioEventually { window.attachedSheet != nil || !window.isVisible }
        XCTAssertNotNil(window.attachedSheet, "the trim is asked about once it lands")
    }

    func testScenarioSaveRightAfterOWritesTheNewMarkupEnd() async throws {
        let model = try await videoModel()
        model.category = .markup
        model.seek(0.5)
        _ = try XCTUnwrap(
            model.addOverlay(.redaction(rect: EditCrop(x: 0, y: 0, width: 0.5, height: 1), style: .blur)))
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        let session = model.editingSession(fileName: "clip-0.mp4", run: held.run(model), runFrame: held.run(model))
        model.seek(1.01)
        try await scenarioEventually { model.canSave }
        model.setOverlayBoundaryAtPlayhead(start: false)
        let saving = Task { await session.save() }
        try await scenarioEventually { held.isWaiting || model.saveFailure != nil }
        XCTAssertEqual(held.savedOverlayEnds.first ?? 0, 25.0 / 24, accuracy: 1e-6, "O landed before the save")
        held.finish(succeeding: false, output: model.url)
        _ = await saving.value
        XCTAssertEqual(model.selectedTimedOverlay?.end ?? 0, 25.0 / 24, accuracy: 1e-6)
    }

    func testScenarioJoinedVideoAsksAndAFailedSaveKeepsItOpen() async throws {
        let model = try await videoModel(count: 2)
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        let host = FeatureWindowHost()
        addTeardownBlock { await host.closeAll() }
        let window = scenarioWindow(host, model, held, title: "Edit Video")
        window.performClose(nil)
        try await scenarioEventually { window.attachedSheet != nil || !window.isVisible }
        let sheet = try XCTUnwrap(window.attachedSheet, "joined videos are unsaved output")
        window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        try await scenarioEventually { held.isWaiting }
        held.finish(succeeding: false, output: model.url)
        try await scenarioEventually { model.saveFailure != nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.isVisible, "a failed save keeps the joined video open")
    }

    func testScenarioQuitDuringASaveThatNeverEndsIsAnsweredAtOnce() async throws {
        let model = try await photoModel()
        let held = HeldSave()
        addTeardownBlock { held.cancel() }
        let host = FeatureWindowHost()
        addTeardownBlock { await host.closeAll() }
        _ = scenarioWindow(host, model, held, title: "photo.png")
        model.setAdjustment(.exposure, to: 0.5)
        let run = held.run(model)
        Task { _ = await model.save(replacingOriginal: false, run: run) }
        try await scenarioEventually { held.isWaiting }
        XCTAssertEqual(host.quitReview(), FeatureWindowHost.QuitReview(editors: 1, saving: true))
        XCTAssertFalse(host.resolveQuit(.discard), "a running save is never discarded")
        held.finish(succeeding: false, output: model.url)
    }

    private func scenarioWindow(
        _ host: FeatureWindowHost, _ model: MediaEditorModel, _ held: HeldSave, title: String
    ) -> NSWindow {
        host.show(
            title: title, minimumSize: NSSize(width: 300, height: 200),
            session: model.editingSession(fileName: title, run: held.run(model), runFrame: held.run(model)),
            onClose: {}
        ) { _ in Color.clear.frame(width: 300, height: 200) }
    }

    private func scenarioEventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out")
    }
}

/// An editor reduced to what closing reads.
@MainActor
private final class FakeEditor {
    var edited = false
    var pending = false
    var saving = false
    /// The user agreed to lose it.
    var licensed = false
    var closed = false
    private var save: CheckedContinuation<Bool, Never>?

    var readiness: FeatureWindowHost.Readiness {
        saving ? .saving : pending ? .pending : edited ? .needsSaving : .closable
    }

    func edit() {
        guard !saving else { return }
        edited = true
        licensed = false
    }

    func pressO() {
        guard !saving else { return }
        pending = true
        licensed = false
    }

    func settle() {
        guard pending else { return }
        pending = false
        edited = true
    }

    func runSave() async -> Bool {
        saving = true
        let succeeded = await withCheckedContinuation { save = $0 }
        saving = false
        if succeeded { edited = false }
        return succeeded
    }

    func endSave(succeeding: Bool) {
        save?.resume(returning: succeeding)
        save = nil
    }
}

final class EditorCloseFlowPropertyTests: XCTestCase {
    private enum Event: CaseIterable {
        case edit, pressO, typeInField, settle, startSave, saveSucceeds, saveFails, saveCancelled, close, quit
        case answerSave, answerDontSave, answerCancel, review, discard
    }

    @MainActor
    func testRandomCloseAndQuitSequencesNeverLoseWorkOrGetStuck() async throws {
        try await checkSequences(1...20)
    }

    @MainActor
    func testAdditionalCloseAndQuitSequencesNeverLoseWorkOrGetStuck() async throws {
        try await checkSequences(21...40)
    }

    // XCTest drains AppKit autoreleases between tests.
    @MainActor
    private func checkSequences(_ seeds: ClosedRange<UInt64>) async throws {
        for seed in seeds {
            var random = SeededRandom(seed: seed)
            let host = FeatureWindowHost()
            let fakes = (0..<Int.random(in: 1...3, using: &random)).map { _ in FakeEditor() }
            let windows = fakes.enumerated().map { index, fake in
                host.show(
                    title: "editor \(index)", minimumSize: NSSize(width: 240, height: 160),
                    session: FeatureWindowHost.EditingSession(
                        fileName: nil, readiness: { fake.readiness }, save: { await fake.runSave() },
                        commands: NSResponder()),
                    onClose: {}
                ) { _ in Color.clear.frame(width: 240, height: 160) }
            }
            var terminated = false
            var trace: [String] = []
            for _ in 0..<Int.random(in: 4...14, using: &random) where !terminated {
                let event = Event.allCases.randomElement(using: &random) ?? .edit
                let index = Int.random(in: 0..<fakes.count, using: &random)
                trace.append("\(event)@\(index)")
                terminated = apply(event, fakes[index], windows[index], host: host, fakes: fakes)
                try await Task.sleep(for: .milliseconds(25))
                check(fakes, windows, seed: seed, trace: trace)
            }
            if !terminated { try await quitAsTheUser(host, fakes, windows, seed: seed, trace: trace) }
            check(fakes, windows, seed: seed, trace: trace)
            for fake in fakes { fake.endSave(succeeding: false) }
            await host.closeAll()
        }
    }

    /// `true` once the app may terminate.
    @MainActor
    private func apply(
        _ event: Event, _ fake: FakeEditor, _ window: NSWindow, host: FeatureWindowHost, fakes: [FakeEditor]
    ) -> Bool {
        let blockedBySheet = window.attachedSheet != nil
        switch event {
        case .edit, .typeInField: if !fake.closed, !blockedBySheet { fake.edit() }
        case .pressO: if !fake.closed, !blockedBySheet { fake.pressO() }
        case .settle: fake.settle()
        case .startSave:
            guard !fake.closed, !blockedBySheet, !fake.saving else { return false }
            Task { if await fake.runSave() { window.performClose(nil) } }
        case .saveSucceeds: fake.endSave(succeeding: true)
        case .saveFails, .saveCancelled: fake.endSave(succeeding: false)
        case .close: if !fake.closed { window.performClose(nil) }
        case .answerSave, .answerCancel, .answerDontSave:
            guard let sheet = window.attachedSheet else { return false }
            if event == .answerDontSave { fake.licensed = true }
            let code: NSApplication.ModalResponse =
                switch event {
                case .answerSave: .alertFirstButtonReturn
                case .answerCancel: .alertSecondButtonReturn
                default: .alertThirdButtonReturn
                }
            window.endSheet(sheet, returnCode: code)
        case .quit:
            guard host.quitReview() == nil else { return false }
            let open = fakes.filter { !$0.closed }
            XCTAssertTrue(open.allSatisfy { $0.readiness == .closable }, "Quit allowed over unsaved work")
            return true
        case .review: return host.resolveQuit(.review)
        case .discard:
            let licenses = fakes.map(\.licensed)
            for other in fakes { other.licensed = true }
            if host.resolveQuit(.discard) { return true }
            for (other, license) in zip(fakes, licenses) { other.licensed = license }
        }
        return false
    }

    /// Reviews and answers until Quit proceeds.
    @MainActor
    private func quitAsTheUser(
        _ host: FeatureWindowHost, _ fakes: [FakeEditor], _ windows: [NSWindow], seed: UInt64, trace: [String]
    ) async throws {
        for _ in 0..<20 {
            guard host.quitReview() != nil else { return }
            for fake in fakes {
                fake.settle()
                fake.endSave(succeeding: false)
            }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertFalse(host.resolveQuit(.review))
            for (fake, window) in zip(fakes, windows) where !fake.closed {
                if let sheet = window.attachedSheet {
                    fake.licensed = true
                    window.endSheet(sheet, returnCode: .alertThirdButtonReturn)
                } else {
                    window.performClose(nil)
                }
            }
            try await Task.sleep(for: .milliseconds(50))
            check(fakes, windows, seed: seed, trace: trace)
        }
        XCTAssertNil(host.quitReview(), "seed \(seed) stuck after \(trace)")
    }

    /// Closing needs nothing to lose or leave.
    @MainActor
    private func check(_ fakes: [FakeEditor], _ windows: [NSWindow], seed: UInt64, trace: [String]) {
        for (fake, window) in zip(fakes, windows) where !fake.closed && !window.isVisible {
            fake.closed = true
            XCTAssertTrue(
                fake.licensed || fake.readiness == .closable,
                "seed \(seed): \(window.title) closed while \(fake.readiness) after \(trace)")
        }
    }
}
