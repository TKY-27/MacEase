import Engine
import ImageIO
import MenuCatalog
import UniformTypeIdentifiers
import XCTest

@testable import MacEase

@MainActor
final class SavedWorkflowTests: XCTestCase {
    private func repeatFixture() throws -> (URL, SettingsStore, JobCenter) {
        let directory = try makeTemporaryFolder()
        let source = directory.appending(path: "photo.png")
        try PreviewImageFixtures.write(
            [PreviewImageFixtures.solid(width: 96, height: 48, gray: 0.5)], to: source, type: .png)
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: directory.appending(path: "support"), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: store, notifier: BatchNotifier(settings: store))
        return (source, store, jobs)
    }

    func testWorkflowRepeatUsesOnlyEffectiveSettingsFromLaunch() async throws {
        let (source, store, jobs) = try repeatFixture()
        let workflow = SavedWorkflow(name: "Post", pixels: 64)
        store.workflows = [workflow]
        store.currentMenuFile = MenuFile(token: "test", hostAvailable: true, entries: [], kinds: [:])
        jobs.onStart = { _ in store.settings.image.customBackground = .black }
        jobs.runWorkflow(workflow, inputs: [source])
        let finished = try await PreviewFixtures.waitUntil { !jobs.recent.isEmpty }
        XCTAssertTrue(finished)
        let id = try XCTUnwrap(jobs.recent.first?.id)
        XCTAssertNil(jobs.repeatAction(for: id))
        store.settings.image.customBackground = .white
        store.settings.image.svgColors = 3
        store.settings.video.allowDownscale.toggle()
        store.settings.outputMode = .replace
        let available = try await PreviewFixtures.waitUntil { jobs.repeatAction(for: id) == .workflow(workflow) }
        XCTAssertTrue(available)
        store.settings.image.allowDownscale.toggle()
        XCTAssertNil(jobs.repeatAction(for: id))
        store.settings.image.allowDownscale.toggle()
        store.settings.image.customBackground = .black
        XCTAssertNil(jobs.repeatAction(for: id))
    }

    func testVideoWorkflowRepeatFollowsCompressionAndStreamPolicy() throws {
        let workflow = SavedWorkflow(name: "Movie", output: .mov, pixels: 720)
        var settings = Settings()
        let initial = try XCTUnwrap(RepeatDefaults(workflow, settings: settings))
        settings.image.customBackground = .black
        settings.audio.aacBitrate = 96
        XCTAssertEqual(RepeatDefaults(workflow, settings: settings), initial)
        settings.video.allowDownscale.toggle()
        XCTAssertNotEqual(RepeatDefaults(workflow, settings: settings), initial)
        settings.video.allowDownscale.toggle()
        settings.video.allowFrameRateReduction.toggle()
        XCTAssertNotEqual(RepeatDefaults(workflow, settings: settings), initial)
        settings.video.allowFrameRateReduction.toggle()
        settings.unpreservedStreams = .omitFromNewFiles
        XCTAssertNotEqual(RepeatDefaults(workflow, settings: settings), initial)
    }

    func testChangingSVGColorsOnlyChangesSVGConversion() {
        var settings = Settings()
        let jpeg = OperationPlanner.options(for: .imageConvert, preset: "jpeg", settings: settings)
        settings.image.svgColors = 3
        XCTAssertEqual(jpeg, .image(.convert(ImageConversion(format: .jpeg))))
        XCTAssertEqual(OperationPlanner.options(for: .imageConvert, preset: "jpeg", settings: settings), jpeg)
        XCTAssertEqual(
            OperationPlanner.options(for: .imageConvert, preset: "svg", settings: settings),
            .image(.convert(ImageConversion(format: .svg, svgColors: 3))))
    }

    func testRepeatKeepsTheChosenSlotWhenTwoPresetsHaveTheSameValue() async throws {
        let (source, store, jobs) = try repeatFixture()
        let entries = try ["long-1920", "long-720"].map { preset in
            try store.settings.menuValues.set(64, for: "image.resize/" + preset)
            return MenuEntry(op: .imageResize, preset: preset, path: ["64 px"], resizeValue: 64)
        }
        store.currentMenuFile = MenuFile(token: "test", hostAvailable: true, entries: entries, kinds: [:])
        jobs.start(entry: entries[1], inputs: [source])
        let finished = try await PreviewFixtures.waitUntil { !jobs.recent.isEmpty }
        XCTAssertTrue(finished)
        let id = try XCTUnwrap(jobs.recent.first?.id)
        XCTAssertEqual(
            jobs.repeatAction(for: id), .configured(entries[1], .image(.resize(ImageResize(size: .longEdge(64))))))
        store.currentMenuFile = MenuFile(token: "test", hostAvailable: true, entries: [entries[0]], kinds: [:])
        XCTAssertNil(jobs.repeatAction(for: id))
    }

    func testCustomRepeatTitlesShowSavedDimensionsAndByteTargets() throws {
        func title(_ op: OperationID, _ options: OperationOptions) -> String {
            let entry = MenuEntry(op: op, preset: MenuEntry.customPreset, path: ["Custom"])
            return QuickAction.configured(entry, options).title
        }
        let image = try XCTUnwrap(SizeChoice(width: 537, height: 321).options(isVideo: false))
        XCTAssertTrue(title(.imageResize, image).contains("537 × 321 px"))
        let video = try XCTUnwrap(SizeChoice(height: 486).options(isVideo: true))
        let height = title(.videoResize, video)
        XCTAssertTrue(height.contains(String(localized: "Height") + " 486 px"))
        XCTAssertFalse(height.contains(String(Int32.max)))
        let bytes: Int64 = 8_000_000
        let expected = bytes.formatted(.byteCount(style: .file))
        let compression = ImageCompression(
            goal: .bytes(bytes), allowsDownscale: true, allowsFrameRateReduction: true, stripsGPS: true)
        XCTAssertTrue(title(.imageCompress, .image(.compress(compression))).contains(expected))
        XCTAssertTrue(title(.audioCompress, .audio(.compress(.targetBytes(bytes)))).contains(expected))
        XCTAssertTrue(
            title(.videoCompress, .video(.compress(VideoCompression(goal: .bytes(bytes))))).contains(expected))
    }

    func testWorkflowImportRejectsDuplicateIdentitiesAndUnsafeParameters() throws {
        let original = SavedWorkflow(name: "For posts")
        var copy = original
        copy.name = "For messages"
        XCTAssertFalse(SavedWorkflow.isValid([original, copy]))
        XCTAssertFalse(SavedWorkflow.isValid([original, SavedWorkflow(name: "FOR POSTS")]))
        XCTAssertFalse(SavedWorkflow.isValid([SavedWorkflow(name: "Huge", megabytes: .max)]))
        XCTAssertFalse(SavedWorkflow.isValid([SavedWorkflow(name: "Bad", output: .organize, prefix: "../")]))
        let image = URL(filePath: "/selection/image.png")
        let video = URL(filePath: "/selection/movie.mov")
        XCTAssertFalse(original.accepts([image, video]))
        XCTAssertFalse(original.accepts([]))
        XCTAssertFalse(original.accepts([image, image]))
        let defaults = try makeIsolatedDefaults()
        let settings = SettingsStore(defaults: defaults)
        settings.workflows = [original]
        XCTAssertEqual(SettingsStore(defaults: defaults).workflows, [original])
    }

    func testImageWorkflowCreatesOneResizedJPEGWithoutReplacingTheSource() async throws {
        let directory = try makeTemporaryFolder()
        let source = directory.appending(path: "photo.png")
        let image = try PreviewImageFixtures.solid(width: 320, height: 160, gray: 0.5)
        try PreviewImageFixtures.write([image], to: source, type: .png)
        let original = try Data(contentsOf: source)
        let existing = directory.appending(path: "photo_compressed.jpg")
        try Data("keep".utf8).write(to: existing)
        let workflow = SavedWorkflow(name: "Post", pixels: 128, megabytes: 5)
        var settings = Settings()
        settings.outputMode = .replace
        let plan = try XCTUnwrap(workflow.mediaPlan(inputs: [source], settings: settings))
        let engine = try JobEngine(supportDirectory: directory.appending(path: "support"), concurrency: 1)
        let batch = OperationPlanner.batch(for: plan.request, settings: plan.settings)
        let result = await engine.run(batch, settings: plan.settings) { _ in }
        guard case .succeeded(let outputs, _) = result.outcomes.first else {
            return XCTFail("Image workflow did not succeed: \(result.outcomes)")
        }
        XCTAssertEqual(outputs.count, 1)
        let output = try XCTUnwrap(outputs.first)
        XCTAssertNotEqual(output, existing)
        let encoded = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(encoded) as String?, UTType.jpeg.identifier)
        let resized = try XCTUnwrap(CGImageSourceCreateImageAtIndex(encoded, 0, nil))
        XCTAssertEqual(resized.width, 128)
        XCTAssertEqual(resized.height, 64)
        XCTAssertLessThanOrEqual(try Data(contentsOf: output).count, 5_000_000)
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "keep")
        let undo = try await engine.undo(batch.id)
        XCTAssertEqual(undo, [.restored])
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    func testWorkflowExportsAnAlreadyFittingJPEGAndUndoLeavesTheSource() async throws {
        let directory = try makeTemporaryFolder()
        let source = directory.appending(path: "small.jpg")
        let image = try PreviewImageFixtures.solid(width: 64, height: 32, gray: 0.5)
        try PreviewImageFixtures.write([image], to: source, type: .jpeg)
        let original = try Data(contentsOf: source)
        let tagged = directory.appending(path: "location.jpg")
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 35.0, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 139.0, kCGImagePropertyGPSLongitudeRef: "E",
        ]
        try PreviewImageFixtures.write([image], to: tagged, type: .jpeg, frame: [kCGImagePropertyGPSDictionary: gps])
        func location(in url: URL) throws -> Any? {
            let encoded = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(encoded, 0, nil) as? [CFString: Any])
            return properties[kCGImagePropertyGPSDictionary]
        }
        XCTAssertNotNil(try location(in: tagged))
        let workflow = SavedWorkflow(name: "Share")
        var settings = Settings()
        settings.outputMode = .replace
        let plan = try XCTUnwrap(workflow.mediaPlan(inputs: [source, tagged], settings: settings))
        let engine = try JobEngine(supportDirectory: directory.appending(path: "support"), concurrency: 1)
        let batch = OperationPlanner.batch(for: plan.request, settings: plan.settings)
        let result = await engine.run(batch, settings: plan.settings) { _ in }
        guard result.outcomes.count == 2, case .succeeded(let outputs, _) = result.outcomes[0],
            case .succeeded(let stripped, _) = result.outcomes[1]
        else {
            return XCTFail("Expected an exported copy, got \(result.outcomes)")
        }
        XCTAssertEqual(outputs.count, 1)
        let output = try XCTUnwrap(outputs.first)
        XCTAssertNotEqual(output, source)
        XCTAssertEqual(try Data(contentsOf: output), original)
        XCTAssertNil(try location(in: XCTUnwrap(stripped.first)))
        let undo = try await engine.undo(batch.id)
        XCTAssertEqual(undo, [.restored, .restored])
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertNotNil(try location(in: tagged))
    }

    func testSharingWorkflowPlansOneBoundedMP4ExportPerVideo() throws {
        let workflow = SavedWorkflow(name: "Share", output: .mp4, pixels: 1080, megabytes: 25)
        let videos = [URL(filePath: "/first.mov"), URL(filePath: "/second.mkv")]
        let plan = try XCTUnwrap(workflow.mediaPlan(inputs: videos, settings: Settings()))
        guard case .video(.compress(let compression)) = plan.request.options,
            case .platform(let preset) = compression.goal, let limits = preset.video
        else { return XCTFail("Missing video export limits") }
        XCTAssertEqual(limits.formats, ["mp4"])
        XCTAssertTrue(limits.hasSupportedVideoOutput)
        XCTAssertEqual(limits.maxWidth, 1920)
        XCTAssertEqual(limits.maxHeight, 1080)
        XCTAssertEqual(limits.maxBytes, 25_000_000)
        XCTAssertEqual(
            OperationPlanner.batch(for: plan.request, settings: plan.settings).items.map(\.inputs), videos.map { [$0] })
    }

    func testOrganizationNumbersEachKindAndRefusesAChangedSource() async throws {
        let workspace = try OrganizationSafety.normalizedRoot(makeTemporaryFolder())
        let root = workspace.appending(path: "selection", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sources = ["a2.txt", "a10.txt", "b.jpg"].map { root.appending(path: $0) }
        for source in sources { try Data(source.lastPathComponent.utf8).write(to: source) }
        let hidden = root.appending(path: ".hidden")
        try Data("hidden".utf8).write(to: hidden)
        let workflow = SavedWorkflow(name: "Assets", output: .organize, prefix: "Set-")
        let plans = try workflow.organizationPlans(inputs: [root]) { _ in }
        guard plans.count == 3 else { return XCTFail("Expected the three visible files") }
        XCTAssertEqual(plans.map(\.proposedName), ["Set-001.txt", "Set-002.txt", "Set-001.jpg"])
        XCTAssertEqual(plans.map(\.source), sources)
        XCTAssertNotEqual(plans[0].category, plans[2].category)
        let engine = try JobEngine(supportDirectory: workspace.appending(path: "support"), concurrency: 1)
        try Data("changed".utf8).write(to: sources[1], options: .atomic)
        let batch = SavedWorkflow.organizationBatch(plans)
        let result = await engine.run(batch, settings: Settings()) { _ in }
        guard result.outcomes.count == 3,
            case .succeeded(let moved, _) = result.outcomes[0], case .skipped(.changedSinceScan) = result.outcomes[1],
            case .succeeded = result.outcomes[2]
        else { return XCTFail("Expected only the changed file to be skipped: \(result.outcomes)") }
        XCTAssertEqual(moved.first?.lastPathComponent, "Set-001.txt")
        XCTAssertEqual(try String(contentsOf: sources[1], encoding: .utf8), "changed")
        XCTAssertEqual(try String(contentsOf: hidden, encoding: .utf8), "hidden")
        _ = try await engine.undo(batch.id)
        for source in [sources[0], sources[2]] {
            XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), source.lastPathComponent)
        }
    }
}
