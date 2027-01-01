import Engine
import MenuCatalog
import SwiftUI
import UniformTypeIdentifiers
import XCTest

@testable import MacEase

@MainActor
final class QuickActionTests: XCTestCase {
    func testOpenSizePanelUsesCurrentVideoPermissionsOnSubmit() async throws {
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.settings.video.allowDownscale = true
        store.settings.video.allowFrameRateReduction = true
        try await PreviewFixtures.withAccessibilityEnabled {
            var submitted: OperationOptions?
            let panel = NSHostingView(
                rootView: TargetSizePanel(
                    op: .videoCompress, inputs: [], readSettings: { store.settings }, choice: TargetSizeChoice(),
                    cancel: {}, run: { _, options, _ in submitted = options }))
            let window = hostedWindow(panel, frame: NSRect(origin: .zero, size: panel.fittingSize))
            defer { window.close() }
            HostConfiguration.current.present(window)
            store.settings.video.allowDownscale = false
            store.settings.video.allowFrameRateReduction = false
            try await HostedControl.press(String(localized: "Compress"), in: panel)
            XCTAssertEqual(
                submitted,
                .video(
                    .compress(.init(goal: .bytes(10_000_000), allowsDownscale: false, allowsFrameRateReduction: false)))
            )
        }
    }

    func testRepeatRechecksCompressionPermissionsOnlyForTheAffectedMedia() {
        let video = OperationOptions.video(.compress(.init(goal: .bytes(1_000_000))))
        let image = OperationOptions.image(
            .compress(
                .init(goal: .bytes(1_000_000), allowsDownscale: true, allowsFrameRateReduction: true, stripsGPS: true)))
        var settings = Settings()
        let videoDefaults = RepeatDefaults(video, settings: settings)
        let imageDefaults = RepeatDefaults(image, settings: settings)
        settings.video.allowDownscale.toggle()
        XCTAssertNotEqual(RepeatDefaults(video, settings: settings), videoDefaults)
        XCTAssertEqual(RepeatDefaults(image, settings: settings), imageDefaults)
        settings.video.allowDownscale.toggle()
        settings.video.allowFrameRateReduction.toggle()
        XCTAssertNotEqual(RepeatDefaults(video, settings: settings), videoDefaults)
        settings.video.allowFrameRateReduction.toggle()
        settings.image.allowFrameRateReduction.toggle()
        XCTAssertNotEqual(RepeatDefaults(image, settings: settings), imageDefaults)
        XCTAssertEqual(RepeatDefaults(video, settings: settings), videoDefaults)
        settings.image.allowFrameRateReduction.toggle()
        settings.image.allowDownscale.toggle()
        XCTAssertNotEqual(RepeatDefaults(image, settings: settings), imageDefaults)
    }

    func testSearchMatchesSizeFormatAndAliasesWithoutMixingFileTypes() {
        let compression = MenuEntry(op: .imageCompress, preset: "size", path: ["Compress", "5 MB"])
        let mp4 = MenuEntry(op: .videoConvert, preset: "mp4", path: ["Convert", "MP4"])
        let background = MenuEntry(op: .imageBackground, preset: "remove", path: ["Remove Background"])
        let rename = MenuEntry(op: .folderRename, preset: nil, path: ["Rename"])
        let workflow = SavedWorkflow(name: "投稿用")
        let selection = [URL(filePath: "/photo.png")]
        let choices = QuickAction.choices(
            entries: [compression, mp4, background, rename], workflows: [workflow], inputs: selection)
        XCTAssertEqual(choices.filter { $0.matches("5mb") }, [.operation(compression), .workflow(workflow)])
        XCTAssertEqual(choices.filter { $0.matches("背景") }, [.operation(background)])
        XCTAssertEqual(choices.filter { $0.matches("投稿 jpeg") }, [.workflow(workflow)])
        XCTAssertFalse(choices.contains { $0.matches("MP4") })
        let mixed = [URL(filePath: "/video.mp4")] + selection
        XCTAssertEqual(compression.matchingInputs(mixed), selection)
        XCTAssertEqual(mp4.matchingInputs(mixed), [mixed[0]])
        let folder = URL(filePath: "/photos", directoryHint: .isDirectory)
        XCTAssertEqual(rename.matchingInputs(selection + [folder]), [folder])
        XCTAssertFalse(QuickAction.workflow(SavedWorkflow(name: "Large", megabytes: 15)).matches("5mb"))
        for query in ["連番", "重命名", "이름 변경"] {
            XCTAssertTrue(QuickAction.operation(rename).matches(query), query)
        }
        XCTAssertEqual(choices.filter { $0.matches("배경") }, [.operation(background)])
        XCTAssertTrue(QuickAction.operation(mp4).matches("mp4"))
    }

    func testOfficeSearchOffersOnlySharedFormatsAndExcludesOtherKinds() throws {
        let settings = Settings()
        let file = MenuFile(
            token: "test", hostAvailable: true, visibleOperations: [.documentConvert],
            titles: MenuStrings.titles(settings: settings))
        let pdf = try XCTUnwrap(file.entries.first { $0.preset == "pdf" })
        let pages = [URL(filePath: "/report.docx"), URL(filePath: "/slides.PPTX")]
        let sheet = URL(filePath: "/budget.xlsx")
        let documents = pages + [sheet]
        let inputs = documents + [URL(filePath: "/photo.png")]
        let actions = QuickAction.choices(entries: file.entries, workflows: [], inputs: inputs)
        XCTAssertEqual(actions, [.operation(pdf)])
        XCTAssertTrue(QuickAction.operation(pdf).matches("pdf"))
        XCTAssertEqual(pdf.matchingInputs(inputs), documents)
        XCTAssertEqual(OperationPlanner.options(for: pdf.op, preset: pdf.preset, settings: settings), .document(.pdf))
        for (query, output) in [
            ("JPEG", DocumentOutput.jpg), ("png", .png), ("SVG", .svg), ("html", .html),
            ("Markdown", .md), ("txt", .txt), ("csv", .csv), ("tsv", .tsv),
        ] {
            let selection = output == .csv || output == .tsv ? [sheet] : pages
            let candidates = QuickAction.choices(entries: file.entries, workflows: [], inputs: selection)
            let entry = try XCTUnwrap(file.entries.first { $0.preset == output.rawValue })
            XCTAssertTrue(candidates.contains(.operation(entry)))
            XCTAssertTrue(QuickAction.operation(entry).matches(query))
            XCTAssertEqual(
                OperationPlanner.options(for: entry.op, preset: entry.preset, settings: settings), .document(output))
        }
    }

    func testEditedPresetNamesReachTheMenuWithOrWithoutASizeLimit() throws {
        var settings = Settings()
        func title(_ op: OperationID, _ id: String) -> String { MenuStrings.preset(op, id, settings: settings) }
        func edit(_ id: String, _ change: (inout PlatformPreset) -> Void) throws {
            let index = try XCTUnwrap(settings.platformPresets.firstIndex { $0.id == id })
            change(&settings.platformPresets[index])
        }
        XCTAssertEqual(title(.imageCompress, "web"), "Web")
        XCTAssertEqual(title(.videoCompress, "line"), "LINE")
        XCTAssertEqual(title(.videoCompress, "instagram"), "Instagram Reels")
        XCTAssertEqual(title(.imageCompress, "instagram"), "Instagram (8 MB)")

        try edit("instagram") { $0.video?.maxBytes = 50_000_000 }
        XCTAssertEqual(title(.videoCompress, "instagram"), "Instagram Reels (50 MB)")
        for id in ["web", "line", "instagram"] { try edit(id) { $0.name.en = "My \(id)" } }
        XCTAssertEqual(title(.imageCompress, "web"), "My web")
        XCTAssertEqual(title(.videoCompress, "line"), "My line")
        XCTAssertEqual(title(.videoCompress, "instagram"), "My instagram (50 MB)")
        XCTAssertEqual(title(.imageCompress, "instagram"), "My instagram (8 MB)")
        // Another language's edit leaves this one alone.
        try edit("discord") { $0.name.ko = "디스코드" }
        XCTAssertEqual(title(.imageCompress, "discord"), "Discord (20 MB)")
    }

    func testEditedSlotMatchesDisplayedResolutionOnly() throws {
        var settings = Settings()
        try settings.menuValues.set(900, for: "video.resize/1080p")
        let file = MenuFile(
            token: "test", hostAvailable: true, visibleOperations: [.videoResize],
            titles: MenuStrings.titles(settings: settings))
        let action = QuickAction.operation(try XCTUnwrap(file.entries.first { $0.preset == "1080p" }))
        XCTAssertTrue(action.matches("900p"))
        XCTAssertFalse(action.matches("1080p"))
        let image = QuickAction.operation(MenuEntry(op: .imageResize, preset: "long-1080", path: ["Long Edge 1080 px"]))
        XCTAssertTrue(image.matches("1080px"))
        XCTAssertFalse(image.matches("1080p"))
    }

    func testWorkflowChoicesMatchTheCurrentSelectionAndKeepFormatSeparateFromSize() {
        let movies = SavedWorkflow(name: "Social", output: .mp4, pixels: 720, megabytes: 5)
        let photos = SavedWorkflow(name: "Photos")
        let sort = SavedWorkflow(name: "Sort", output: .organize)
        let copies = SavedWorkflow(name: "Copy", output: .mov, pixels: 720, megabytes: 50)
        let web = SavedWorkflow(name: "Web", output: .webp)
        let workflows = [movies, photos, sort, copies, web]
        func choices(_ paths: [String]) -> [QuickAction] {
            QuickAction.choices(entries: [], workflows: workflows, inputs: paths.map { URL(filePath: $0) })
        }
        let video = choices(["/first.mp4", "/second.mov"])
        XCTAssertEqual(video, [.workflow(movies), .workflow(sort), .workflow(copies)])
        XCTAssertEqual(video.filter { $0.matches("mp4 5 MB") }, [.workflow(movies)])
        XCTAssertFalse(video.contains { $0.matches("4 MB") })
        XCTAssertEqual(video.filter { $0.matches("5mb") }, [.workflow(movies)])
        XCTAssertFalse(video.contains { $0.matches("45mb") })
        XCTAssertEqual(choices(["/a/a.jpg", "/b/b.png"]), [.workflow(photos), .workflow(web)])
        XCTAssertEqual(choices(["/a.jpg", "/b.mp4"]), [.workflow(sort)])
        XCTAssertEqual(choices(["/a.jpg", "/a.jpg"]), [])
    }

    func testEditedFrameRateAndLoudnessHideOldNumericIDs() throws {
        var settings = Settings()
        settings.video.frameRateFilm = 25
        settings.audio.loudnessTarget = -18
        let file = MenuFile(
            token: "test", hostAvailable: true, visibleOperations: [.videoFPS, .audioNormalize],
            titles: MenuStrings.titles(settings: settings))
        let frameRate = QuickAction.operation(try XCTUnwrap(file.entries.first { $0.preset == "24" }))
        let loudness = QuickAction.operation(try XCTUnwrap(file.entries.first { $0.preset == "lufs-14" }))
        XCTAssertTrue(frameRate.matches("25"))
        XCTAssertFalse(frameRate.matches("24"))
        XCTAssertTrue(loudness.matches("18 LUFS"))
        XCTAssertFalse(loudness.matches("14"))
    }

    func testRepeatPreservesValuesAndRejectsMixedSelectionsAndCredentials() throws {
        let input = URL(filePath: "/a.png")
        let jpeg = MenuEntry(op: .imageConvert, preset: "jpeg", path: ["JPEG"])
        let resize = MenuEntry(op: .imageResize, preset: MenuEntry.customPreset, path: ["Custom"])
        let hatch = MenuEntry(op: .archiveHatchExtract, preset: nil, path: ["HatchZip"])
        let resolution = OperationOptions.image(.resize(ImageResize(size: .longEdge(537))))
        let settings = Settings()
        let options = try XCTUnwrap(OperationPlanner.options(for: jpeg.op, preset: jpeg.preset, settings: settings))
        func repeatable(_ entry: MenuEntry, _ options: OperationOptions) -> QuickAction? {
            QuickAction.repeatable(
                OperationRequest(op: entry.op, options: options, inputs: [input]), entries: [jpeg, resize, hatch],
                settings: settings)
        }
        let action = try XCTUnwrap(repeatable(jpeg, options))
        XCTAssertTrue(action.accepts([URL(filePath: "/b.heic")]))
        XCTAssertFalse(action.accepts([input, URL(filePath: "/b.mp4")]))
        XCTAssertFalse(action.accepts([URL(filePath: "/b.jpeg")]))
        XCTAssertFalse(action.accepts([input, URL(filePath: "/b.JPG")]))
        XCTAssertTrue(action.accepts([input, URL(filePath: "/b.heic")]))
        XCTAssertEqual(repeatable(resize, resolution), .configured(resize, resolution))
        XCTAssertNil(repeatable(hatch, .archive(.hatchExtract(password: "example"))))
        XCTAssertNil(repeatable(resize, .archive(.hatchExtract(password: nil))))
    }

    func testDiagnosticsDistinguishesPreferencesFromActualMonitoring() {
        var finder = DiagnosticsSnapshot.FinderWindows(
            previewEnabled: false, previewDocked: false, storageBarEnabled: false, storageBarVisible: false)
        XCTAssertEqual(finder.gestureStatus(trusted: true), .off)
        finder.gesturesEnabled = true
        XCTAssertEqual(finder.gestureStatus(trusted: true), .missingPermission)
        finder.finderAuthorized = true
        XCTAssertEqual(finder.gestureStatus(trusted: true), .stopped)
        finder.gesturesMonitoring = true
        XCTAssertEqual(finder.gestureStatus(trusted: true), .monitoring)
        XCTAssertEqual(finder.gestureStatus(trusted: false), .missingPermission)
    }

    func testQuickSearchAndRepeatWaitForExplicitSubmission() async throws {
        let workflow = SavedWorkflow(name: "画像を共有")
        try await PreviewFixtures.withAccessibilityEnabled {
            for repeating in [true, false] {
                var actions: [QuickAction] = []
                let panel = NSHostingView(
                    rootView: ServiceOperationPanel(
                        choices: [.workflow(workflow)], inputs: [URL(filePath: "/example.png")], repeating: repeating,
                        cancel: {},
                        run: { action in
                            actions.append(action)
                            return nil
                        }))
                let window = hostedWindow(panel, frame: NSRect(origin: .zero, size: panel.fittingSize))
                defer { window.close() }
                HostConfiguration.current.present(window)
                XCTAssertTrue(actions.isEmpty)
                try await HostedControl.press(String(localized: "Continue"), in: panel)
                let submitted = try await PreviewFixtures.waitUntil { !actions.isEmpty }
                XCTAssertTrue(submitted)
                XCTAssertEqual(actions, [.workflow(workflow)])
            }
        }
    }

    func testRepeatUsesTheMenuFromBeforeTheJobStarted() async throws {
        let directory = try makeTemporaryFolder()
        let source = directory.appending(path: "before.png")
        try PreviewImageFixtures.write(
            [PreviewImageFixtures.solid(width: 96, height: 48, gray: 0.5)], to: source, type: .png)
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.notificationsEnabled = false
        let preset = "long-1920"
        let key = "image.resize/" + preset
        try store.settings.menuValues.set(64, for: key)
        let initial = MenuEntry(op: .imageResize, preset: preset, path: ["64 px"], resizeValue: 64)
        let revised = MenuEntry(op: .imageResize, preset: preset, path: ["32 px"], resizeValue: 32)
        let catalog = MenuFile(token: "test", hostAvailable: true, entries: [initial], kinds: [:])
        store.currentMenuFile = catalog
        let engine = try JobEngine(supportDirectory: directory.appending(path: "support"), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: store, notifier: BatchNotifier(settings: store))
        var edited = store.settings
        try edited.menuValues.set(32, for: key)
        jobs.onStart = { _ in
            store.settings = edited
            store.currentMenuFile = MenuFile(token: "test", hostAvailable: true, entries: [revised], kinds: [:])
        }
        let options = OperationOptions.image(.resize(ImageResize(size: .longEdge(64))))
        let result = await jobs.run(OperationRequest(op: .imageResize, options: options, inputs: [source])).value
        let record = try XCTUnwrap(result?.record)
        await jobs.refreshRecent()
        XCTAssertNil(jobs.repeatAction(for: record.id))
        try store.settings.menuValues.set(64, for: key)
        store.currentMenuFile = catalog
        XCTAssertEqual(jobs.repeatAction(for: record.id), .configured(initial, options))
    }

    func testRepeatTracksACommittedBatchAndRespectsHiddenAndClearedEntries() async throws {
        let directory = try makeTemporaryFolder()
        let source = directory.appending(path: "first.png")
        try PreviewImageFixtures.write(
            [PreviewImageFixtures.solid(width: 64, height: 48, gray: 0.5)], to: source, type: .png)
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let entry = MenuEntry(op: .imageConvert, preset: "jpeg", path: ["JPEG"])
        let catalog = MenuFile(token: "test", hostAvailable: true, entries: [entry], kinds: [:])
        settings.currentMenuFile = catalog
        let engine = try JobEngine(supportDirectory: directory.appending(path: "support"), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let options = try XCTUnwrap(
            OperationPlanner.options(for: entry.op, preset: entry.preset, settings: settings.planning))
        let result = await jobs.run(OperationRequest(op: entry.op, options: options, inputs: [source])).value
        let record = try XCTUnwrap(result?.record)
        await jobs.refreshRecent()
        XCTAssertEqual(jobs.repeatAction(for: record.id), .configured(entry, options))
        settings.settings.audio.mp3Bitrate = 128
        let updated = MenuEntry(op: .imageConvert, preset: "jpeg", path: ["JPEG"], parameterVersion: "updated")
        settings.currentMenuFile = MenuFile(token: "test", hostAvailable: true, entries: [updated], kinds: [:])
        XCTAssertEqual(jobs.repeatAction(for: record.id), .configured(entry, options))
        let quality = settings.settings.image.jpegQuality
        settings.settings.image.jpegQuality = 40
        XCTAssertNil(jobs.repeatAction(for: record.id))
        settings.settings.image.jpegQuality = quality
        settings.settings.outputMode = .replace
        XCTAssertNil(jobs.repeatAction(for: record.id))
        settings.settings.outputMode = .newFile
        XCTAssertEqual(jobs.repeatAction(for: record.id), .configured(entry, options))
        settings.currentMenuFile = MenuFile(token: "test", hostAvailable: true, entries: [], kinds: [:])
        XCTAssertNil(jobs.repeatAction(for: record.id))
        settings.currentMenuFile = catalog
        try await engine.history.clear()
        await jobs.refreshRecent()
        XCTAssertNil(jobs.repeatAction(for: record.id))
    }
}
