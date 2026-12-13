import SwiftUI
import Vision
import XCTest

@testable import Engine
@testable import MacEase

@MainActor
final class MediaDownloadModelTests: XCTestCase {
    func testDownloadOmissionsAppearAsDecisionsInActivity() {
        let outcome = BatchOutcome(
            batchID: UUID(), operation: .folderDownloadMedia, inputs: [[], []],
            outcomes: Array(repeating: .failed(.invalidInput(.unpreservedStreams([.audio, .subtitle]))), count: 2),
            clipboardText: nil, reportText: nil, record: nil, historyFailed: false,
            details: [ItemDetails(), ItemDetails()])
        let result = ActivityResult(outcome, fileNames: ["One", "Two"])
        XCTAssertEqual(result.status, .awaitingConfirmation)
        XCTAssertEqual(result.confirmations.map(\.file), ["One", "Two"])
        XCTAssertTrue(result.problems.isEmpty)
    }

    func testClosingActivityRetainsDownloadsUntilGroupIsDeclined() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let downloader = try MediaDownloader(tools: tools)
        let page = try XCTUnwrap(URL(string: "https://example.com/video"))
        let analysis = try await downloader.analyze(urls: [page])
        let source = try XCTUnwrap(analysis.sources.first)
        let receipt = #"{"id":"fixture","title":"Fixture","webpage_url":"https://example.com/video"}"#
        try Data("#!/bin/sh\necho '\(receipt)' > selected.json\necho video > download.mp4\n".utf8).write(
            to: tools.python)
        let probe = #"{"streams":[{"codec_type":"video","nb_read_packets":"1"},{"codec_type":"subtitle"}]}"#
        try Data("#!/bin/sh\necho '\(probe)'\n".utf8).write(to: tools.ffprobe)
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.notificationsEnabled = false
        let notifier = BatchNotifier(settings: store)
        let jobs = JobCenter(
            engine: try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 1),
            settings: store, notifier: notifier)
        let activity = ActivityWindow(jobs: jobs, settings: store, notifier: notifier)
        jobs.onStart = { [weak activity] in activity?.started($0) }
        jobs.showsFinished = { [weak activity] in activity?.finished($0, outcome: $1) ?? false }
        let request = MediaDownloadRequest(
            destination: root, selections: Array(repeating: .init(source: source, format: .mp4), count: 3))
        let (id, task) = try jobs.runDownloads(request, tools: tools)
        _ = await task.value
        XCTAssertTrue(jobs.active.isEmpty)
        let registry = root.appending(path: "support/staging.json")
        let inputs = try JSONDecoder().decode([String].self, from: Data(contentsOf: registry)).map {
            URL(filePath: $0).appending(path: "download.mp4")
        }
        XCTAssertEqual(inputs.count, 3)
        let panel = try XCTUnwrap(
            NSApp.windows.first { $0.title == String(localized: "MacEase Activity") && $0.isVisible })
        panel.displayIfNeeded()
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertFalse(NSApp.isActive)
        XCTAssertFalse(activity.windowShouldClose(panel))
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(jobs.downloadSessions[id]?.pending.count, 3)
        XCTAssertTrue(inputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        jobs.resolveDownloads(id, indices: [0, 1, 2], approve: false)
        XCTAssertTrue(inputs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Fixture.mp4").path))
        activity.dismissBatch(id)
    }

    func testDownloadChoicesSurviveReopeningWithoutChangingOtherWindows() async throws {
        let root = try fixtureFolder()
        let defaults = try makeIsolatedDefaults()
        func open() -> MediaDownloadModel {
            MediaDownloadModel(destination: root, settings: SettingsStore(defaults: defaults))
        }
        let first = open()
        let other = open()
        XCTAssertEqual(first.kind, .video)
        XCTAssertEqual(first.format, .source)
        first.kind = .audio
        XCTAssertEqual(first.format, .audio)
        first.format = .mp3
        first.audioBitrate = 320
        first.subtitleFormat = .srt
        first.kind = .images
        XCTAssertEqual(first.format, .source)
        first.kind = .video
        XCTAssertEqual(first.format, .source)
        first.format = .mp4
        first.urls = "https://example.com/private"
        XCTAssertEqual(other.format, .source)
        await first.close()
        let reopened = open()
        XCTAssertEqual(reopened.kind, .video)
        XCTAssertEqual(reopened.format, .mp4)
        XCTAssertEqual(reopened.urls, "")
        reopened.kind = .audio
        XCTAssertEqual(reopened.format, .mp3)
        XCTAssertEqual(reopened.audioBitrate, 320)
        XCTAssertEqual(reopened.subtitleFormat, .srt)
        await reopened.close()
        let music = open()
        XCTAssertEqual(music.kind, .audio)
        XCTAssertEqual(music.format, .mp3)
        music.kind = .video
        XCTAssertEqual(music.format, .mp4)
        music.kind = .images
        let gallery = open()
        XCTAssertEqual(gallery.kind, .images)
        XCTAssertEqual(gallery.format, .source)
        SettingsStore(defaults: defaults).resetAll()
        let reset = open()
        XCTAssertEqual(reset.kind, .video)
        XCTAssertEqual(reset.format, .source)
        reset.kind = .audio
        XCTAssertEqual(reset.format, .audio)
        XCTAssertNil(reset.audioBitrate)
        XCTAssertEqual(reset.subtitleFormat, .vtt)
        var invalid = MediaDownloadModel.Choices()
        invalid.video = .wav
        invalid.audio = .mkv
        invalid.audioBitrate = 999
        SettingsStore(defaults: defaults).remember(invalid, for: .folderDownloadMedia)
        let repaired = open()
        XCTAssertEqual(repaired.format, .source)
        repaired.kind = .audio
        XCTAssertEqual(repaired.format, .audio)
        XCTAssertNil(repaired.audioBitrate)
        await repaired.close()
        for model in [reset, music, gallery, other] { await model.close() }
    }

    func testReturnDownloadsListedResultsButAnalyzesEditedURLs() async throws {
        let root = try fixtureFolder()
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root))
        addTeardownBlock { await model.close() }
        var requests: [MediaDownloadRequest] = []
        var results: [ItemOutcome] = [.failed(.decodeFailed("fixture")), .succeeded(outputs: [root], warnings: [])]
        let start: MediaDownloadModel.StartDownloads = { request in
            requests.append(request)
            let result = results.removeFirst()
            let batchID = UUID()
            let task = Task<BatchOutcome?, Never> {
                BatchOutcome(
                    batchID: batchID, operation: .folderDownloadMedia, inputs: [[]], outcomes: [result],
                    clipboardText: nil, reportText: nil, record: nil, historyFailed: false, details: [ItemDetails()])
            }
            return (batchID, task)
        }

        model.urls = "https://example.com/video"
        model.submitURLs(start)
        try await eventually { !model.sources.isEmpty }
        XCTAssertTrue(requests.isEmpty)

        model.urls += "\n"
        XCTAssertTrue(model.sources.isEmpty)
        model.submitURLs(start)
        XCTAssertTrue(model.isAnalyzing)
        try await eventually { !model.sources.isEmpty }
        XCTAssertTrue(requests.isEmpty)

        model.submitURLs(start)
        XCTAssertEqual(requests.map(\.selections.count), [1])
        XCTAssertEqual(requests.first?.destination, root)
        XCTAssertTrue(model.urls.isEmpty)
        let download = try XCTUnwrap(model.downloads.first)
        XCTAssertEqual(model.status(of: download, progress: nil), .queued)
        var running = JobCenter.ActiveBatch(
            id: UUID(), batchID: download.batchID, operation: .folderDownloadMedia, fileNames: ["Fixture"])
        running.itemPhases = [.downloading]
        running.stageFractions = [0.4]
        XCTAssertEqual(model.status(of: download, progress: running), .running(.downloading, fraction: 0.4))

        try await eventually { model.downloads.first?.outcome != nil }
        XCTAssertEqual(
            model.status(of: try XCTUnwrap(model.downloads.first), progress: nil),
            .failed(UserMessages.describeDownloadFailure(.decodeFailed("fixture"), title: "Fixture")))
        model.retry(download.id, start)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.selections, requests.first?.selections)
        XCTAssertEqual(model.downloads.count, 1)
        try await eventually { model.downloads.first?.outcome != nil }
        XCTAssertEqual(model.status(of: try XCTUnwrap(model.downloads.first), progress: nil), .done([root]))
    }

    func testItemOutcomesAndRetryArriveBeforeTheBatchFinishes() async throws {
        let root = try fixtureFolder()
        let defaults = try makeIsolatedDefaults()
        let settings = SettingsStore(defaults: defaults)
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 4)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root, count: 4))
        addTeardownBlock { await model.close() }
        let held = AsyncStream<Void>.makeStream()
        defer { held.continuation.finish() }
        var requests: [MediaDownloadRequest] = []
        var tasks: [Task<BatchOutcome?, Never>] = []
        let start: MediaDownloadModel.StartDownloads = { request in
            requests.append(request)
            let retry = requests.count > 1
            let work = request.selections.indices.map { index in
                WorkItem(inputs: []) { context in
                    context.phase(.downloading)
                    if !retry {
                        switch index {
                        case 0: throw EngineError.protectionDiskFull
                        case 2: throw CancellationError()
                        case 3:
                            for await _ in held.stream { break }
                        default: break
                        }
                    }
                    let name = retry ? "retry.txt" : "download-\(index).txt"
                    let staged = try context.stagingURL(for: root, name: name)
                    try Data("downloaded".utf8).write(to: staged)
                    return .created(in: root, outputs: [StagedFile(url: staged, name: name, check: .text(.utf8))])
                }
            }
            let batch = Batch(operation: .folderDownloadMedia, items: work)
            let task = jobs.run(batch: batch)
            tasks.append(task)
            self.addTeardownBlock {
                task.cancel()
                _ = await task.value
            }
            return (batch.id, task)
        }
        model.urls = "https://example.com/playlist"
        model.analyze()
        try await eventually { model.sources.count == 4 }
        model.selectedIDs = Set(model.sources.map(\.id))
        model.download(start)
        let rows = model.downloads
        XCTAssertEqual(rows.count, 4)
        let batchID = try XCTUnwrap(rows.first?.batchID)
        try await eventually {
            jobs.active.first { $0.batchID == batchID }?.completedItems == 3
        }
        let progress = try XCTUnwrap(jobs.active.first { $0.batchID == batchID })
        XCTAssertTrue(model.downloads.allSatisfy { $0.outcome == nil })
        XCTAssertEqual(
            model.status(of: rows[0], progress: progress),
            .failed(UserMessages.describeResult(.protectionDiskFull, file: rows[0].selection.source.title)))
        let output = root.appending(path: "download-1.txt")
        XCTAssertEqual(model.status(of: rows[1], progress: progress), .done([output]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(model.status(of: rows[2], progress: progress), .cancelled)
        XCTAssertEqual(model.status(of: rows[3], progress: progress), .running(.downloading, fraction: nil))
        model.retry(rows[1].id, progress: progress, start)
        model.retry(rows[2].id, progress: progress, start)
        XCTAssertEqual(requests.count, 1)
        model.retry(rows[0].id, progress: progress, start)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].selections, [rows[0].selection])
        XCTAssertNotEqual(model.downloads[0].batchID, batchID)
        XCTAssertEqual(model.status(of: model.downloads[0], progress: progress), .queued)
        try await eventually { model.downloads[0].outcome != nil }
        let retried = root.appending(path: "retry.txt")
        XCTAssertEqual(model.status(of: model.downloads[0], progress: nil), .done([retried]))
        held.continuation.finish()
        for task in tasks { _ = await task.value }
        try await eventually { model.downloads.allSatisfy { $0.outcome != nil } }
        XCTAssertEqual(model.status(of: model.downloads[0], progress: nil), .done([retried]))
        XCTAssertEqual(model.status(of: model.downloads[1], progress: nil), .done([output]))
        XCTAssertEqual(model.status(of: model.downloads[2], progress: nil), .cancelled)
    }

    func testReadyLinksCanDownloadWhileOtherLinksWaitAndMoreArrive() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let script = """
            #!/bin/sh
            for argument; do page="$argument"; done
            name=${page##*/}
            echo "$name" >> '\(root.path)/starts'
            case "$name" in
              first|second) while [ ! -f "\(root.path)/$name" ]; do sleep 0.05; done ;;
            esac
            printf '{"id":"%s","title":"%s","webpage_url":"%s"}' "$name" "$name" "$page"
            """
        try Data(script.utf8).write(to: tools.python)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let starts = root.appending(path: "starts")
        func started() -> [String] {
            (try? String(contentsOf: starts, encoding: .utf8).split(separator: "\n").map(String.init)) ?? []
        }
        let first = "https://example.com/first"
        let second = "https://example.com/second"
        model.urls = [first, second, first].joined(separator: "\n")
        model.analyze()
        let third = try XCTUnwrap(URL(string: "https://example.com/third"))
        model.addDroppedURLs([third, third])
        try await eventually { started().count >= 2 }
        XCTAssertEqual(started().sorted(), ["first", "second"])
        try Data().write(to: root.appending(path: "second"))
        try await eventually { model.sources.count == 2 }
        XCTAssertEqual(model.sources.map(\.title), ["second", "third"])
        XCTAssertTrue(model.isAnalyzing)
        XCTAssertTrue(model.canDownload)
        model.urls = "https://example.com/fourth"
        XCTAssertTrue(model.canAnalyze)
        model.analyze()
        var requests: [MediaDownloadRequest] = []
        let held = AsyncStream<Void>.makeStream()
        defer { held.continuation.finish() }
        model.download { request in
            requests.append(request)
            return (
                UUID(),
                Task {
                    for await _ in held.stream { break }
                    return nil
                }
            )
        }
        XCTAssertEqual(requests.first?.selections.map(\.source.title), ["second", "third"])
        try await eventually { model.sources.first?.title == "fourth" }
        XCTAssertEqual(model.downloads.count, 2)
        XCTAssertTrue(model.downloads.allSatisfy { $0.outcome == nil })
        XCTAssertTrue(model.isAnalyzing)
        try Data().write(to: root.appending(path: "first"))
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(Set(model.selectedSources.map(\.title)), ["first", "fourth"])
        XCTAssertEqual(started().sorted(), ["first", "fourth", "second", "third"])
        model.kind = .audio
        model.addDroppedURLs([third])
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.selectedSources.map(\.title), ["first", "fourth", "third"])
        XCTAssertTrue(model.downloads.allSatisfy { $0.selection.format == .source })
    }

    func testStoppingRestoresUnfinishedLinksAndKeepsEarlierSelections() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/video"
        model.analyze()
        try await eventually { model.canDownload }
        model.resolution = 720
        let script = """
            #!/bin/sh
            for arg; do name=${arg##*/}; done
            if [ "$name" = slow ] && [ ! -e '\(root.path)/released' ]; then sleep 20; fi
            if [ "$name" = missing ]; then echo 'HTTP Error 404' >&2; exit 1; fi
            printf '{"id":"%s","title":"%s","webpage_url":"%s","formats":[{"height":360,"ext":"mp4"}]}' "$name" "$name" "$arg"
            """
        try Data(script.utf8).write(to: tools.python)
        model.prepareForMoreLinks()
        model.urls = "https://example.com/slow\nhttps://example.com/missing"
        model.analyze()
        try await eventually { model.failures.count == 1 }
        model.urls = "https://example.com/new"
        model.cancelAnalysis()
        XCTAssertEqual(model.urls, "https://example.com/slow\nhttps://example.com/new")
        XCTAssertTrue(model.canDownload)
        XCTAssertFalse(model.isAnalyzing)
        try Data().write(to: root.appending(path: "released"))
        model.analyze()
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.title), ["Fixture", "slow", "new"])
        XCTAssertEqual(model.selectedSources.map(\.title), ["Fixture"])
        XCTAssertEqual(model.resolution, 720)
        model.download { _ in (UUID(), Task { nil }) }
        XCTAssertEqual(model.sources.map(\.title), ["slow", "new"])
        XCTAssertEqual(model.failures.count, 1)
        model.clearResults()
        XCTAssertTrue(model.sources.isEmpty && model.failures.isEmpty)
        XCTAssertEqual(model.downloads.count, 1)
    }

    func testSelectionsBeyondTheLimitCannotStartADownload() async throws {
        let root = try fixtureFolder()
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let listing = """
            #!/bin/sh
            for argument; do page="$argument"; done
            printf '{"entries":['
            i=0
            while [ $i -lt 300 ]; do
              [ $i -gt 0 ] && printf ','
              printf '{"id":"e%s","title":"E","webpage_url":"%s/%s"}' $i "$page" $i
              i=$((i + 1))
            done
            printf ']}'
            """
        for (name, script) in [
            ("python3", listing), ("qjs", "#!/bin/sh\nexit 0\n"), ("ffmpeg", "#!/bin/sh\nexit 0\n"),
            ("ffprobe", "#!/bin/sh\nexit 0\n"),
        ] {
            try Data(script.utf8).write(to: bin.appending(path: name))
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: bin.appending(path: name).path)
        }
        let model = MediaDownloadModel(destination: root, tools: try MediaDownloadTools(directory: bin))
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/a\nhttps://example.com/b"
        model.submitURLs { _ in (UUID(), Task { nil }) }
        try await eventually { model.sources.count == 600 }
        model.selectedIDs = Set(model.sources.map(\.id))
        XCTAssertTrue(model.exceedsSelectionLimit)
        XCTAssertFalse(model.canDownload)
        model.selectedIDs = Set(model.sources.prefix(MediaDownloader.selectionLimit).map(\.id))
        XCTAssertTrue(model.canDownload)
    }

    func testDownloadRowsExplainTheDownloadReason() {
        let row = UserMessages.describeDownloadFailure(
            .decodeFailed("The website refused the request or applied a rate limit"), title: "Clip")
        XCTAssertTrue(row.contains("Clip"))
        XCTAssertFalse(row.contains("decoding failed"))
        XCTAssertNotEqual(row, UserMessages.describeResult(.decodeFailed("x"), file: "Clip"))
    }

    func testActivityNamesTheDownloadAndShowsThePanelReason() {
        let error = EngineError.decodeFailed("The media was not found; it may have been removed")
        let outcome = BatchOutcome(
            batchID: UUID(), operation: .folderDownloadMedia, inputs: [[]],
            outcomes: [.failed(error)], clipboardText: nil, reportText: nil, record: nil, historyFailed: false,
            details: [ItemDetails()])
        let activity = ActivityResult(outcome, fileNames: ["Concert"])
        let expected = UserMessages.describeDownloadFailure(error, title: "Concert")
        XCTAssertEqual(activity.problems.first?.message, expected)
        XCTAssertTrue(activity.details.contains(expected))
        XCTAssertTrue(BatchSummary(outcome, fileNames: ["Concert"]).body.contains(expected))
    }

    private nonisolated static func recognize(_ image: CGImage) throws -> String {
        let recognition = VNRecognizeTextRequest()
        recognition.recognitionLanguages = ["en-US"]
        for (stage, devices) in try recognition.supportedComputeStageDevices {
            for case .cpu(let cpu) in devices {
                recognition.setComputeDevice(.cpu(cpu), for: stage)
                break
            }
        }
        try VNImageRequestHandler(cgImage: image).perform([recognition])
        return (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    func testMP4AndWebMExplainEmbeddedTracksBeforeDownload() async throws {
        if let reason = try await TextRecognitionProbe.unavailableReason(recognize: { try Self.recognize($0) }) {
            throw XCTSkip("Download panel text recognition unavailable: \(reason)")
        }
        let model = MediaDownloadModel(destination: try fixtureFolder())
        addTeardownBlock { await model.close() }
        let frame = NSRect(x: -5000, y: 0, width: 820, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(
            rootView: MediaDownloadView(
                model: model, close: {},
                start: { _ in throw CancellationError() }, progress: { _ in nil }
            )
            .environment(\.locale, Locale(identifier: "en"))
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        let notice =
            "Only the first video and audio tracks are saved. Activity asks before leaving out extra tracks or embedded subtitles."
        for format in [MediaDownloadFormat.mp4, .webm, .source] {
            model.format = format
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let rendered = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rendered)
            let snapshot = XCTAttachment(
                data: try XCTUnwrap(rendered.representation(using: .png, properties: [:])),
                uniformTypeIdentifier: "public.png")
            snapshot.name = "download-panel-" + format.rawValue
            snapshot.lifetime = .keepAlways
            add(snapshot)
            let bitmap = try XCTUnwrap(rendered.cgImage)
            let visible = try Self.recognize(bitmap)
            XCTAssertEqual(visible.contains(notice), format != .source, visible)
        }
    }

    private func fixtureFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseDownloadModel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func fakeTools(in root: URL, count: Int = 1) throws -> MediaDownloadTools {
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        var metadata =
            #"{"id":"fixture","title":"Fixture","webpage_url":"https://example.com/video","duration":10,"formats":[{"height":720,"ext":"mp4"}]}"#
        if count > 1 {
            let entries = (0..<count).map {
                metadata.replacingOccurrences(of: "fixture", with: "fixture-\($0)")
                    .replacingOccurrences(of: "https://example.com/video", with: "https://example.com/video-\($0)")
            }
            metadata = #"{"_type":"playlist","entries":["# + entries.joined(separator: ",") + "]}"
        }
        let scripts = [
            "python3": "#!/bin/sh\nprintf '%s' '\(metadata)'\n",
            "qjs": "#!/bin/sh\nexit 0\n", "ffmpeg": "#!/bin/sh\nexit 0\n", "ffprobe": "#!/bin/sh\nexit 0\n",
        ]
        for (name, script) in scripts {
            let url = bin.appending(path: name)
            try Data(script.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        return try MediaDownloadTools(directory: bin)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out waiting for the download window")
    }
}
