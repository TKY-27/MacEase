import AppKit
import SwiftUI
import UserNotifications
import XCTest

@testable import Engine
@testable import MacEase

@MainActor
final class FinderFocusAndActivityTests: XCTestCase {
    func testInputPanelsStayInTheirSpaceAndOnlyStorageJoinsFinder() throws {
        let panel = InputPanel(title: "Input")
        defer { panel.close() }
        XCTAssertEqual(panel.level, .normal)
        XCTAssertEqual(panel.collectionBehavior, [.fullScreenAuxiliary])

        let host = PanelHost()
        host.show(title: "Result") { _ in Text("Result") }
        let result = try XCTUnwrap(NSApp.windows.first { $0.delegate === host })
        defer { result.close() }
        XCTAssertTrue(result is InputPanel)
        XCTAssertEqual(result.collectionBehavior, [.fullScreenAuxiliary])
        XCTAssertEqual(result.level, HostConfiguration.current.interactive ? .normal : .belowDesktop)

        let bar = FinderStorageBarPanel(content: NSView())
        defer { bar.close() }
        XCTAssertTrue(bar.collectionBehavior.contains(.canJoinAllApplications))
        XCTAssertTrue(bar.ignoresMouseEvents)
        XCTAssertFalse(bar.canBecomeKey)
    }

    func testQuartzPointsUseThePrimaryScreenEvenOnDisplaysAboveAndLeft() {
        let primary = CGRect(x: 0, y: 0, width: 1440, height: 900)
        XCTAssertEqual(
            FinderContextClickMonitor.screenPoint(CGPoint(x: 25, y: 160), primary: primary),
            CGPoint(x: 25, y: 740))
        XCTAssertEqual(
            FinderContextClickMonitor.screenPoint(CGPoint(x: -300, y: -210), primary: primary),
            CGPoint(x: -300, y: 1110))
        XCTAssertEqual(
            FinderContextClickMonitor.screenPoint(CGPoint(x: 1520, y: 970), primary: primary),
            CGPoint(x: 1520, y: -70))
    }

    func testPassiveTapUsesTheOriginalWindowAndRejectsDelayedOrRetargetedClicks() throws {
        XCTAssertEqual(FinderContextClickMonitor.tapOptions, .listenOnly)
        let point = CGPoint(x: 80, y: 130)
        let event = try XCTUnwrap(
            CGEvent(mouseEventSource: nil, mouseType: .rightMouseDown, mouseCursorPosition: point, mouseButton: .right))
        event.timestamp = 10_000_000_000
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 47)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 42)
        let click = FinderContextClickMonitor.Click(event)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 0)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 0)
        XCTAssertEqual(
            click.targetWindow(finderPID: 42, uptime: 10.5) { _ in
                XCTFail("The pointer is over another window now")
                return 91
            }, 47)
        XCTAssertNil(click.targetWindow(finderPID: 43, uptime: 10.2) { _ in 91 })
        XCTAssertNil(click.targetWindow(finderPID: 42, uptime: 10.501) { _ in 91 })
        let unknown = FinderContextClickMonitor.Click(event)
        XCTAssertNil(
            unknown.targetWindow(finderPID: 42, uptime: 10.1) { _ in
                XCTFail("The original window may have closed")
                return 91
            })
        let mouse = try XCTUnwrap(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 10, windowNumber: 53,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let captured = try XCTUnwrap(FinderContextClickMonitor.Click(mouse))
        XCTAssertEqual(captured.windowNumber, 53)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 42)
        let fallback = FinderContextClickMonitor.Click(event)
        XCTAssertNil(fallback.targetWindow(finderPID: 42, uptime: 10.1))
        XCTAssertEqual(
            fallback.targetWindow(finderPID: 42, uptime: 10.1) { location in
                XCTAssertEqual(location, point)
                return 91
            }, 91)
        XCTAssertNil(fallback.targetWindow(finderPID: 42, uptime: 10.1) { _ in 0 })
    }

    func testDelayedLeftClickCanOrderOnlyTheCapturedFinderWindowWithoutTakingFocus() throws {
        let event = try XCTUnwrap(
            CGEvent(
                mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left))
        event.timestamp = 10_000_000_000
        event.flags = []
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 47)
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 42)
        let click = FinderContextClickMonitor.Click(event)
        for uptime in [10.5, 10.55, 10.6] {
            let monitor = FinderContextClickMonitor()
            var orders: [CGWindowID] = []
            var activated = false
            monitor.onDirectLeftClickFinderWindow = { window, _ in orders.append(window) }
            let id = try XCTUnwrap(click.targetWindow(finderPID: 42, uptime: uptime))
            for owner in [43, 42] {
                monitor.focusFinder(
                    click, windowID: id, record: [kCGWindowOwnerPID as String: owner, kCGWindowLayer as String: 0],
                    finderPID: 42, panelIsKey: true, uptime: uptime
                ) {
                    activated = true
                    return true
                }
                if owner == 43 {
                    XCTAssertTrue(orders.isEmpty)
                    XCTAssertFalse(activated)
                }
            }
            XCTAssertEqual(orders, [47])
            XCTAssertEqual(activated, uptime == 10.5)
        }
        XCTAssertNil(click.targetWindow(finderPID: 42, uptime: 10.601))
        XCTAssertNil(click.targetWindow(finderPID: 42, uptime: 9.99))
        XCTAssertNil(click.targetWindow(finderPID: 43, uptime: 10.55))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 0)
        XCTAssertNil(FinderContextClickMonitor.Click(event).targetWindow(finderPID: 42, uptime: 10.55))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: 42)
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: 0)
        XCTAssertNil(
            FinderContextClickMonitor.Click(event).targetWindow(finderPID: 42, uptime: 10.55) { _ in
                XCTFail("A delayed click must not search the current screen")
                return 47
            })
    }

    func testOnlyVisibleActivityOnTheCurrentSpaceSuppressesABanner() {
        let panel = SpacePanel(contentRect: .zero, styleMask: [.nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .belowDesktop
        defer { panel.orderOut(nil) }
        XCTAssertFalse(ActivityWindow.isPresented(panel))
        panel.orderFrontRegardless()
        XCTAssertTrue(ActivityWindow.isPresented(panel))
        panel.currentSpace = false
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(ActivityWindow.isPresented(panel))
    }

    func testTwentyResultLimitEvictsByCompletionInsteadOfStart() throws {
        for survivor in [0, 1, 2] {
            let activity = try makeActivity()
            let jobs = (0...20).map { _ in batchResult([.failed(.encodeFailed("fixture"))]) }
            for (batch, _) in jobs { activity.started(batch) }
            for index in Array(1...20) + [0] {
                let (batch, outcome) = jobs[index]
                XCTAssertTrue(activity.finished(batch, outcome: outcome))
            }
            for index in jobs.indices where index != survivor { activity.dismissBatch(jobs[index].0.batchID) }
            XCTAssertEqual(isVisible(activity), survivor != 1)
            activity.dismissBatch(jobs[survivor].0.batchID)
        }
    }

    func testContextClicksOrPanelHandoffRequireAnOrdinaryFinderWindow() {
        let owner = kCGWindowOwnerPID as String
        let layer = kCGWindowLayer as String
        let pid: pid_t = 42
        XCTAssertTrue(FinderContextClickMonitor.isFinderWindow([owner: pid, layer: 0], finderPID: pid))
        XCTAssertFalse(FinderContextClickMonitor.isFinderWindow([owner: 43, layer: 0], finderPID: pid))
        XCTAssertFalse(FinderContextClickMonitor.isFinderWindow([owner: pid, layer: 3], finderPID: pid))
        XCTAssertFalse(FinderContextClickMonitor.isFinderWindow([owner: pid, layer: -1], finderPID: pid))
        XCTAssertFalse(FinderContextClickMonitor.isFinderWindow([owner: pid], finderPID: pid))
        XCTAssertFalse(FinderContextClickMonitor.isFinderWindow([layer: 0], finderPID: pid))

        XCTAssertTrue(FinderContextClickMonitor.shouldFocus(.rightMouseDown, control: false, panelIsKey: false))
        XCTAssertTrue(FinderContextClickMonitor.shouldFocus(.leftMouseDown, control: true, panelIsKey: false))
        XCTAssertTrue(FinderContextClickMonitor.shouldFocus(.leftMouseDown, control: false, panelIsKey: true))
        XCTAssertFalse(FinderContextClickMonitor.shouldFocus(.leftMouseDown, control: false, panelIsKey: false))
        XCTAssertFalse(FinderContextClickMonitor.shouldFocus(.rightMouseUp, control: true, panelIsKey: true))
    }

    func testSuccessSkipsAndCancellationDisappearInTheFinishingTurn() throws {
        let activity = try makeActivity()
        let success = ItemOutcome.succeeded(outputs: [], warnings: [])
        let skipped = ItemOutcome.skipped(.alreadyDone)
        let cases: [[ItemOutcome]] = [
            [success], [.succeeded(outputs: [], warnings: [.metadataDropped])],
            [skipped], [success, skipped], [.failed(.cancelled)], [success, .failed(.cancelled)],
        ]
        for results in cases {
            for manual in [false, true] {
                let (batch, outcome) = batchResult(results)
                activity.started(batch)
                if manual { activity.show(activating: false) }
                XCTAssertEqual(isVisible(activity), manual)
                XCTAssertFalse(activity.finished(batch, outcome: outcome))
                XCTAssertFalse(isVisible(activity))
                activity.show(activating: false)
                XCTAssertFalse(isVisible(activity))
            }
        }
    }

    func testPartialAndHistoryFailuresOpenImmediatelyAndClosingForgetsThem() throws {
        let activity = try makeActivity()
        let success = ItemOutcome.succeeded(outputs: [], warnings: [])
        let (running, completed) = batchResult([success])
        activity.started(running)
        let (mixed, failed) = batchResult([success, .failed(.encodeFailed("fixture"))])
        activity.started(mixed)
        XCTAssertTrue(activity.finished(mixed, outcome: failed))
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(panel.collectionBehavior, [.fullScreenAuxiliary])
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        activity.dismissBatch(mixed.batchID)
        XCTAssertFalse(panel.isVisible)
        let (history, lost) = batchResult([success], historyFailed: true)
        activity.started(history)
        XCTAssertTrue(activity.finished(history, outcome: lost))
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(activity.windowShouldClose(panel))
        XCTAssertFalse(panel.isVisible)
        activity.show(activating: false)
        XCTAssertTrue(panel.isVisible, "closing must retain running jobs")
        XCTAssertFalse(activity.finished(running, outcome: completed))
        XCTAssertFalse(panel.isVisible)
        activity.show(activating: false)
        XCTAssertFalse(panel.isVisible, "no old failures may remain")
    }

    func testShowActivityRemainsAvailableForASessionlessFailureUntilDismissal() async throws {
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let notifier = BatchNotifier(settings: settings)
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        let activity = ActivityWindow(jobs: jobs, notifier: notifier)
        let work = WorkItem(inputs: []) { _ in throw EngineError.protectionDiskFull }
        let batch = Batch(operation: .imageEnhance, items: [work])
        _ = await jobs.run(batch: batch).value
        XCTAssertTrue(jobs.sessions.isEmpty)
        XCTAssertTrue(jobs.active.isEmpty)
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        panel.orderOut(nil)
        XCTAssertTrue(jobs.hasActivity)
        activity.show(activating: false)
        XCTAssertTrue(panel.isVisible)
        activity.dismissBatch(batch.id)
        XCTAssertFalse(jobs.hasActivity)
    }

    func testUndoHistoryFailuresShowGuidanceAndReflectWhetherRestoreRan() async throws {
        for beforeRestore in [true, false] {
            let root = try makeTemporaryFolder()
            let settings = SettingsStore(defaults: try makeIsolatedDefaults())
            settings.notificationsEnabled = false
            let engine = try JobEngine(supportDirectory: root, concurrency: 1)
            let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
            let original = root.appending(path: "before.txt")
            let renamed = root.appending(path: "after.txt")
            try Data("contents".utf8).write(to: renamed)
            let id = UUID()
            let entry = CommitRecord.renamed(from: original.path, to: renamed.path, stamp: try FileStamp(of: renamed))
            let history = root.appending(path: "history.json")
            if beforeRestore {
                try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
                do {
                    try await engine.history.record([entry], batch: id, operation: .folderRename)
                    XCTFail("The history path is a directory")
                } catch {
                    XCTAssertTrue(FileManager.default.fileExists(atPath: history.path))
                }
            } else {
                try await engine.history.record([entry], batch: id, operation: .folderRename)
                try FileManager.default.moveItem(at: history, to: root.appending(path: "previous.json"))
                try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
            }
            await jobs.refreshRecent()
            XCTAssertEqual(jobs.recent.first?.undone, false)
            var moves: [[URL: URL]] = []
            jobs.downloadRenames[id] = { moves.append($0) }
            let presented = expectation(description: "Undo history failure")
            jobs.presentFailure = { operation, message, context in
                XCTAssertEqual(operation, .folderRename)
                XCTAssertEqual(
                    context,
                    IssueFailureContext(
                        area: .renameAndFolders, operation: .folderRename, category: .historyOrRecoveryFailed))
                let guidance = UserMessages.describe(.historyPersistenceFailed, file: "")
                let restored = String(localized: "\(1) of \(1) restored")
                let warning = String(
                    localized:
                        "MacEase couldn’t save the updated undo history. Check free disk space and access to the history folder."
                )
                XCTAssertEqual(message, beforeRestore ? guidance : restored + "\n" + warning)
                presented.fulfill()
            }
            jobs.undo(id)
            await fulfillment(of: [presented], timeout: 5)
            XCTAssertEqual(jobs.recent.first?.undone, !beforeRestore)
            XCTAssertEqual(FileManager.default.fileExists(atPath: original.path), !beforeRestore)
            XCTAssertEqual(FileManager.default.fileExists(atPath: renamed.path), beforeRestore)
            XCTAssertEqual(jobs.canUndo(id), beforeRestore)
            XCTAssertEqual(moves, beforeRestore ? [] : [[renamed: original]])
        }
    }

    func testPartialRestoreReportsSkippedFileAndHistoryFailureInOneNotification() async throws {
        let root = try makeTemporaryFolder()
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = true
        let delivered = expectation(description: "Undo notification")
        let notifier = BatchNotifier(settings: settings) { request, completion in
            XCTAssertEqual(request.content.title, String(localized: "Undo"))
            XCTAssertEqual(
                request.content.body,
                """
                1 of 2 restored
                Another file now uses the name “occupied.txt”.
                MacEase couldn’t save the updated undo history. Check free disk space and access to the history folder.
                """)
            completion(nil)
            delivered.fulfill()
        }
        let engine = try JobEngine(supportDirectory: root, concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        jobs.presentFailure = { _, _, _ in XCTFail("Already notified") }
        let id = UUID()
        let entries = try ["before", "occupied"].map { name in
            let renamed = root.appending(path: "\(name)-new.txt")
            try Data(name.utf8).write(to: renamed)
            return CommitRecord.renamed(
                from: root.appending(path: "\(name).txt").path, to: renamed.path, stamp: try FileStamp(of: renamed))
        }
        try await engine.history.record(entries, batch: id, operation: .folderRename)
        let occupied = root.appending(path: "occupied.txt")
        try Data("other".utf8).write(to: occupied)
        let history = root.appending(path: "history.json")
        try FileManager.default.moveItem(at: history, to: root.appending(path: "previous.json"))
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        jobs.undo(id)
        await fulfillment(of: [delivered], timeout: 5)
        XCTAssertEqual(jobs.recent.first?.undone, true)
        XCTAssertEqual(try String(contentsOf: root.appending(path: "before.txt"), encoding: .utf8), "before")
        XCTAssertEqual(try String(contentsOf: occupied, encoding: .utf8), "other")
        XCTAssertEqual(try String(contentsOf: root.appending(path: "occupied-new.txt"), encoding: .utf8), "occupied")
    }

    func testFailedUndoFallsBackWhenNotificationIsDeniedInvisibleOrDeliveryFails() async throws {
        let scenarios: [(BatchNotifier.Presentation, Int)] = [
            ((.denied, .banner, .enabled), 0),
            ((.authorized, .none, .disabled), 0),
            ((.authorized, .banner, .disabled), 1),
            ((.provisional, .none, .enabled), 1),
        ]
        for (presentation, expectedAttempts) in scenarios {
            let root = try makeTemporaryFolder()
            let settings = SettingsStore(defaults: try makeIsolatedDefaults())
            settings.notificationsEnabled = true
            var attempts = 0
            let notifier = BatchNotifier(settings: settings, presentation: { presentation }) { _, completion in
                attempts += 1
                completion(expectedAttempts == 0 ? nil : CocoaError(.fileWriteUnknown))
            }
            let engine = try JobEngine(supportDirectory: root, concurrency: 1)
            let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
            let original = root.appending(path: "before.txt")
            let renamed = root.appending(path: "locked.txt")
            try Data("locked".utf8).write(to: renamed)
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: renamed.path)
            defer {
                XCTAssertNoThrow(try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: renamed.path))
            }
            let id = UUID()
            let entry = CommitRecord.renamed(from: original.path, to: renamed.path, stamp: try FileStamp(of: renamed))
            try await engine.history.record([entry], batch: id, operation: .folderRename)
            let presented = expectation(description: "Failed Undo shown in the app")
            jobs.presentFailure = { operation, message, context in
                XCTAssertEqual(operation, .folderRename)
                XCTAssertEqual(context?.category, .historyOrRecoveryFailed)
                XCTAssertTrue(message.contains("locked.txt"))
                presented.fulfill()
            }
            jobs.undo(id)
            await fulfillment(of: [presented], timeout: 5)
            XCTAssertEqual(attempts, expectedAttempts, "\(presentation)")
            XCTAssertTrue(jobs.canUndo(id))
            XCTAssertEqual(jobs.recent.first?.undone, false)
        }
    }

    func testCancelledQuitLeavesNoRunningRowAndDoesNotPresentOrNotify() async throws {
        let directory = try makeTemporaryFolder()
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = true
        let notifier = BatchNotifier(settings: settings) { _, completion in
            XCTFail("Quit must not post a banner")
            completion(nil)
        }
        let engine = try JobEngine(supportDirectory: directory, concurrency: 2)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        let activity = ActivityWindow(jobs: jobs, notifier: notifier)
        let started = expectation(description: "Work is waiting")
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let work = WorkItem(inputs: []) { _ in
            started.fulfill()
            for await _ in gate.stream { break }
            try Task.checkCancellation()
            return .skipped(.alreadyDone)
        }
        let copy = WorkItem(inputs: []) { _ in .text("partial result", .clipboard) }
        let batch = Batch(operation: .folderAnalyze, items: [work, copy])
        let task = jobs.run(batch: batch)
        await fulfillment(of: [started], timeout: 5)
        let deadline = ContinuousClock.now + .seconds(5)
        while jobs.active.first?.completedItems != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(jobs.active.first?.completedItems, 1)
        let history = directory.appending(path: "history.json")
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: false)
        do {
            try await engine.history.record(
                [.renamed(from: "/before", to: "/after")], batch: UUID(), operation: .folderRename)
            XCTFail("Expected the history write to fail")
        } catch {
            XCTAssertTrue(FileManager.default.fileExists(atPath: history.path))
        }
        let changeCount = NSPasteboard.general.changeCount
        do {
            try await jobs.prepareForTermination()
            XCTFail("Expected the history flush to cancel quit")
        } catch {
            XCTAssertFalse(jobs.terminating)
        }
        let outcome = await task.value
        XCTAssertEqual(outcome?.outcomes, [.failed(.cancelled), .succeeded(outputs: [], warnings: [])])
        XCTAssertEqual(outcome?.clipboardText, "partial result")
        XCTAssertEqual(NSPasteboard.general.changeCount, changeCount)
        XCTAssertEqual(outcome?.historyFailed, true)
        XCTAssertTrue(jobs.active.isEmpty)
        XCTAssertFalse(isVisible(activity))
        activity.dismissBatch(batch.id)
        activity.show(activating: false)
        XCTAssertFalse(isVisible(activity))
    }

    private func makeActivity() throws -> ActivityWindow {
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let notifier = BatchNotifier(settings: settings)
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        return ActivityWindow(jobs: jobs, notifier: notifier)
    }

    private func isVisible(_ activity: ActivityWindow) -> Bool {
        NSApp.windows.contains { $0.delegate === activity && $0.isVisible }
    }

    private func batchResult(_ results: [ItemOutcome], historyFailed: Bool = false) -> (
        JobCenter.ActiveBatch, BatchOutcome
    ) {
        let batch = JobCenter.ActiveBatch(
            id: UUID(), batchID: UUID(), operation: .imageConvert, fileNames: results.indices.map { "\($0).png" })
        let outcome = BatchOutcome(
            batchID: batch.batchID, operation: batch.operation, inputs: results.map { _ in [] }, outcomes: results,
            clipboardText: nil, reportText: nil, record: nil, historyFailed: historyFailed,
            details: results.map { _ in ItemDetails() })
        return (batch, outcome)
    }
}

private final class SpacePanel: NSPanel {
    var currentSpace = true
    override var isOnActiveSpace: Bool { currentSpace }
}
