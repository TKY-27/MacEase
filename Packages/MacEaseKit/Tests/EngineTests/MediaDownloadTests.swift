import Darwin
import Foundation
import ImageIO
import MenuCatalog
import Synchronization
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct MediaDownloadTests {
    @Test(arguments: ["probe", "transfer", "rewrite"])
    func healthyDownloadStagesFinish(stage: String) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let child: URL
        let prelude: String
        switch stage {
        case "probe":
            child = fixture.tools.ffprobe
            prelude = "sleep 33"
        case "transfer":
            child = fixture.tools.python
            prelude = "for i in 1 2 3 4; do echo extracting >&2; sleep 16; done"
        default:
            child = fixture.tools.ffmpeg
            prelude = """
                case "$*" in *converted.mp4*"-f null"*) ;; *converted.mp4*)
                    for i in 1 2 3 4 5; do echo "$i" > converted.mp4; sleep 13; done;;
                esac
                """
        }
        let script = try String(contentsOf: child, encoding: .utf8)
        try Data(script.replacingOccurrences(of: "#!/bin/sh", with: "#!/bin/sh\n" + prelude).utf8).write(to: child)
        let format: MediaDownloadFormat = stage == "rewrite" ? .mp4 : .source
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [.init(source: source, format: format)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = result.outcomes.first else {
            Issue.record("Healthy \(stage) stopped: \(result.outcomes)")
            return
        }
    }

    @Test(arguments: ["analysis", "transfer", "conversion", "verification", "thumbnails"])
    func stoppedDownloadStageTimesOut(stage: String) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let page = try #require(URL(string: "https://example.com/video"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        if stage == "thumbnails" {
            let png = try #require(
                Data(
                    base64Encoded:
                        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
            let packet = Data([1]) + withUnsafeBytes(of: UInt32(png.count).bigEndian) { Data($0) } + png
            try packet.write(to: fixture.root.appending(path: "packet"))
            let script = "#!/bin/sh\ncat '\(fixture.root.path)/packet'\nexec sleep 45\n"
            try Data(script.utf8).write(to: fixture.tools.python)
            let fast = page.appending(path: "fast")
            let images = try await downloader.thumbnails(at: [page, fast])
            #expect(Set(images.keys) == [fast])
            #expect(images[fast]?.width == 1)
            return
        }
        let selection = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let remote = stage == "analysis" || stage == "transfer"
        let child = remote ? fixture.tools.python : fixture.tools.ffmpeg
        let existing = try String(contentsOf: child, encoding: .utf8)
        let pattern =
            switch stage {
            case "analysis": "*--skip-download*"
            case "transfer": "*--no-continue*"
            case "conversion": "*converted.mp4*"
            default: "*'-f null'*"
            }
        let stall = """
            case "$*" in \(pattern))
                echo started >> '\(fixture.root.path)/stalls'
                echo MACEASE:fixture:5:10
                echo out_time_us=1
                sleep 65
                exit 77;;
            esac
            """
        try Data(existing.replacingOccurrences(of: "#!/bin/sh", with: "#!/bin/sh\n" + stall).utf8).write(to: child)
        if stage == "analysis" {
            let result = try await downloader.analyze(urls: [page])
            #expect(result.failures.first?.message == MediaToolProcess.timedOutMessage)
        } else {
            let format: MediaDownloadFormat = stage == "conversion" ? .mp4 : .source
            let count = stage == "transfer" ? 2 : 1
            let request = MediaDownloadRequest(
                destination: fixture.destination,
                selections: Array(repeating: .init(source: selection, format: format), count: count))
            let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
            let batch = try downloader.makeBatch(request)
            async let outcome = engine.run(batch, settings: Settings()) { _ in }
            if stage == "transfer" {
                let marker = fixture.root.appending(path: "stalls")
                let deadline = ContinuousClock.now + .seconds(15)
                while (try? String(contentsOf: marker, encoding: .utf8)) != "started\nstarted\n" {
                    try #require(ContinuousClock.now < deadline)
                    try await Task.sleep(for: .milliseconds(20))
                }
                let queued = Batch(
                    operation: .folderDownloadMedia,
                    items: [WorkItem(inputs: [], lane: .download) { _ in .text("finished", .report) }])
                let completed = await engine.run(queued, settings: Settings()) { _ in }
                guard case .succeeded = completed.outcomes.first else {
                    Issue.record("Queued download did not finish"); return
                }
            }
            let outcomes = await outcome.outcomes
            #expect(
                outcomes
                    == Array(repeating: .failed(.decodeFailed(MediaToolProcess.timedOutMessage)), count: count))
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
        }
    }

    @Test(arguments: [("0", false, true), ("0", true, false), ("2", false, false)])
    func sectionBoundsDistinguishFullEpisodes(start: String, hasEnd: Bool, full: Bool) async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let end = hasEnd ? #","section_end":20"# : ""
        let json = #"{"id":"episode","title":"Episode","section_start":\#(start)\#(end)}"#
        try Data(json.utf8).write(to: fixture.root.appending(path: "metadata"))
        let page = try #require(URL(string: "https://example.com/video"))
        let analysis = try await MediaDownloader(tools: fixture.tools).analyze(urls: [page])
        #expect(analysis.sources.count == (full ? 1 : 0))
        #expect(analysis.failures.count == (full ? 0 : 1))
    }

    @Test func nestedPlaylistSharesOneEntryBudget() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let branches = [0, 1].map { branch in
            ["entries": (0..<300).map { ["id": "\(branch)-\($0)", "title": "Video"] }]
        }
        try JSONSerialization.data(withJSONObject: ["entries": branches]).write(
            to: fixture.root.appending(path: "metadata"))
        let result = try await MediaDownloader(tools: fixture.tools).analyze(urls: [
            try #require(URL(string: "https://example.com/video"))
        ])
        #expect(result.sources.isEmpty)
        #expect(result.failures.first?.message == "Playlist exceeds 512 entries")
    }

    @Test(arguments: [false, true])
    func unrelatedSaveCompletesDuringDownloadVerification(replaceDestination: Bool) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let entered = fixture.root.appending(path: "entered")
        let finished = fixture.root.appending(path: "finished")
        let script = """
            #!/bin/sh
            touch '\(entered.path)'
            for attempt in 1 2 3 4 5; do
                [ -f '\(finished.path)' ] && exit 0
                sleep 1
            done
            exit 90
            """
        try Data(script.utf8).write(to: fixture.tools.ffmpeg)
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let request = MediaDownloadRequest(destination: fixture.destination, selections: [.init(source: source)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 2)
        let batch = try downloader.makeBatch(request)
        async let media = engine.run(batch, settings: Settings()) { _ in }
        let deadline = ContinuousClock.now + .seconds(10)
        while !FileManager.default.fileExists(atPath: entered.path) {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        if replaceDestination {
            try FileManager.default.moveItem(at: fixture.destination, to: fixture.root.appending(path: "moved"))
            try FileManager.default.createDirectory(at: fixture.destination, withIntermediateDirectories: false)
        }
        let sibling = Batch(
            operation: .folderDownloadMedia,
            items: [
                WorkItem(inputs: []) { _ in
                    let source = fixture.root.appending(path: "small.txt")
                    try Data("ok".utf8).write(to: source)
                    return .created(
                        in: fixture.root, outputs: [.init(url: source, name: "finished", check: .text(.utf8))])
                }
            ])
        let small = await engine.run(sibling, settings: Settings()) { _ in }
        #expect(small.outcomes.first == .succeeded(outputs: [finished], warnings: []))
        let outcome = await media
        if replaceDestination {
            #expect(outcome.outcomes == [.skipped(.changedSinceScan)])
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
            return
        }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("Verification blocked the sibling save: \(outcome.outcomes)")
            return
        }
    }

    @Test(arguments: [false, true])
    func refusesChangedDownloadAtPublication(replace: Bool) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let source = fixture.root.appending(path: "verified.mp4")
        try Data("first".utf8).write(to: source)
        let output = StagedFile(url: source, name: "movie.mp4", check: .downloadedMedia(fixture.tools, duration: nil))
        await #expect(throws: FileCommitter.Failure.changedSinceScan) {
            _ = try await FileCommitter().create([output], in: fixture.destination) { phase in
                if phase == .saving {
                    #expect(throws: Never.self) {
                        try Data((replace ? "other" : "changed").utf8).write(
                            to: source, options: replace ? .atomic : [])
                    }
                }
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func groupedMovesRollBackAtEveryMember() async throws {
        let seed: UInt64 = 2003
        var random = SeededRandom(seed: seed)
        let root = try TestVolume.makeFolder()
        let other = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: other) } }
        let engine = try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 1)
        for index in 0..<6 {
            let label: Comment = "seed \(seed) case \(index)"
            let destination = root.appending(path: "destination-\(index)")
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let members = (0..<6).map { position in
                let name = "\(position)-\(random.next()).txt"
                return StagedFile(
                    url: (position == index ? other : root).appending(path: name), name: name, check: .text(.utf8))
            }
            let contents = members.map { _ in Data(String(random.next()).utf8) }
            for (member, bytes) in zip(members, contents) { try bytes.write(to: member.url) }
            let work = WorkItem(inputs: []) { _ in .created(in: destination, outputs: members) }
            let outcome = await engine.run(Batch(operation: .folderDownloadMedia, items: [work]), settings: Settings())
            { _ in }
            guard case .failed = outcome.outcomes.first else {
                Issue.record("seed \(seed) case \(index): expected failure"); return
            }
            #expect(outcome.record == nil, label)
            #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty, label)
            for (member, bytes) in zip(members, contents) { #expect(try Data(contentsOf: member.url) == bytes, label) }
        }
    }

    @Test(arguments: [
        "file:///etc/passwd", "https://user:password@example.com/video", "https:///", "--help",
        "https://example.com/\nvideo",
    ])
    func rejectsUnsafeURLs(_ text: String) {
        #expect(throws: EngineError.self) { try MediaDownloader.validateURL(text) }
    }

    @Test func portraitDimensionsExcludeStoryboardAndAudioFormats() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let metadata = """
            {"id":"portrait","title":"Portrait","webpage_url":"https://example.com/video", "formats":[
              {"width":1080,"height":1440,"ext":"mp4","vcodec":"h264"},
              {"width":540,"height":720,"ext":"mp4","vcodec":"h264"},
              {"width":48,"height":27,"ext":"mhtml","vcodec":"none","acodec":"none"},
              {"height":144,"ext":"m4a","vcodec":"none"}]}
            """
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let analysis = try await downloader.analyze(urls: [try #require(URL(string: "https://example.com/video"))])
        let source = try #require(analysis.sources.first)
        #expect(source.resolutions == [1440, 720])
        #expect(source.availableFormats == ["m4a", "mp4"])
        #expect(
            source.videoDimensions == [
                MediaVideoDimensions(width: 1080, height: 1440), MediaVideoDimensions(width: 540, height: 720),
            ])
        let request = MediaDownloadRequest(
            destination: fixture.destination,
            selections: [MediaDownloadSelection(source: source, resolution: 720)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("Portrait resolution download failed: \(outcome.outcomes)")
            return
        }
        let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
        #expect(arguments.contains("--format\nmacease-video-720\n"))
        #expect(arguments.contains("--abort-on-unavailable-fragments"))
        #expect(arguments.contains("--xff\nnever"))
        #expect(arguments.contains("--downloader\nnative"))
        let calls = try String(contentsOf: fixture.root.appending(path: "calls"), encoding: .utf8)
        #expect(calls.split(separator: "\n").count == 2)
    }

    @Test func uncertainDRMRenditionsAreSkippedWhileClearOnesStayOffered() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let metadata = """
            {"id":"mixed","title":"Mixed","webpage_url":"https://example.com/video","has_drm":"maybe","formats":[
              {"height":1080,"ext":"mp4","vcodec":"h264","has_drm":"maybe"},
              {"height":720,"ext":"mp4","vcodec":"h264","has_drm":false},
              {"height":480,"ext":"mp4","vcodec":"h264","has_drm":true}]}
            """
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let analysis = try await downloader.analyze(urls: [try #require(URL(string: "https://example.com/video"))])
        #expect(analysis.failures.isEmpty)
        #expect(analysis.sources.first?.resolutions == [720])
        let uncertainOnly = """
            {"id":"maybe","title":"Maybe","webpage_url":"https://example.com/video","formats":[
              {"height":1080,"ext":"mp4","vcodec":"h264","has_drm":"maybe"},
              {"height":720,"ext":"mp4","vcodec":"h264","has_drm":7}]}
            """
        try Data(uncertainOnly.utf8).write(to: fixture.root.appending(path: "metadata"))
        let refused = try await downloader.analyze(urls: [try #require(URL(string: "https://example.com/video"))])
        #expect(refused.failures.map(\.message) == ["DRM-protected media is unsupported"])
    }

    @Test func streamsYtDLPCannotFetchNativelyAreRefusedAtAnalysis() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let mixed = """
            {"id":"m","title":"M","webpage_url":"https://example.com/video","formats":[
              {"height":1080,"ext":"flv","vcodec":"h264","acodec":"aac","protocol":"rtmp"},
              {"height":720,"ext":"mp4","vcodec":"h264","acodec":"aac","protocol":"m3u8_native"}]}
            """
        try Data(mixed.utf8).write(to: fixture.root.appending(path: "metadata"))
        #expect(try await downloader.analyze(urls: [page]).sources.first?.resolutions == [720])
        let streamOnly = #"{"id":"r","title":"R","webpage_url":"https://example.com/video","protocol":"rtmp_ffmpeg"}"#
        try Data(streamOnly.utf8).write(to: fixture.root.appending(path: "metadata"))
        #expect(
            try await downloader.analyze(urls: [page]).failures.map(\.message) == [MediaToolProcess.streamOnlyMessage])
    }

    /// Analysis offers what the transfer accepts.
    @Test func drmEligibilityMatchesThePinnedTransferFilters() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let seed: UInt64 = 0xD5A1_E1E6
        var random = SeededRandom(seed: seed)
        let flags = ["", #","has_drm":false"#, #","has_drm":true"#, #","has_drm":"maybe""#]
        let rendition = #""vcodec":"avc1","acodec":"mp4a","ext":"mp4""#
        // Page-level DRM over clear formats.
        var cases = [
            #"{"id":"v","title":"V","webpage_url":"https://example.com/video","extractor":"generic","#
                + #""extractor_key":"Generic","has_drm":true,"formats":[{"format_id":"f0","#
                + #""url":"https://media.invalid/page","height":720,"# + rendition + #","has_drm":false}]}"#
        ]
        for number in 0..<120 {
            let root = flags[Int(random.next() % 4)]
            let formats = (0..<Int(random.next() % 4)).map { index in
                #"{"format_id":"f\#(index)","url":"https://media.invalid/\#(number)/\#(index)","height":\#(360 * (index + 1)),"#
                    + rendition + flags[Int(random.next() % 4)] + "}"
            }
            let single = #","url":"https://media.invalid/\#(number)","height":720,"# + rendition
            let entry =
                #"{"id":"v","title":"V","webpage_url":"https://example.com/video","extractor":"generic","#
                + #""extractor_key":"Generic""# + root
                + (formats.isEmpty ? single : #","formats":["# + formats.joined(separator: ",") + "]") + "}"
            cases.append(entry)
        }
        let arguments =
            MediaDownloader.transferFilters(identifier: "v")
            + MediaDownloader.formatArguments(MediaDownloadSelection(source: Self.fixtureSource))
        // Analysis reads what the pinned tool prints.
        let harness =
            MediaDownloadPolicyTests.selectorPrelude + """
                import copy, json, sys, yt_dlp
                analysis, transfer = json.loads(sys.argv[2]), json.loads(sys.argv[3])
                for entry in json.load(open(sys.argv[1])):
                    parameters = yt_dlp.parse_options(analysis).ydl_opts
                    parameters.update(quiet=True, no_warnings=True, check_formats=False)
                    with yt_dlp.YoutubeDL(parameters) as ydl:
                        try:
                            printed = ydl.sanitize_info(ydl.process_ie_result(copy.deepcopy(entry), download=False))
                        except Exception:
                            printed = None
                    parameters = yt_dlp.parse_options(transfer).ydl_opts
                    parameters.update(quiet=True, no_warnings=True, simulate=True, check_formats=False)
                    accepted = []
                    with yt_dlp.YoutubeDL(parameters) as ydl:
                        ydl.process_info = lambda resolved: accepted.append(ydl._match_entry(resolved) is None)
                        try:
                            ydl.process_ie_result(entry, download=True)
                        except Exception:
                            pass
                    print(json.dumps([printed, accepted == [True]]))
                """
        let output = try await MediaDownloadPolicyTests.python(
            harness,
            [
                "input.json",
                String(decoding: try JSONEncoder().encode(MediaDownloader.analysisOptions), as: UTF8.self),
                String(decoding: try JSONEncoder().encode(arguments), as: UTF8.self),
            ],
            input: Data(("[" + cases.joined(separator: ",") + "]").utf8),
            tools: try MediaDownloadPolicyTests.pinnedTools())
        let lines = output.split(separator: "\n")
        try #require(lines.count == cases.count, "seed \(seed)")
        var offered: Set<Bool> = []
        for (entry, line) in zip(cases, lines) {
            let stages = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [Any])
            let printed = try JSONSerialization.data(withJSONObject: stages[0], options: .fragmentsAllowed)
            try printed.write(to: fixture.root.appending(path: "metadata"))
            let analyzed = try await !downloader.analyze(urls: [page]).sources.isEmpty
            #expect(analyzed == (stages[1] as? Bool), "seed \(seed): \(entry)")
            offered.insert(analyzed)
        }
        #expect(offered == [true, false], "seed \(seed)")
    }

    private static let fixtureSource = MediaSource(
        id: "https://example.com/video#v", webpageURL: URL(filePath: "/"), title: "V", duration: nil,
        resolutions: [], subtitles: [], isPlaylistEntry: false)

    @Test(arguments: [
        ("https://i.example.com/thumb.jpg", true), ("http://i.example.com/thumb.jpg", false),
        ("file:///etc/passwd", false), ("https://user:secret@i.example.com/t.jpg", false),
    ])
    func thumbnailsAcceptOnlyPlainHTTPS(thumbnail: String, accepted: Bool) async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let metadata =
            #"{"id":"t","title":"T","webpage_url":"https://example.com/video","thumbnail":"\#(thumbnail)"}"#
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let analysis = try await downloader.analyze(urls: [try #require(URL(string: "https://example.com/video"))])
        let source = try #require(analysis.sources.first)
        #expect((source.thumbnailURL?.absoluteString == thumbnail) == accepted)
        #expect(accepted || source.thumbnailURL == nil)
        await #expect(throws: EngineError.self) {
            _ = try await downloader.thumbnail(at: try #require(URL(string: "http://127.0.0.1/thumb.jpg")))
        }
    }

    @Test func thumbnailDecodingBoundsPixelsAndRejectsGarbage() throws {
        let image = try #require(
            CGContext(
                data: nil, width: 1_280, height: 720, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .makeImage())
        let encoded = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        let thumbnail = try MediaDownloader.thumbnailImage(from: encoded as Data)
        #expect(max(thumbnail.width, thumbnail.height) == 320)
        #expect(throws: EngineError.self) { try MediaDownloader.thumbnailImage(from: Data("not an image".utf8)) }
    }

    @Test func analysesRespectInputOrderAndDeduplicateBeforeLaunch() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let starts = fixture.root.appending(path: "requests")
        let script = """
            #!/bin/sh
            for arg; do name=${arg##*/}; done
            echo "$name" >> '\(starts.path)'
            if [ "$name" = first ]; then
                for i in 1 2 3 4 5; do
                    [ -e '\(fixture.root.path)/second' ] && break
                    sleep 0.1
                done
                test -e '\(fixture.root.path)/second' || exit 1
            fi
            touch "\(fixture.root.path)/$name"
            printf '{"id":"%s","title":"%s","webpage_url":"%s"}' "$name" "$name" "$arg"
            """
        try Data(script.utf8).write(to: fixture.tools.python)
        let urls = try ["first", "second", "first", "third"].map {
            try MediaDownloader.validateURL("https://example.com/" + $0)
        }
        let result = try await MediaDownloader(tools: fixture.tools).analyze(urls: urls)
        #expect(result.failures.isEmpty)
        #expect(result.sources.map(\.title) == ["first", "second", "third"])
        let recorded = try String(contentsOf: starts, encoding: .utf8)
        #expect(recorded.split(separator: "\n").sorted() == ["first", "second", "third"])
    }

    @Test func analyzesSubprocessMetadataAndSanitizesFailure() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let analysis = try await downloader.analyze(urls: [
            try #require(URL(string: "https://example.com/video")),
            try #require(URL(string: "https://example.com/fail?secret=private")),
        ])
        let source = try #require(analysis.sources.first)
        #expect(source.title == "Fixture")
        #expect(source.resolutions == [1080, 720])
        #expect(source.availableFormats == ["mp4", "webm"])
        #expect(source.subtitles.contains(MediaSubtitle(language: "en", automatic: false)))
        #expect(source.subtitles.contains(MediaSubtitle(language: "ja", automatic: true)))
        #expect(analysis.failures.count == 1)
        #expect(analysis.failures[0].message == "The website refused the request or applied a rate limit")
        #expect(!analysis.failures[0].message.contains("private"))
        let arguments = try String(contentsOf: fixture.root.appending(path: "failure-arguments"), encoding: .utf8)
        #expect(arguments.hasPrefix("-I\n-B\n-c\n" + PublicNetwork.launcher + "\nyt_dlp\n"))
        #expect(arguments.contains("--ignore-config\n--no-plugin-dirs\n--no-update"))
        #expect(arguments.contains("--no-remote-components"))
        #expect(arguments.contains("--xff\nnever"))
        #expect(arguments.contains("--no-js-runtimes\n--js-runtimes\nquickjs:" + fixture.tools.quickJS.path))
        #expect(arguments.contains("--\nhttps://example.com/fail?secret=private"))
    }

    @Test func commitsWithoutOverwritingAndRecordsRetryFailures() async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let analysis = try await downloader.analyze(urls: [try #require(URL(string: "https://example.com/video"))])
        let source = try #require(analysis.sources.first)
        let selection = MediaDownloadSelection(source: source)
        let request = MediaDownloadRequest(destination: fixture.destination, selections: [selection])
        let original = fixture.destination.appending(path: "Fixture.mp4")
        try Data("original".utf8).write(to: original)
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let snapshots = Mutex<[BatchProgress]>([])
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) {
            snapshot in snapshots.withLock { $0.append(snapshot) }
        }
        guard case .succeeded(let outputs, _) = outcome.outcomes.first else {
            Issue.record("Download failed: \(outcome.outcomes)")
            return
        }
        #expect(outputs.map(\.lastPathComponent) == ["Fixture (2).mp4"])
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
        #expect(try String(contentsOf: outputs[0], encoding: .utf8) == "fixture-media")
        #expect(outcome.record?.outputPaths == outputs.map(\.path))
        #expect(request.retryingFailed(outcome) == nil)
        #expect(snapshots.withLock { $0.contains { $0.currentFileFraction == 0.5 } })
        let journal = fixture.root.appending(path: "support/history.json")
        #expect(try Data(contentsOf: journal).range(of: Data("example.com".utf8)) == nil)
        let undone = try await engine.undo(outcome.batchID)
        #expect(undone == [.restored])
        #expect(!FileManager.default.fileExists(atPath: outputs[0].path))
        #expect(try String(contentsOf: original, encoding: .utf8) == "original")
    }

    @Test(arguments: [false, true], ["", " .  . ", "  ..旅の記録.. ", "../../外部:名前\\保存"])
    func subtitlesShareMediaCollisionSuffix(sidecarOccupied: Bool, customName: String) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let analysis = try await downloader.analyze(urls: [page])
        let source = try #require(analysis.sources.first)
        let base = customName.contains("旅") ? "旅の記録" : (customName.contains("/") ? "_.._外部_名前_保存" : "Fixture")
        let occupied = fixture.destination.appending(path: base + (sidecarOccupied ? ".en.vtt" : ".mp4"))
        try Data("original".utf8).write(to: occupied)
        let selection = MediaDownloadSelection(
            source: source, subtitle: MediaSubtitle(language: "en", automatic: false), customName: customName)
        if base == "Fixture" { #expect(selection.customName == nil) }
        let request = MediaDownloadRequest(destination: fixture.destination, selections: [selection])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded(let outputs, _) = outcome.outcomes.first else {
            Issue.record("Grouped download failed: \(outcome.outcomes)")
            return
        }
        #expect(outputs.map(\.lastPathComponent) == [base + " (2).mp4", base + " (2).en.vtt"])
        let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
        #expect(arguments.contains("download.%(ext)s"))
        if base != "Fixture" { #expect(!arguments.contains(base)) }
        for output in outputs {
            let attribute = try FinderAttributes.extendedAttribute("com.apple.metadata:kMDItemWhereFroms", of: output)
            let encoded = try #require(attribute)
            let links = try PropertyListSerialization.propertyList(from: encoded, format: nil) as? [String]
            #expect(links == [page.absoluteString])
        }
        #expect(try String(contentsOf: occupied, encoding: .utf8) == "original")
        #expect(outcome.record?.outputPaths == outputs.map(\.path))
        #expect(request.retryingFailed(outcome) == nil)
        #expect(try await engine.undo(outcome.batchID) == [.restored, .restored])
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path) == [
                occupied.lastPathComponent
            ])
    }

    @Test func failedGroupMoveRollsBackEarlierOutput() async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let first = fixture.root.appending(path: "primary.txt")
        let second = FileManager.default.temporaryDirectory.appending(path: "MacEaseCrossVolume-" + UUID().uuidString)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: second) } }
        try Data("primary".utf8).write(to: first)
        try Data("subtitle".utf8).write(to: second)
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let batch = Batch(
            operation: .folderDownloadMedia,
            items: [
                WorkItem(inputs: []) { _ in
                    .created(
                        in: fixture.destination,
                        outputs: [
                            StagedFile(url: first, name: "Media.txt", check: .text(.utf8)),
                            StagedFile(url: second, name: "Media.en.txt", check: .text(.utf8)),
                        ])
                }
            ])
        let outcome = await engine.run(batch, settings: Settings()) { _ in }
        guard case .failed = outcome.outcomes.first else {
            Issue.record("Cross-volume rename must fail")
            return
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
        #expect(try String(contentsOf: first, encoding: .utf8) == "primary")
        #expect(try String(contentsOf: second, encoding: .utf8) == "subtitle")
        #expect(outcome.record == nil)
    }

    @Test func splitPacketChecksOverlapAndRejectAnEmptySoundtrackBeforeMerging() async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try MediaDownloader.validateURL("https://example.com/video")
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let transfer = """
            #!/bin/sh
            cat > selected.json <<'JSON'
            {"id":"fixture","title":"Pair","webpage_url":"https://example.com/video",
             "macease_components":["download.mp4","download.m4a"]}
            JSON
            echo picture > download.mp4
            echo soundtrack > download.m4a
            """
        try Data(transfer.utf8).write(to: fixture.tools.python)
        let probe = """
            #!/bin/sh
            case "$*" in
              *-count_packets*download.mp4*) kind=video; other=audio; count=3;;
              *-count_packets*download.m4a*) kind=audio; other=video; count=0;;
              *) exit 1;;
            esac
            touch "$kind.ready"
            remaining=100
            while [ ! -e "$other.ready" ]; do
              remaining=$((remaining-1))
              [ "$remaining" -gt 0 ] || exit 2
              sleep 0.05
            done
            printf '{"streams":[{"codec_type":"%s","nb_read_packets":"%s"}]}' "$kind" "$count"
            """
        try Data(probe.utf8).write(to: fixture.tools.ffprobe)
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let request = MediaDownloadRequest(destination: fixture.destination, selections: [.init(source: source)])
        let result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        #expect(result.outcomes == [.failed(.decodeFailed("Downloaded media has no valid packets"))])
        #expect(!FileManager.default.fileExists(atPath: fixture.root.appending(path: "conversion-arguments").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test(arguments: [true, false])
    func eachStagedInputIsDecodedOnce(audioOnly: Bool) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        if audioOnly {
            let json = #"{"streams":[{"codec_type":"audio","codec_name":"aac","nb_read_packets":"3"}]}"#
            try Data("#!/bin/sh\necho '\(json)'\n".utf8).write(to: fixture.tools.ffprobe)
        }
        let invocations = fixture.root.appending(path: "ffmpeg-calls")
        let converter = try String(contentsOf: fixture.tools.ffmpeg, encoding: .utf8)
        try Data(
            converter.replacingOccurrences(of: "#!/bin/sh", with: "#!/bin/sh\necho call >> '\(invocations.path)'").utf8
        )
        .write(to: fixture.tools.ffmpeg)
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let request = MediaDownloadRequest(
            destination: fixture.destination,
            selections: [.init(source: source, format: audioOnly ? .audio : .webm)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = result.outcomes.first else {
            Issue.record("Conversion failed: \(result.outcomes)")
            return
        }
        #expect(
            try String(contentsOf: invocations, encoding: .utf8).split(separator: "\n").count == (audioOnly ? 1 : 2))
    }

    @Test(arguments: ["h264", "vp9"])
    func mp4CopiesCompatibleStreamsAndTranscodesSDRAtHighQuality(codec: String) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        if codec == "vp9" {
            let script = try String(contentsOf: fixture.tools.ffprobe, encoding: .utf8)
            try Data(script.replacingOccurrences(of: "h264", with: codec).utf8).write(to: fixture.tools.ffprobe)
        }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let analysis = try await downloader.analyze(urls: [page])
        let source = try #require(analysis.sources.first)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [MediaDownloadSelection(source: source, format: .mp4)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("Compatible download failed: \(outcome.outcomes)")
            return
        }
        let arguments = try String(contentsOf: fixture.root.appending(path: "conversion-arguments"), encoding: .utf8)
        if codec == "h264" {
            #expect(arguments.contains("-c:v\ncopy\n-c:a\ncopy"))
            #expect(!arguments.contains("h264_videotoolbox"))
        } else {
            #expect(arguments.contains("-c:v\nh264_videotoolbox"))
            #expect(arguments.contains("-q:v\n82\n"))
            #expect(arguments.contains("-fps_mode\npassthrough"))
            #expect(arguments.contains("-enc_time_base:v\ndemux"))
            #expect(arguments.contains("-c:a\ncopy"))
        }
        #expect(arguments.contains("-protocol_whitelist\nfile\n-format_whitelist\n"))
        #expect(arguments.contains(",webvtt,srt\n-i\nfile:"))
    }

    @Test(arguments: ["mux", "decode", "dimensions", "both"])
    func rejectedHVC1MergeRetriesWithInBandHEVC(failure: String) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let probe = """
            #!/bin/sh
            case "$*" in
              *converted.mp4*) tag=hvc1; width=\(failure == "dimensions" ? 304 : 320);;
              *) tag=hev1; width=320;;
            esac
            echo '{"streams":[{"codec_type":"video","codec_name":"hevc","codec_tag_string":"'"$tag"'","width":'"$width"',"height":180,"nb_read_packets":"3"}]}'
            """
        try Data(probe.utf8).write(to: fixture.tools.ffprobe)
        let converter = """
            #!/bin/sh
            for argument; do output="$argument"; done
            case "$*" in
              *"-f data pipe:1"*) printf '\\000\\000\\001@\\001a\\000\\000\\001B\\001b\\000\\000\\001D\\001c';;
              *"-bsf:v hevc_mp4toannexb -tag:v hvc1"*)
                echo incomplete > "$output"
                touch attempted
                if [ "\(failure)" = mux ]; then exit 234; fi;;
              *"-tag:v hev1"*) test -f attempted && test ! -e converted.mp4 && cp download.mp4 "$output";;
              *converted.mp4*"-f null -") if [ "\(failure)" != dimensions ]; then exit 235; fi;;
              *in-band.mp4*"-f null -") if [ "\(failure)" = both ]; then exit 236; fi;;
              *) exit 1;;
            esac
            """
        try Data(converter.utf8).write(to: fixture.tools.ffmpeg)
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [.init(source: source, format: .mp4)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        if failure == "both" {
            guard case .failed(.decodeFailed) = result.outcomes.first else {
                Issue.record("Broken fallback was published: \(result.outcomes)")
                return
            }
            #expect(request.receipt(at: 0) == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
            return
        }
        guard case .succeeded(let outputs, _) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("HEVC fallback failed: \(result.outcomes)")
            return
        }
        #expect(try String(contentsOf: saved, encoding: .utf8) == "fixture-media")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path) == ["Fixture.mp4"])
    }

    @Test(arguments: [
        (MediaDownloadFormat.mp3, "aac", "libmp3lame", "-q:a\n0"),
        (.m4a, "opus", "aac", "-b:a\n256k"),
        (.mp4, "opus", "aac", "-b:a\n256k"),
        (.webm, "aac", "libopus", "-b:a\n192k"),
    ])
    func standardDownloadAudioQuality(format: MediaDownloadFormat, audio: String, encoder: String, quality: String)
        async throws
    {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let script = try String(contentsOf: fixture.tools.ffprobe, encoding: .utf8)
        try Data(script.replacingOccurrences(of: "aac", with: audio).utf8).write(to: fixture.tools.ffprobe)
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try MediaDownloader.validateURL("https://example.com/video")
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [.init(source: source, format: format)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("Download failed: \(outcome.outcomes)")
            return
        }
        let arguments = try String(contentsOf: fixture.root.appending(path: "conversion-arguments"), encoding: .utf8)
        #expect(arguments.contains("-c:a\n\(encoder)\n"))
        #expect(arguments.contains("\n\(quality)\n"))
    }

    @Test func requestedAudioBitrateReplacesDefaultMP3QualityAndIsValidated() async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        for invalid in [
            MediaDownloadSelection(source: source, format: .mp3, audioBitrate: 100),
            MediaDownloadSelection(source: source, format: .flac, audioBitrate: 320),
            MediaDownloadSelection(source: source, format: .opus, audioBitrate: 320),
            MediaDownloadSelection(source: source, format: .aiff, audioBitrate: 128),
        ] {
            #expect(throws: EngineError.invalidInput(.invalidNumericParameter)) {
                try downloader.makeBatch(MediaDownloadRequest(destination: fixture.destination, selections: [invalid]))
            }
        }
        let request = MediaDownloadRequest(
            destination: fixture.destination,
            selections: [MediaDownloadSelection(source: source, format: .mp3, audioBitrate: 320)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("MP3 download failed: \(outcome.outcomes)")
            return
        }
        let arguments = try String(contentsOf: fixture.root.appending(path: "conversion-arguments"), encoding: .utf8)
        #expect(arguments.contains("-c:a\nlibmp3lame\n-b:a\n320k"))
        #expect(!arguments.contains("-q:a"))
    }

    @Test(arguments: ["success", "transient", "liveSibling", "timeout", "offline", "refused"])
    func sharedPlaylistRefreshesOncePerBatch(scenario: String) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let page = try MediaDownloader.validateURL("https://example.com/playlist")
        let entries = ["First", "Second", "Third"].map {
            #"{"id":"\#($0)","title":"\#($0)","webpage_url":"https://example.com/playlist","formats":[{"height":720,"ext":"mp4"}]}"#
        }
        let metadata = fixture.root.appending(path: "metadata")
        try Data(("{\"entries\":[" + entries.joined(separator: ",") + "]}").utf8).write(to: metadata)
        let downloader = try MediaDownloader(tools: fixture.tools)
        let sources = try await downloader.analyze(urls: [page]).sources
        try #require(sources.count == 3)
        try Data(("{\"entries\":[" + entries.reversed().joined(separator: ",") + "]}").utf8).write(to: metadata)
        let launcher = try String(contentsOf: fixture.tools.python, encoding: .utf8)
        let attempts = fixture.root.appending(path: "refreshes")
        let refresh = """
            case "$*" in *--skip-download*)
                echo refresh >> '\(attempts.path)'
                case '\(scenario)' in
                    transient) if [ "$(wc -l < '\(attempts.path)')" -eq 1 ]; then echo 'temporarily unavailable' >&2; exit 1; fi;;
                    liveSibling)
                        if [ "$(wc -l < '\(attempts.path)')" -eq 1 ]; then
                            echo '{"_type":"playlist","playlist_count":4,"entries":[null,null,null,{"is_live":true}]}'
                            echo 'ERROR: unable to download webpage' >&2
                            exit 1
                        fi;;
                    timeout) if [ "$(wc -l < '\(attempts.path)')" -eq 1 ]; then echo 'ERROR: timed out' >&2; exit 1; fi;;
                    offline) echo 'ERROR: unable to download webpage' >&2; exit 1;;
                    refused) echo 'ERROR: HTTP Error 403' >&2; exit 1;;
                esac;;
            esac
            """
        try Data(launcher.replacingOccurrences(of: "#!/bin/sh", with: "#!/bin/sh\n" + refresh).utf8)
            .write(to: fixture.tools.python)
        let probes = fixture.root.appending(path: "packet-probes")
        let script = try String(contentsOf: fixture.tools.ffprobe, encoding: .utf8)
        let record = "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '\(probes.path)'"
        try Data(script.replacingOccurrences(of: "#!/bin/sh", with: record).utf8).write(to: fixture.tools.ffprobe)
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 2)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: sources.map { MediaDownloadSelection(source: $0) })
        let result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        try #require(result.outcomes.count == sources.count)
        let count = try String(contentsOf: attempts, encoding: .utf8).split(separator: "\n").count
        #expect(count == (["offline", "transient", "liveSibling", "timeout"].contains(scenario) ? 2 : 1))
        if scenario == "offline" || scenario == "refused" {
            let reason = scenario == "offline" ? MediaToolProcess.networkMessage : MediaToolProcess.refusedMessage
            #expect(result.outcomes == Array(repeating: .failed(.decodeFailed(reason)), count: sources.count))
            return
        }
        for (source, outcome) in zip(sources, result.outcomes) {
            guard case .succeeded(let outputs, _) = outcome else {
                Issue.record("Playlist selection failed: \(outcome)")
                return
            }
            #expect(outputs.map(\.lastPathComponent) == [source.title + ".mp4"])
        }
        let calls = try String(contentsOf: fixture.root.appending(path: "calls"), encoding: .utf8)
        #expect(calls.split(separator: "\n").count == sources.count + 2)
        let counted = try String(contentsOf: probes, encoding: .utf8).split(separator: "\n")
        #expect(counted.count == sources.count)
        #expect(counted.allSatisfy { $0.contains("-count_packets") })
    }

    @Test(arguments: ["recovers", "offline", "unselected"])
    func incompleteRefreshKeepsResolvedSelections(scenario: String) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let page = try MediaDownloader.validateURL("https://example.com/playlist")
        let first = Self.child(1)
        let second = Self.child(2)
        let listing = #"{"_type":"playlist","entries":[\#(first),\#(second)]}"#
        try Data(listing.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let analyzed = try await downloader.analyze(urls: [page]).sources
        try #require(analyzed.count == 2)
        let attempts = fixture.root.appending(path: "attempts")
        let launcher = try String(contentsOf: fixture.tools.python, encoding: .utf8)
        let refresh = """
            case "$*" in *--skip-download*)
                echo attempt >> '\(attempts.path)'
                if [ "$(wc -l < '\(attempts.path)')" -eq 1 ]; then
                    echo '{"_type":"playlist","entries":[null,\(second)]}'
                elif [ '\(scenario)' = recovers ]; then
                    echo '{"_type":"playlist","entries":[\(first),null]}'
                fi
                echo 'ERROR: unable to download webpage' >&2
                exit 1;;
            esac
            """
        try Data(launcher.replacingOccurrences(of: "#!/bin/sh", with: "#!/bin/sh\n" + refresh).utf8)
            .write(to: fixture.tools.python)
        let selections = analyzed.dropFirst(scenario == "unselected" ? 1 : 0).map { MediaDownloadSelection(source: $0) }
        let request = MediaDownloadRequest(destination: fixture.destination, selections: selections)
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 2)
        let result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        let count = try String(contentsOf: attempts, encoding: .utf8).split(separator: "\n").count
        #expect(count == (scenario == "unselected" ? 1 : 2))
        try #require(result.outcomes.count == selections.count)
        for (index, outcome) in result.outcomes.enumerated() {
            if scenario == "offline", index == 0 {
                #expect(outcome == .failed(.decodeFailed(MediaToolProcess.networkMessage)))
            } else if case .succeeded = outcome {
                #expect(request.receipt(at: index) != nil)
            } else {
                Issue.record("Lost a resolved playlist entry: \(outcome)")
            }
        }
    }

    @Test(arguments: [false, true])
    func sharedPagePlaylistResolvesOnlyTheSelectedEntry(reordered: Bool) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let first =
            #"{"id":"first","title":"First","webpage_url":"https://example.com/playlist","formats":[{"height":720,"ext":"mp4"}]}"#
        let second =
            #"{"id":"second","title":"Second","webpage_url":"https://example.com/playlist","formats":[{"height":720,"ext":"mp4"}]}"#
        let initial = "{\"entries\":[" + first + "," + second + "]}"
        try Data(initial.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/playlist"))
        let analysis = try await downloader.analyze(urls: [page])
        #expect(analysis.sources.count == 2)
        let selected = try #require(analysis.sources.last)
        #expect(selected.playlistIndex == 2)
        if reordered {
            let changed = "{\"entries\":[" + second + "," + first + "]}"
            try Data(changed.utf8).write(to: fixture.root.appending(path: "metadata"))
        }
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [MediaDownloadSelection(source: selected)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded(let outputs, _) = outcome.outcomes.first else {
            Issue.record("Playlist selection failed: \(outcome.outcomes)")
            return
        }
        #expect(outputs.map(\.lastPathComponent) == ["Second.mp4"])
        let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
        #expect(arguments.contains("--yes-playlist\n--playlist-items\n" + (reordered ? "1" : "2")))
        #expect(arguments.contains("!is_live & id ~= '^second$'"))
        #expect(!arguments.contains("--no-playlist"))
    }

    @Test func generatedIdentityFiltersMatchOnlyTheSelectedID() async throws {
        let seed: UInt64 = 6007
        var random = SeededRandom(seed: seed)
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let alphabet = Array("a日🙂&\\'\".[]^$*()+?|{}")
        for index in 0..<20 {
            let label: Comment = "seed \(seed) case \(index)"
            let identifier =
                "&"
                + String(
                    (0..<Int.random(in: 1...18, using: &random)).map { _ in
                        alphabet[Int.random(in: alphabet.indices, using: &random)]
                    })
            let metadata = ["id": identifier, "title": "Fixture", "webpage_url": page.absoluteString]
            try JSONEncoder().encode(metadata).write(to: fixture.root.appending(path: "metadata"))
            let analysis = try await downloader.analyze(urls: [page])
            let source = try #require(analysis.sources.first, label)
            let request = MediaDownloadRequest(
                destination: fixture.destination, selections: [MediaDownloadSelection(source: source)])
            let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
            guard case .succeeded = outcome.outcomes.first else {
                Issue.record("seed \(seed) case \(index): \(outcome.outcomes)")
                return
            }
            let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
                .components(separatedBy: "\n")
            let flag = try #require(arguments.firstIndex(of: "--match-filters"), label)
            let filter = try #require(arguments.dropFirst(flag + 1).first, label)
            let terms = filter.components(separatedBy: "&").map { $0.trimmingCharacters(in: .whitespaces) }
            let prefix = "id ~= '"
            try #require(terms.count == 5 && terms[1].hasPrefix(prefix) && terms[1].hasSuffix("'"), label)
            let pattern = String(terms[1].dropFirst(prefix.count).dropLast())
            var escaped = false
            for character in pattern {
                if character == "'" { #expect(escaped, label) }
                escaped = character == "\\" && !escaped
            }
            let expression = try NSRegularExpression(pattern: pattern)
            let range = NSRange(identifier.startIndex..., in: identifier)
            #expect(expression.firstMatch(in: identifier, range: range)?.range == range, label)
            for other in [identifier + "!", "!" + identifier, String(identifier.dropFirst())] {
                #expect(expression.firstMatch(in: other, range: NSRange(other.startIndex..., in: other)) == nil, label)
            }
        }
    }

    @Test func tikTokTransferSkipsOnlyTheMatchingShortLinkRedirect() async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let link = try #require(URL(string: "https://vt.tiktok.com/abc/"))
        let page = "https://www.tiktok.com/@creator/video/123?share=1"
        let metadata = #"{"id":"123","title":"Post","webpage_url":"\#(page)"}"#
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let source = try #require(try await downloader.analyze(urls: [link]).sources.first)
        #expect(source.requestedPage == link)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [.init(source: source, format: .mp4)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("TikTok download failed: \(outcome.outcomes)")
            return
        }
        let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
        #expect(arguments.hasSuffix("--\n" + page + "\n"))
        #expect(arguments.contains("macease-page\n" + page + "\n"))
        for other in ["https://www.tiktok.com/@creator/video/456", "https://example.org/@creator/video/123"] {
            try Data(metadata.replacingOccurrences(of: page, with: other).utf8)
                .write(to: fixture.root.appending(path: "metadata"))
            let changed = try #require(try await downloader.analyze(urls: [link]).sources.first)
            #expect(changed.resolverPage == link)
        }
    }

    @Test func embeddedSourceIsFetchedAgainFromTheSubmittedPage() async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let metadata = #"{"id":"clip","title":"Clip","webpage_url":"https://player.example.net/embed/clip"}"#
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let landing = try #require(URL(string: "https://example.com/article"))
        let source = try #require(try await downloader.analyze(urls: [landing]).sources.first)
        #expect(source.id == "https://player.example.net/embed/clip#clip")
        let request = MediaDownloadRequest(
            destination: fixture.destination,
            selections: [MediaDownloadSelection(source: source, subtitle: nil)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("Embedded download failed: \(outcome.outcomes)")
            return
        }
        let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
        #expect(arguments.hasSuffix("--\nhttps://example.com/article\n"))
        #expect(source.requestedPage == landing)
    }

    @Test func playlistWithAnUnavailableChildKeepsItsOtherEntries() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        try Data().write(to: fixture.root.appending(path: "partial"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/playlist"))
        let pageField = #""webpage_url":"https://example.com/playlist""#
        let listing =
            #"{"_type":"playlist","entries":[null,{"id":"v2","title":"V","playlist_index":2,\#(pageField)},"#
            + #"{"id":"v3","title":"V","playlist_index":3,\#(pageField)}],\#(pageField)}"#
        try Data(listing.utf8).write(to: fixture.root.appending(path: "metadata"))
        let analysis = try await downloader.analyze(urls: [page])
        #expect(analysis.failures.isEmpty)
        #expect(analysis.sources.map(\.playlistIndex) == [2, 3])
        let single = #"{"id":"v","title":"V",\#(pageField)}"#
        try Data(single.utf8).write(to: fixture.root.appending(path: "metadata"))
        #expect(try await downloader.analyze(urls: [page]).sources.isEmpty)
        try Data(#"{"entries":[null,"#.utf8).write(to: fixture.root.appending(path: "metadata"))
        #expect(try await downloader.analyze(urls: [page]).failures.count == 1)
    }

    /// Failed runs keep only whole playlists.
    @Test(arguments: [
        (#""_type":"playlist","playlist_count":1,"entries":[null]"#, false),
        (#""_type":"playlist","playlist_count":3,"entries":[null,\#(child(2)),\#(child(3))]"#, true),
        (#""_type":"playlist","entries":[null,\#(child(2))]"#, true),
        (#""_type":"playlist","playlist_count":3,"entries":[null,\#(child(2))]"#, false),
        (#""playlist_count":2,"entries":[null,\#(child(2))]"#, false),
        (#""_type":"video","entries":[null,\#(child(2))]"#, false),
    ])
    func failedRunKeepsOnlyCompletePlaylists(fields: String, kept: Bool) async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        try Data().write(to: fixture.root.appending(path: "partial"))
        let listing = "{" + fields + #","webpage_url":"https://example.com/playlist"}"#
        try Data(listing.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let analysis = try await downloader.analyze(urls: [try #require(URL(string: "https://example.com/playlist"))])
        #expect(analysis.sources.isEmpty != kept)
        #expect(analysis.failures.map(\.message) == (kept ? [] : ["Media tool failed (exit 1)"]))
    }

    private static func child(_ index: Int) -> String {
        #"{"id":"v\#(index)","title":"V","playlist_index":\#(index),"webpage_url":"https://example.com/playlist"}"#
    }

    /// A lone eligible child keeps its index.
    @Test func aliasOfASharedPageKeepsTheSubmittedListAndPosition() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let alias = try #require(URL(string: "https://example.com/s/alias"))
        let pageField = #""webpage_url":"https://example.com/post""#
        let listing =
            #"{"entries":[{"id":"l1","title":"L","is_live":true,\#(pageField)},"#
            + #"{"id":"v2","title":"V","playlist_index":2,\#(pageField)}],\#(pageField)}"#
        try Data(listing.utf8).write(to: fixture.root.appending(path: "metadata"))
        let source = try #require(try await downloader.analyze(urls: [alias]).sources.first)
        #expect(source.playlistIndex == 2)
        #expect(source.requestedPage == alias)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [MediaDownloadSelection(source: source)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("Shared-page entry failed: \(outcome.outcomes)")
            return
        }
        let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
        #expect(arguments.contains("--playlist-items\n2\n"))
        #expect(arguments.hasSuffix("--\nhttps://example.com/s/alias\n"))
    }

    /// Generated orders keep exactly eligible entries.
    @Test func ineligibleSiblingsNeverHideEligibleEntries() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/playlist"))
        let seed: UInt64 = 0x51B1_1265
        var random = SeededRandom(seed: seed)
        let pageField = #""webpage_url":"https://example.com/playlist""#
        let kinds: [(json: (Int) -> String, eligible: Bool)] = [
            ({ #"{"id":"v\#($0)","title":"V",\#(pageField)}"# }, true),
            ({ _ in "null" }, false),
            ({ #"{"id":"u\#($0)","title":"U","live_status":"is_upcoming",\#(pageField)}"# }, false),
            ({ #"{"id":"l\#($0)","title":"L","is_live":true,\#(pageField)}"# }, false),
            ({ #"{"id":"d\#($0)","title":"D",\#(pageField),"formats":[{"height":720,"has_drm":true}]}"# }, false),
            ({ #"{"id":"m\#($0)",\#(pageField)}"# }, false),
        ]
        for _ in 0..<24 {
            let chosen = (0..<Int(1 + random.next() % 6)).map { _ in Int(random.next() % UInt64(kinds.count)) }
            let entries = chosen.enumerated().map { kinds[$0.element].json($0.offset + 1) }
            let metadata = #"{"entries":["# + entries.joined(separator: ",") + "]," + pageField + "}"
            try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
            let analysis = try await downloader.analyze(urls: [page])
            let expected = chosen.enumerated().filter { kinds[$0.element].eligible }.map { $0.offset + 1 }
            #expect(analysis.sources.map(\.playlistIndex) == expected.map(Optional.some), "seed \(seed): \(metadata)")
            #expect(analysis.sources.map(\.title).allSatisfy { $0 == "V" }, "seed \(seed): \(metadata)")
            #expect(analysis.failures.count == (expected.isEmpty ? 1 : 0), "seed \(seed): \(metadata)")
        }
    }

    @Test func selectionLimitIsExplicitAndUnknownTotalsAreProbed() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
        #expect(arguments.contains("--playlist-end\n513\n"))
        let selections = Array(repeating: MediaDownloadSelection(source: source), count: 513)
        #expect(throws: EngineError.invalidInput(.malformed(MediaDownloader.selectionLimitMessage))) {
            try downloader.makeBatch(MediaDownloadRequest(destination: fixture.destination, selections: selections))
        }
        _ = try downloader.makeBatch(
            MediaDownloadRequest(destination: fixture.destination, selections: Array(selections.prefix(512))))
    }

    @Test func offersOnlySubtitleLanguagesWithASavableTrack() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let metadata = """
            {"id":"s","title":"S","webpage_url":"https://example.com/video",
             "subtitles":{"en":[{"ext":"vtt"}],"fr":[],"de":[{"ext":"json3"}],"es":[{"ext":"ttml"},{"ext":"srt"}]},
             "automatic_captions":{"ja":[{"ext":"vtt"}],"ko":[{"ext":"srv3"}],"en":[{"ext":"srt"}]}}
            """
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
        #expect(
            source.subtitles == [
                MediaSubtitle(language: "en", automatic: false), MediaSubtitle(language: "en", automatic: true),
                MediaSubtitle(language: "es", automatic: false), MediaSubtitle(language: "ja", automatic: true),
            ])
    }

    /// Distracting warnings never decide the reason.
    @Test func failureReasonComesFromTheTerminalLine() {
        let seed: UInt64 = 0x7E2A_1A57
        var random = SeededRandom(seed: seed)
        let terminals = [
            (
                "ERROR: [site] abc: Unable to download webpage: HTTP Error 429: Too Many Requests",
                "The website limited requests (HTTP 429). Wait a while, then retry."
            ),
            ("ERROR: [site] abc: HTTP Error 403: Forbidden", "The website refused the request or applied a rate limit"),
            ("ERROR: Unsupported URL: https://example.com/429", "This website or URL is unsupported"),
            (
                "ERROR: [site] 403429: Private video. Sign in if you've been granted access",
                "This media requires login; only public media is supported"
            ),
            (
                "ERROR: [site] v403: Requested format is not available",
                "The selected format or resolution is unavailable"
            ),
            ("ERROR: [site] v429: Video unavailable", "Media tool failed (exit 1)"),
            (
                "ERROR: [site] g1: This video is not available from your location due to geo restriction",
                MediaToolProcess.regionMessage
            ),
            (
                "ERROR: [site] g2: The uploader has not made this video available in your country",
                MediaToolProcess.regionMessage
            ),
        ]
        let distractors = [
            "WARNING: [site] id 429abc: falling back", "[download] 403 fragments of 1000", "WARNING: title says login",
            "WARNING: unsupported url in description", "[info] request timed out once; retrying",
            "WARNING: Requested format list incomplete",
        ]
        for _ in 0..<200 {
            let (terminal, expected) = terminals[Int(random.next() % UInt64(terminals.count))]
            let prefix = (0..<Int(random.next() % 40)).map { _ in distractors[Int(random.next() % 6)] }
            let text = (prefix + [terminal, ""]).joined(separator: "\n")
            #expect(
                MediaToolProcess.classifyExitFailure(diagnostics: text, status: 1)
                    == .exited(status: 1, reason: expected),
                "seed \(seed): \(text)")
        }
    }

    /// The pinned yt-dlp ends with VPN advice.
    @Test func regionRestrictionSurvivesThePinnedToolsAdvice() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let options = Array(MediaDownloader.toolArguments(tools).drop { $0 != "--ignore-config" })
        let script = """
            import sys, yt_dlp
            from yt_dlp.extractor.common import InfoExtractor
            class RegionIE(InfoExtractor):
                _VALID_URL = r'https://region\\.invalid/(?P<id>\\w+)'
                def _real_extract(self, url):
                    self.raise_geo_restricted(countries=['US', 'JP'])
            with yt_dlp.YoutubeDL(yt_dlp.parse_options(sys.argv[1:]).ydl_opts) as ydl:
                ydl.add_info_extractor(RegionIE())
                ydl.extract_info('https://region.invalid/v', ie_key='Region', download=False)
            sys.exit(ydl._download_retcode)
            """
        await #expect(throws: EngineError.decodeFailed(MediaToolProcess.regionMessage)) {
            _ = try await MediaToolProcess().run(
                executable: tools.python, arguments: ["-I", "-B", "-c", script] + options, directory: folder,
                tools: tools)
        }
    }

    @Test func terminalCauseSurvivesALongWarningPrefix() async throws {
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try DownloadFixture(root: folder)
        let noisy = folder.appending(path: "noisy")
        let script = """
            #!/bin/sh
            i=0
            while [ $i -lt 2000 ]; do echo "WARNING: [site] fragment $i retried after a slow response" >&2; i=$((i + 1)); done
            echo "ERROR: [site] abc: HTTP Error 429: Too Many Requests" >&2
            exit 1
            """
        try Data(script.utf8).write(to: noisy)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: noisy.path)
        await #expect(throws: EngineError.decodeFailed(MediaToolProcess.rateLimitMessage)) {
            _ = try await MediaToolProcess().run(
                executable: noisy, arguments: [], directory: folder, tools: fixture.tools)
        }
    }

    @Test(arguments: [
        ("Generic", "https://cdn.example.com/download?token=secret#t=1", "https://cdn.example.com/download"),
        ("Youtube", "https://www.youtube.com/watch?v=abc#t=1", "https://www.youtube.com/watch?v=abc#t=1"),
    ])
    func provenanceKeepsQueriesOnlyOnRecognisedPages(extractor: String, page: String, recorded: String)
        async throws
    {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let metadata = #"{"id":"s","title":"S","webpage_url":"\#(page)","extractor_key":"\#(extractor)"}"#
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let submitted = try #require(URL(string: page))
        let source = try #require(try await downloader.analyze(urls: [submitted]).sources.first)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [MediaDownloadSelection(source: source)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
            Issue.record("Download failed: \(outcome.outcomes)")
            return
        }
        let attribute = try FinderAttributes.extendedAttribute("com.apple.metadata:kMDItemWhereFroms", of: output)
        let links = try PropertyListSerialization.propertyList(from: try #require(attribute), format: nil) as? [String]
        #expect(links == [recorded])
    }

    /// Direct files drop signatures; pages stay.
    @Test func provenanceDropsSignedQueriesFromDirectFilesOnly() throws {
        let seed: UInt64 = 0x9B0F_ACE5
        var random = SeededRandom(seed: seed)
        let files = ["mp4", "M4A", "jpg", "webm", "m3u8"]
        let pages = ["", "watch", "video/123", "p/abc.html", "embed/x.php"]
        for _ in 0..<300 {
            let isFile = random.next() % 2 == 0
            let path =
                isFile
                ? "/media/v\(random.next() % 100).\(files[Int(random.next() % 5)])"
                : "/\(pages[Int(random.next() % 5)])"
            let query = ["", "?v=abc", "?X-Amz-Signature=secret&Expires=1", "?a=1&a=2"][Int(random.next() % 4)]
            let fragment = ["", "#t=10", "#token=secret"][Int(random.next() % 3)]
            let page = try #require(URL(string: "https://cdn.example.com" + path + query + fragment))
            let durable = try FileOrigin.durable(page, isPage: true)
            #expect(try FileOrigin.durable(durable, isPage: true) == durable, "seed \(seed): \(page)")
            let unrecognised = try FileOrigin.durable(page, isPage: false)
            #expect(unrecognised.absoluteString == "https://cdn.example.com" + path, "seed \(seed): \(page)")
            if isFile {
                #expect(durable.absoluteString == "https://cdn.example.com" + path, "seed \(seed): \(page)")
            } else {
                #expect(durable == page, "seed \(seed): \(page)")
            }
        }
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "clip.mp4")
        try Data().write(to: file)
        let signed = try #require(URL(string: "https://cdn.example.com/clip.mp4?Signature=secret"))
        try FileOrigin.record(signed, isPage: true, onStagedFile: file)
        let size = getxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", nil, 0, 0, 0)
        var stored = Data(count: max(size, 0))
        _ = stored.withUnsafeMutableBytes {
            getxattr(file.path, "com.apple.metadata:kMDItemWhereFroms", $0.baseAddress, size, 0, 0)
        }
        let origins = try PropertyListSerialization.propertyList(from: stored, format: nil) as? [String]
        #expect(origins == ["https://cdn.example.com/clip.mp4"])
    }

    @Test func escapesFilterDelimitersInMediaIdentity() async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let metadata = #"{"id":"a&b","title":"Fixture","webpage_url":"https://example.com/video"}"#
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let analysis = try await downloader.analyze(urls: [page])
        let source = try #require(analysis.sources.first)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [MediaDownloadSelection(source: source)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded = outcome.outcomes.first else {
            Issue.record("Punctuation identity download failed: \(outcome.outcomes)")
            return
        }
        let arguments = try String(contentsOf: fixture.root.appending(path: "arguments"), encoding: .utf8)
        #expect(arguments.contains("!is_live & id ~= '^a\\x26b$'"))
    }

    @Test func retriesOnlyFailuresAndResolvesMetadataAgain() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let analysis = try await downloader.analyze(urls: [page])
        let source = try #require(analysis.sources.first)
        let selection = MediaDownloadSelection(source: source)
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: Array(repeating: selection, count: 4))
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(
            Batch(
                operation: .folderDownloadMedia,
                items: [
                    WorkItem(inputs: []) { _ in .text("done", .clipboard) },
                    WorkItem(inputs: []) { _ in throw EngineError.decodeFailed("network") },
                    WorkItem(inputs: []) { _ in throw EngineError.cancelled },
                    WorkItem(inputs: []) { _ in throw EngineError.invalidInput(.unpreservedStreams([.audio])) },
                ]), settings: Settings()
        ) { _ in }
        let retry = try #require(request.retryingFailed(outcome))
        #expect(retry.selections.count == 1)
        try Data("changed".utf8).write(to: fixture.root.appending(path: "changed"))
        let retried = await engine.run(try downloader.makeBatch(retry), settings: Settings()) { _ in }
        #expect(retried.outcomes == [.failed(.decodeFailed("The selected media is no longer available"))])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func matchingExtractorIDOnAnotherPageCannotCommit() async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let analysis = try await downloader.analyze(urls: [page])
        let selected = try #require(analysis.sources.first)
        let changed = #"{"id":"fixture","title":"Other page","webpage_url":"https://example.com/elsewhere"}"#
        try Data(changed.utf8).write(to: fixture.root.appending(path: "metadata"))
        let request = MediaDownloadRequest(destination: fixture.destination, selections: [.init(source: selected)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        #expect(outcome.outcomes == [.failed(.decodeFailed("The selected media is no longer available"))])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test(arguments: [
        #"{"id":"fixture","title":"Fixture"}"#, #"{"id":"fixture","title":"Fixture","webpage_url":null}"#,
    ])
    func receiptWithoutItsOwnPageCannotCommit(metadata: String) async throws {
        let fixture = try DownloadFixture(root: TestVolume.makeFolder())
        defer { fixture.remove() }
        try Data(metadata.utf8).write(to: fixture.root.appending(path: "metadata"))
        let downloader = try MediaDownloader(tools: fixture.tools)
        let analysis = try await downloader.analyze(urls: [try #require(URL(string: "https://example.com/video"))])
        let selected = try #require(analysis.sources.first)
        let request = MediaDownloadRequest(destination: fixture.destination, selections: [.init(source: selected)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        #expect(outcome.outcomes == [.failed(.decodeFailed("The selected media is no longer available"))])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func rejectsSymlinkOutputBeforeCommit() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let downloader = try MediaDownloader(tools: fixture.tools)
        let page = try #require(URL(string: "https://example.com/video"))
        let analysis = try await downloader.analyze(urls: [page])
        let source = try #require(analysis.sources.first)
        try Data().write(to: fixture.root.appending(path: "symlink"))
        let request = MediaDownloadRequest(
            destination: fixture.destination, selections: [MediaDownloadSelection(source: source)])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        #expect(outcome.outcomes == [.failed(.decodeFailed("Download output is unsafe or incomplete"))])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)
    }

    @Test func cancellationStopsChildProcessesBeforeReturning() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let sentinel = fixture.root.appending(path: "orphan")
        let gate = fixture.root.appending(path: "gate")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let sentinelLiteral = String(decoding: try encoder.encode(sentinel.path), as: UTF8.self)
        let gateLiteral = String(decoding: try encoder.encode(gate.path), as: UTF8.self)
        let childScript =
            "import os,time\nwhile not os.path.exists(" + gateLiteral + "):time.sleep(0.01)\nopen(" + sentinelLiteral
            + ",'w').write('orphan')"
        let childLiteral = String(decoding: try encoder.encode(childScript), as: UTF8.self)
        let script =
            "import subprocess,time;subprocess.Popen(['/usr/bin/python3','-I','-B','-c'," + childLiteral
            + "]);print('READY',flush=True);time.sleep(30)"
        let ready = AsyncStream<Void>.makeStream()
        let running = Task {
            defer { ready.continuation.finish() }
            return try await MediaToolProcess().run(
                executable: URL(filePath: "/usr/bin/python3"), arguments: ["-I", "-B", "-c", script],
                directory: fixture.root, tools: fixture.tools
            ) { line in
                if line == "READY" { ready.continuation.yield(()) }
            }
        }
        var started = false
        for await _ in ready.stream {
            started = true
            break
        }
        #expect(started)
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        try Data().write(to: gate)
        try await Task.sleep(for: .seconds(1))
        #expect(!FileManager.default.fileExists(atPath: sentinel.path))
    }

    @Test func transfersOverlapBoundedPostprocessing() async throws {
        let engine = try JobEngine(supportDirectory: TestVolume.makeFolder(), concurrency: 1)
        let counts = Mutex((started: 0, active: 0, peak: 0))
        let work = (0..<6).map { _ in
            WorkItem(inputs: [], lane: .download) { context in
                counts.withLock { $0.started += 1 }
                try await context.beginDownloadProcessing()
                counts.withLock {
                    $0.active += 1
                    $0.peak = max($0.peak, $0.active)
                }
                defer { counts.withLock { $0.active -= 1 } }
                let deadline = ContinuousClock.now + .seconds(5)
                while counts.withLock({ $0.started < 4 || $0.peak < 2 }) {
                    try #require(ContinuousClock.now < deadline)
                    try await Task.sleep(for: .milliseconds(5))
                }
                return .text("done", .clipboard)
            }
        }
        let result = await engine.run(Batch(operation: .folderDownloadMedia, items: work), settings: Settings()) { _ in
        }
        #expect(result.outcomes.allSatisfy { if case .succeeded = $0 { true } else { false } })
        #expect(counts.withLock { $0.peak } == 2)
    }

    @Test func downloadsUseAtMostTwoConcurrentSlots() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let occupancy = Mutex((active: 0, maximum: 0))
        let work = (0..<6).map { _ in
            WorkItem(inputs: [], lane: .download) { _ in
                occupancy.withLock {
                    $0.active += 1
                    $0.maximum = max($0.maximum, $0.active)
                }
                try await Task.sleep(for: .milliseconds(30))
                occupancy.withLock { $0.active -= 1 }
                return .text("done", .clipboard)
            }
        }
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 8)
        let outcome = await engine.run(Batch(operation: .folderDownloadMedia, items: work), settings: Settings()) { _ in
        }
        #expect(outcome.outcomes.count == 6)
        #expect(occupancy.withLock { $0.maximum } == 2)
    }

    @Test(arguments: [
        ("vtt", "WEBVTT\n\n00:00:01.000 --> 00:00:02.000 align:start position:0%\n<c>Caption</c>\n", true),
        ("srt", "1\n00:00:01,000 --> 00:00:02,000\nCaption\n", true),
        ("vtt", "WEBVTT\n\n00:00:02.000 --> 00:00:01.000\nBackwards\n", false),
        ("srt", "1\n00:00:01,000 --> 00:00:02,000\n", false),
    ])
    func validatesSubtitleTiming(format: String, text: String, valid: Bool) throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let subtitle = fixture.root.appending(path: "captions." + format)
        try Data(text.utf8).write(to: subtitle)
        if valid {
            try DownloadSubtitles.validate(subtitle)
        } else {
            #expect(throws: EngineError.self) { try DownloadSubtitles.validate(subtitle) }
        }
    }

    @Test(arguments: [
        ("\n00:00:01.000 --> 00:00:02.000\nCaption\n", true),
        ("", false),
        ("00:00:01.000 --> 00:00:02.000\nCaption\n", false),
    ])
    func validatesLongVTTHeaders(suffix: String, valid: Bool) throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let subtitle = fixture.root.appending(path: "captions.vtt")
        let text = "WEBVTT\n" + String(repeating: "Metadata\n", count: 32_768) + suffix
        try Data(text.utf8).write(to: subtitle)
        if valid {
            try DownloadSubtitles.validate(subtitle)
        } else {
            #expect(throws: EngineError.self) { try DownloadSubtitles.validate(subtitle) }
        }
    }

    @Test func phaseSnapshotsResetMeasurementsAndPreserveOrdering() async throws {
        let fixture = try DownloadFixture()
        defer { fixture.remove() }
        let snapshots = Mutex<[BatchProgress]>([])
        let batch = Batch(
            operation: .folderDownloadMedia,
            items: [
                WorkItem(inputs: []) { context in
                    context.phase(.encoding)
                    context.progress(0.8)
                    context.phase(.searching)
                    context.progress(0.9)
                    context.phase(.encoding)
                    context.progress(0.2)
                    return .text("done", .clipboard)
                }
            ])
        let engine = try JobEngine(supportDirectory: fixture.root.appending(path: "support"), concurrency: 1)
        _ = await engine.run(batch, settings: Settings()) { snapshot in snapshots.withLock { $0.append(snapshot) } }
        let observed = snapshots.withLock { $0 }
        #expect(zip(observed, observed.dropFirst()).allSatisfy { $0.sequence < $1.sequence })
        #expect(observed.filter { $0.itemPhases == [.searching] }.allSatisfy { $0.currentFileFraction == nil })
        #expect(observed.contains { $0.currentFileFraction == 0.2 && $0.completedItems == 0 && $0.fraction == 0 })
        #expect(observed.last?.completedItems == 1)
        #expect(observed.last?.fraction == 1)
    }
}

private struct DownloadFixture {
    let root: URL
    let destination: URL
    let tools: MediaDownloadTools

    init(root: URL? = nil) throws {
        self.root = try root ?? TestTemporaryFolders.makeFolder()
        destination = self.root.appending(path: "destination", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let bin = self.root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let metadata =
            #"{"id":"fixture","title":"Fixture","webpage_url":"https://example.com/video","duration":10,"formats":[{"height":1080,"ext":"mp4"},{"height":720,"ext":"webm"}],"subtitles":{"en":[{"ext":"vtt"}]},"automatic_captions":{"ja":[{"ext":"vtt"}]}}"#
        try Data(metadata.utf8).write(to: self.root.appending(path: "metadata"))
        let launcher = """
            #!/bin/sh
            fixture='\(self.root.path)'
            case "$*" in
              *example.com/fail*) printf '%s\\n' "$@" > "$fixture/failure-arguments";;
              *) printf '%s\\n' "$@" > "$fixture/arguments";;
            esac
            echo call >> "$fixture/calls"
            case "$*" in
              *example.com/fail*) printf 'HTTP 403 https://private.example/?secret=private' >&2; exit 1;;
              *--skip-download*)
                if [ -f "$fixture/changed" ]; then printf '{"id":"different","title":"Changed"}'; else cat "$fixture/metadata"; fi
                if [ -f "$fixture/partial" ]; then echo "ERROR: [site] gone: Video unavailable" >&2; exit 1; fi
                exit 0;;
            esac
            if [ -f "$fixture/changed" ]; then exit 0; fi
            case "$*" in
              *--playlist-items*)
                while [ "$1" != "--playlist-items" ]; do shift; done
                /usr/bin/plutil -extract "entries.$(($2 - 1))" json -o selected.json "$fixture/metadata" || exit 1;;
              *) cp "$fixture/metadata" selected.json || exit 1;;
            esac
            if [ -f "$fixture/symlink" ]; then ln -s /etc/hosts download.mp4; else printf fixture-media > download.mp4; fi
            case "$*" in
              *--write-subs*) printf 'WEBVTT\\n\\n00:00:01.000 --> 00:00:02.000\\nCaption\\n' > download.en.vtt;;
            esac
            printf 'MACEASE:fixture:5:10\\n' >&2
            """
        try Self.executable(launcher, at: bin.appending(path: "python3"))
        try Self.executable(
            "#!/bin/sh\nprintf '%s' '{\"streams\":[{\"codec_type\":\"video\",\"codec_name\":\"h264\",\"nb_read_packets\":\"3\"},{\"codec_type\":\"audio\",\"codec_name\":\"aac\",\"nb_read_packets\":\"3\"}]}'\n",
            at: bin.appending(path: "ffprobe"))
        let converter = """
            #!/bin/sh
            case "$*" in *"-f null -") exit 0;; esac
            printf '%s\\n' "$@" > '\(self.root.path)/conversion-arguments'
            for argument in "$@"; do output="$argument"; done
            cp download.mp4 "$output"
            """
        try Self.executable(converter, at: bin.appending(path: "ffmpeg"))
        try Self.executable("#!/bin/sh\nexit 0\n", at: bin.appending(path: "qjs"))
        tools = try MediaDownloadTools(directory: bin)
    }

    private static func executable(_ content: String, at url: URL) throws {
        try Data(content.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    func remove() { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }
}
