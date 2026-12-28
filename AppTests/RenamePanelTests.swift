import AppKit
import Engine
import Foundation
import MenuCatalog
import XCTest

@testable import MacEase

@MainActor
final class RenamePanelTests: XCTestCase {
    private func folder(_ names: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "MacEaseRenamePanel-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        for name in names { try Data(name.utf8).write(to: root.appending(path: name)) }
        return root
    }

    func testJobCenterPreservesRenameScopeWhenOneFolderDisappears() throws {
        let root = try folder([])
        let selected = root.appending(path: "Selected", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: false)
        let missing = root.appending(path: "Missing", directoryHint: .isDirectory)
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let entry = MenuEntry(op: .folderRename, preset: nil, path: ["Rename"])
        var scopes: [RenameScope] = []
        jobs.presentPanel = { _, selection in scopes.append(RenameScope(selection: selection)) }
        jobs.start(entry: entry, inputs: [])
        jobs.start(entry: entry, inputs: [selected, missing])
        XCTAssertEqual(scopes, [.folders([selected, missing])])
    }

    func testDownloadsUseListOrderAndCommitCompanionsEvenInEditName() async throws {
        let root = try folder(["Title.mp4", "Title.ja.vtt", "Audio.m4a", "other.mp4"])
        let video = root.appending(path: "Title.mp4")
        let subtitle = root.appending(path: "Title.ja.vtt")
        let audio = root.appending(path: "Audio.m4a")
        let videoStamp = try FileStamp(of: video, includingIdentity: true)
        let subtitleStamp = try FileStamp(of: subtitle, includingIdentity: true)
        let audioStamp = try FileStamp(of: audio, includingIdentity: true)
        let scope = RenameScope.downloadedItems([
            .init(primary: video, sidecars: [subtitle], stamps: [video: videoStamp, subtitle: subtitleStamp]),
            .init(primary: audio, stamps: [audio: audioStamp]),
        ])
        var settings = FolderSettings()
        settings.renamePrefix = "Saved-"
        let model = RenamePanelModel(scope: scope, settings: settings)
        XCTAssertEqual(model.options.mode, .numeric)
        XCTAssertEqual(model.options.order, .downloadOrder)
        XCTAssertTrue(model.usesSequentialCommit)
        await model.update()
        XCTAssertTrue(model.canRun)
        XCTAssertEqual(model.preview?.plans.map(\.url), [video, audio])
        XCTAssertEqual(model.preview?.changes.map(\.destinationName), ["1.mp4", "1.ja.vtt", "2.m4a"])
        XCTAssertEqual(model.preview?.changedCount, 2)
        model.options.order = .name
        model.options.mode = .uppercase
        await model.update()
        XCTAssertEqual(model.preview?.changes.map(\.destinationName), ["A.m4a", "B.mp4", "B.ja.vtt"])
        model.options.mode = nil
        XCTAssertTrue(model.usesSequentialCommit)
        XCTAssertFalse(model.canRun)
        await model.update()
        XCTAssertTrue(model.canRun)
        let changes = try XCTUnwrap(model.preview?.changes)
        XCTAssertEqual(changes.map(\.destinationName), ["Saved-Audio.m4a", "Saved-Title.mp4", "Saved-Title.ja.vtt"])
        XCTAssertNil(changes.first?.companionGroupID)
        let group = try XCTUnwrap(changes.last?.companionGroupID)
        XCTAssertEqual(changes.compactMap(\.companionGroupID), [group, group])
        try Data("occupied".utf8).write(to: root.appending(path: "Saved-Title.ja.vtt"))
        model.refresh()
        await model.update()
        XCTAssertEqual(model.preview?.collisions, [video])
        XCTAssertFalse(model.canRun)
    }

    func testDownloadPreviewDisclosesSubtitleChangesBeforeConfirmation() async throws {
        let root = try folder(["Clip.mp4", "Clip.ja.vtt", "Clip.en.vtt"])
        let movie = root.appending(path: "Clip.mp4")
        let captions = ["ja", "en"].map { root.appending(path: "Clip.\($0).vtt") }
        let stamps = try Dictionary(
            uniqueKeysWithValues: ([movie] + captions).map {
                ($0, try FileStamp(of: $0, includingIdentity: true))
            })
        let scope = RenameScope.downloadedItems([.init(primary: movie, sidecars: captions, stamps: stamps)])
        let model = RenamePanelModel(scope: scope, settings: FolderSettings())
        let host = PanelHost()
        host.show(title: "Rename") { close in
            RenamePanel(model: model, cancel: close) { _ in XCTFail("Preview must wait for confirmation") }
        }
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === host })
        defer { panel.close() }
        let content = try XCTUnwrap(panel.contentView)
        try await PreviewFixtures.withAccessibilityEnabled {
            let expected = String(localized: "Matching subtitles will also be renamed (\(2)).")
            let visible = try await PreviewFixtures.waitUntil {
                PreviewFixtures.visibleTexts(in: content).contains(expected)
            }
            XCTAssertTrue(visible)
        }
    }

    func testModesKeepClassicDefaultsSeparateAndRefreshOnlyOnRequest() async throws {
        let root = try folder(["clip_10.mp4", "clip_2.mp4", "photo.jpg"])
        var settings = FolderSettings()
        settings.renamePrefix = "Classic-"
        settings.renameDigits = 3
        settings.renameStart = 99
        let model = RenamePanelModel(scope: RenameScope(selection: [root]), settings: settings)
        XCTAssertFalse(model.canRun)
        XCTAssertFalse(model.usesSequentialCommit)
        await model.update()
        XCTAssertEqual(model.preview?.plans.first?.newName, "Classic-clip_2.mp4")
        XCTAssertEqual(model.inventory?.extensions, ["jpg", "mp4"])
        try Data().write(to: root.appending(path: "clip_3.mp4"))
        model.options.mode = .numeric
        XCTAssertTrue(model.usesSequentialCommit)
        model.options.filter = .fileExtension("mp4")
        XCTAssertFalse(model.canRun)
        await model.update()
        XCTAssertEqual(model.preview?.plans.map(\.newName), ["1.mp4", "2.mp4"])
        XCTAssertTrue(model.canRun)
        model.options.mode = .lowercase
        model.options.descending = true
        await model.update()
        XCTAssertEqual(model.preview?.plans.map(\.url.lastPathComponent), ["clip_10.mp4", "clip_2.mp4"])
        XCTAssertEqual(model.preview?.plans.map(\.newName), ["a.mp4", "b.mp4"])
        model.options.mode = .uppercase
        model.options.order = .size
        model.options.filter = .kind(.video)
        model.refresh()
        XCTAssertFalse(model.canRun)
        await model.update()
        XCTAssertEqual(model.preview?.plans.map(\.newName), ["A.mp4", "B.mp4", "C.mp4"])
        XCTAssertEqual(model.preview?.plans.last?.url.lastPathComponent, "clip_3.mp4")
        model.options.mode = nil
        await model.update()
        XCTAssertEqual(model.preview?.plans.last?.newName, "Classic-clip_3.mp4")
    }

    func testNoChangesConflictsAndInvalidNamesPreventConfirmation() async throws {
        let root = try folder(["1.mp4", "2.mp4"])
        var settings = FolderSettings()
        settings.renameExclusions.files = "1.mp4"
        let model = RenamePanelModel(scope: .contents(root), settings: settings)
        await model.update()
        XCTAssertFalse(model.canRun)
        XCTAssertEqual(model.preview?.changes.count, 0)
        model.options.mode = .numeric
        await model.update()
        XCTAssertEqual(model.preview?.collisions.count, 1)
        XCTAssertFalse(model.canRun)
        model.options.sequence.start = 3
        await model.update()
        XCTAssertTrue(model.canRun)
        model.options.sequence.prefix = "../"
        await model.update()
        XCTAssertNotNil(model.failure)
        XCTAssertFalse(model.canRun)
    }

    func testRefreshClearsOnlyFiltersThatDisappeared() async throws {
        for filter in [RenameInventory.Filter.kind(.video), .fileExtension("mp4")] {
            let root = try folder(["movie.mp4", "photo.jpg"])
            let model = RenamePanelModel(scope: .contents(root), settings: FolderSettings())
            model.options.mode = .numeric
            model.options.filter = filter
            await model.update()
            XCTAssertEqual(model.options.filter, filter)
            XCTAssertEqual(model.preview?.plans.map(\.newName), ["1.mp4"])
            try FileManager.default.removeItem(at: root.appending(path: "movie.mp4"))
            model.refresh()
            await model.update()
            XCTAssertEqual(model.options.filter, .all)
            XCTAssertEqual(model.preview?.plans.map(\.newName), ["1.jpg"])
            XCTAssertTrue(model.canRun)
        }
    }

    func testNestedSelectionDisablesBothModesWithInlineExplanation() async throws {
        let root = try folder([])
        let parent = root.appending(path: "A", directoryHint: .isDirectory)
        let child = parent.appending(path: "B", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let model = RenamePanelModel(scope: .folders([parent, child]), settings: FolderSettings())
        model.options.choice.prefix = "New-"
        for mode in [nil, RenameRules.Sequence.Style.numeric] {
            model.options.mode = mode
            await model.update()
            XCTAssertEqual(model.failure, UserMessages.describe(.nestedRenameTargets, file: "A"))
            XCTAssertNil(model.preview)
            XCTAssertFalse(model.canRun)
        }
    }

    func testGroupSummaryUsesTheChangedFilenameEvenWithOneProgressRow() async throws {
        let root = try folder(["first.mp4", "second.mp4"]).resolvingSymlinksInPath()
        let model = RenamePanelModel(scope: .contents(root), settings: FolderSettings())
        await model.update()
        XCTAssertNotNil(model.preview?.plans.first?.sourceStamp)
        model.options.mode = .numeric
        await model.update()
        let changes = try XCTUnwrap(model.preview?.changes)
        try Data("changed".utf8).write(to: root.appending(path: "second.mp4"))
        let request = OperationRequest(
            op: .folderRename, options: .sequentialRename(changes), inputs: changes.map(\.source))
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let batch = OperationPlanner.batch(for: request, settings: Settings())
        let outcome = await engine.run(batch, settings: Settings()) { _ in }
        let summary = BatchSummary(outcome, fileNames: ["first.mp4"])
        XCTAssertTrue(summary.body.contains("second.mp4"))
        XCTAssertFalse(summary.body.contains("first.mp4"))
    }

    func testSeventhRenameFailurePrecedesAllCollateralProblems() async throws {
        let root = try folder((1...10).map { "clip-\($0).mp4" }).resolvingSymlinksInPath()
        let model = RenamePanelModel(scope: .contents(root), settings: FolderSettings())
        model.options.mode = .numeric
        await model.update()
        let changes = try XCTUnwrap(model.preview?.changes)
        let locked = root.appending(path: "clip-7.mp4")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer {
            XCTAssertNoThrow(try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path))
        }
        let request = OperationRequest(
            op: .folderRename, options: .sequentialRename(changes), inputs: changes.map(\.source))
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let batch = OperationPlanner.batch(for: request, settings: Settings())
        let outcome = await engine.run(batch, settings: Settings()) { _ in }
        XCTAssertEqual(outcome.outcomes.count, 10)
        XCTAssertEqual(outcome.outcomes.first, .failed(.renameGroupAborted))
        XCTAssertEqual(outcome.outcomes.dropFirst(6).first, .failed(.permissionDenied(.other)))
        let problems = ActivityResult(outcome).problems
        XCTAssertEqual(problems.count, 10)
        XCTAssertEqual(problems.first?.permissionLocation, .other)
        XCTAssertTrue(try XCTUnwrap(problems.first).message.contains("clip-7.mp4"))
    }

    func testLockedSequentialUndoExplainsFailureAndRetriesFromRecent() async throws {
        let root = try folder(["1.txt", "2.txt"]).resolvingSymlinksInPath()
        let model = RenamePanelModel(scope: .contents(root), settings: FolderSettings())
        model.options.mode = .numeric
        model.options.sequence.start = 2
        await model.update()
        let changes = try XCTUnwrap(model.preview?.changes)
        let request = OperationRequest(
            op: .folderRename, options: .sequentialRename(changes), inputs: changes.map(\.source))
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = true
        var notices: [(String, String)] = []
        let notifier = BatchNotifier(settings: settings) { request, completion in
            notices.append((request.content.title, request.content.body))
            completion(nil)
        }
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        let outcome = await jobs.run(request).value
        let id = try XCTUnwrap(outcome?.record?.id)
        await jobs.refreshRecent()
        let locked = root.appending(path: "3.txt")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        do {
            defer {
                XCTAssertNoThrow(try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path))
            }
            notices.removeAll()
            jobs.undo(id)
            XCTAssertFalse(jobs.canUndo(id))
            let deadline = ContinuousClock.now + .seconds(5)
            while !jobs.canUndo(id), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(jobs.canUndo(id))
            XCTAssertEqual(jobs.recent.first?.canUndo, true)
            XCTAssertEqual(notices.count, 1)
            XCTAssertEqual(notices.first?.0, String(localized: "Undo"))
            XCTAssertEqual(
                notices.first?.1,
                "0 of 2 restored\nCouldn’t restore “3.txt”. Check the file lock and folder permissions, then try Undo again."
            )
            XCTAssertEqual(try String(contentsOf: locked, encoding: .utf8), "2.txt")
        }
        jobs.undo(id)
        let deadline = ContinuousClock.now + .seconds(5)
        while jobs.recent.first?.undone != true, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(jobs.recent.first?.undone, true)
        XCTAssertEqual(try String(contentsOf: root.appending(path: "1.txt"), encoding: .utf8), "1.txt")
        XCTAssertEqual(try String(contentsOf: root.appending(path: "2.txt"), encoding: .utf8), "2.txt")
    }

    func testMultipleFoldersStaySelectedWhenSomeDisappearOrAreExcluded() async throws {
        let root = try folder([])
        let selected = root.appending(path: "Selected", directoryHint: .isDirectory)
        let ignored = root.appending(path: "node_modules", directoryHint: .isDirectory)
        let missing = root.appending(path: "Missing", directoryHint: .isDirectory)
        for folder in [selected, ignored] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }
        try Data().write(to: selected.appending(path: "untouched.mp4"))
        let model = RenamePanelModel(
            scope: RenameScope(selection: [selected, ignored, missing]), settings: FolderSettings())
        model.options.mode = .numeric
        await model.update()
        XCTAssertEqual(model.preview?.plans.map(\.url), [selected])
        XCTAssertEqual(model.preview?.plans.map(\.newName), ["1"])
        XCTAssertEqual(model.preview?.excluded, 2)
        XCTAssertTrue(model.canRun)
        model.refresh()
        await model.update()
        XCTAssertEqual(model.preview?.changes.map(\.source), [selected])
    }
}
