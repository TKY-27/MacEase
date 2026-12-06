import Foundation
import Testing

@testable import Engine

/// Pinned tools, run offline.
@Suite struct MediaDownloadPolicyTests {
    static func pinnedTools() throws -> MediaDownloadTools {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try MediaDownloadTools(directory: root.appending(path: "Vendor/build/media-tools/bin"))
    }

    static func python(
        _ code: String, _ arguments: [String] = [], input: Data = Data(), tools: MediaDownloadTools
    ) async throws -> String {
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try input.write(to: folder.appending(path: "input.json"))
        let result = try await MediaToolProcess().run(
            executable: tools.python, arguments: ["-I", "-B", "-c", code] + arguments, directory: folder,
            tools: tools)
        return String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func pinnedYTDLPNeverFakesAGeographicOrigin() async throws {
        let tools = try Self.pinnedTools()
        let options = Array(MediaDownloader.toolArguments(tools).drop { $0 != "--ignore-config" })
        let parsed = try await Self.python(
            "import sys, yt_dlp; print(yt_dlp.parse_options(sys.argv[1:]).ydl_opts['geo_bypass'])", options,
            tools: tools)
        #expect(parsed == "False")
    }

    /// One generated format, as yt-dlp metadata.
    private struct GeneratedFormat: Encodable {
        let formatID: String
        let url: String
        let ext: String
        let height: Int?
        let vcodec: String
        let acodec: String
        enum CodingKeys: String, CodingKey {
            case formatID = "format_id", url, ext, height, vcodec, acodec
        }
    }

    private struct SelectorCase: Encodable {
        let selector: String
        let formats: [GeneratedFormat]
        let requestedHeight: Int?

        /// Tallest reachable rendition, keeping audio when possible.
        var expected: (height: Int, audio: Bool) {
            let videos = formats.filter {
                $0.vcodec != "none" && (requestedHeight == nil || $0.height == requestedHeight)
            }
            let muxed = videos.filter { $0.acodec != "none" }
            let tallest = { (candidates: [GeneratedFormat]) in candidates.compactMap(\.height).max() ?? 0 }
            if !videos.isEmpty, formats.contains(where: { $0.vcodec == "none" }) { return (tallest(videos), true) }
            if !muxed.isEmpty { return (tallest(muxed), true) }
            return (tallest(videos), videos.isEmpty && formats.contains { $0.acodec != "none" })
        }

        enum CodingKeys: String, CodingKey { case selector, formats }
    }

    private static let selectorHarness = """
        import json, sys, yt_dlp
        for number, case in enumerate(json.load(open(sys.argv[1]))):
            parameters = {'quiet': True, 'no_warnings': True, 'simulate': True, 'check_formats': False,
                          'format': case['selector']}
            with yt_dlp.YoutubeDL(parameters) as ydl:
                info = {'id': str(number), 'title': 't', 'extractor': 'generic', 'extractor_key': 'Generic',
                        'webpage_url': 'https://media.invalid/' + str(number), 'formats': case['formats']}
                try:
                    result = ydl.process_ie_result(info, download=False)
                    print(json.dumps([f['format_id'] for f in result.get('requested_formats') or [result]]))
                except Exception as error:
                    print(json.dumps([]))
        """

    @Test func pinnedSelectorNeverPicksALowerReachableResolution() async throws {
        let tools = try Self.pinnedTools()
        let seed: UInt64 = 0x5E1E_C7ED
        var random = SeededRandom(seed: seed)
        let heights = [144, 360, 720, 1_080, 2_160]
        var cases: [SelectorCase] = []
        for number in 0..<300 {
            let formats = (0..<Int(1 + random.next() % 6)).map { index in
                let kind = random.next() % 3
                return GeneratedFormat(
                    formatID: "f\(index)", url: "https://media.invalid/\(number)/\(index)",
                    ext: random.next() % 2 == 0 ? "mp4" : "webm",
                    height: kind == 2 ? nil : heights[Int(random.next() % UInt64(heights.count))],
                    vcodec: kind == 2 ? "none" : "avc1", acodec: kind == 1 ? "none" : "mp4a")
            }
            cases.append(
                SelectorCase(
                    selector: MediaDownloader.formatSelector(
                        MediaDownloadSelection(source: Self.source, format: .source)),
                    formats: formats, requestedHeight: nil))
            let offered = formats.compactMap(\.height)
            guard !offered.isEmpty else { continue }
            let height = offered[Int(random.next() % UInt64(offered.count))]
            cases.append(
                SelectorCase(
                    selector: MediaDownloader.formatSelector(
                        MediaDownloadSelection(source: Self.source, format: .mp4, resolution: height)),
                    formats: formats, requestedHeight: height))
        }
        let output = try await Self.python(
            Self.selectorHarness, ["input.json"], input: try JSONEncoder().encode(cases), tools: tools)
        let selections = try output.split(separator: "\n").map {
            try JSONDecoder().decode([String].self, from: Data($0.utf8))
        }
        try #require(selections.count == cases.count, "seed \(seed)")
        for (generated, chosen) in zip(cases, selections) {
            let picked = generated.formats.filter { chosen.contains($0.formatID) }
            let height = picked.filter { $0.vcodec != "none" }.compactMap(\.height).max() ?? 0
            let audio = picked.contains { $0.acodec != "none" }
            #expect(
                height == generated.expected.height && audio == generated.expected.audio,
                "seed \(seed): \(generated.selector) chose \(chosen) from \(generated.formats.map(\.formatID))")
        }
    }

    @Test func pinnedSelectorPrefersMuxed1080OverSplit360() async throws {
        let formats = [
            GeneratedFormat(
                formatID: "muxed1080", url: "https://media.invalid/1", ext: "mp4", height: 1_080, vcodec: "avc1",
                acodec: "mp4a"),
            GeneratedFormat(
                formatID: "video360", url: "https://media.invalid/2", ext: "mp4", height: 360, vcodec: "avc1",
                acodec: "none"),
            GeneratedFormat(
                formatID: "audio", url: "https://media.invalid/3", ext: "m4a", height: nil, vcodec: "none",
                acodec: "mp4a"),
        ]
        let selector = MediaDownloader.formatSelector(MediaDownloadSelection(source: Self.source))
        let output = try await Self.python(
            Self.selectorHarness, ["input.json"],
            input: try JSONEncoder().encode([SelectorCase(selector: selector, formats: formats, requestedHeight: nil)]),
            tools: try Self.pinnedTools())
        #expect(output == #"["muxed1080"]"#)
    }

    /// Concat list posing as media.
    private static func referenceFixture(tools: MediaDownloadTools) async throws -> (folder: URL, reference: URL) {
        let folder = try TestVolume.makeFolder()
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc=d=1:s=64x48", "-f", "lavfi", "-i", "sine=d=1",
                "-c:v", "mpeg4", "-c:a", "aac", folder.appending(path: "sibling.mkv").path,
            ], directory: folder, tools: tools)
        let reference = folder.appending(path: "download.mp4")
        try Data("ffconcat version 1.0\nfile sibling.mkv\n".utf8).write(to: reference)
        return (folder, reference)
    }

    @Test func downloadVerificationAndRepairRefuseExternalReferences() async throws {
        let tools = try Self.pinnedTools()
        let fixture = try await Self.referenceFixture(tools: tools)
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        try await MediaDownloader.verify(fixture.folder.appending(path: "sibling.mkv"), tools: tools)
        await #expect(throws: EngineError.self) { try await MediaDownloader.verify(fixture.reference, tools: tools) }
        await #expect(throws: EngineError.self) {
            _ = try await DownloadedMediaRepair.removeEmptyH264Tail(
                fixture.reference, videoIndex: 0, tools: tools, verify: { _ in })
        }
    }

    @Test func ytDLPPostprocessorsOpenOnlySelfContainedFiles() async throws {
        let tools = try Self.pinnedTools()
        let fixture = try await Self.referenceFixture(tools: tools)
        defer { try? FileManager.default.removeItem(at: fixture.folder) }
        let code =
            MediaInputPolicy.pythonHook + """
                import sys, yt_dlp
                from yt_dlp.postprocessor.ffmpeg import FFmpegPostProcessor
                processor = FFmpegPostProcessor(yt_dlp.YoutubeDL({'ffmpeg_location': sys.argv[1], 'quiet': True}))
                try:
                    processor.run_ffmpeg(sys.argv[3], sys.argv[3] + '.copy.mkv', ['-c', 'copy'])
                    merged = 'merged'
                except Exception:
                    merged = 'refused'
                print(processor.get_audio_codec(sys.argv[2]), processor.get_audio_codec(sys.argv[3]), merged)
                """
        let output = try await Self.python(
            code,
            [
                tools.directory.path, fixture.folder.appending(path: "sibling.mkv").path, fixture.reference.path,
            ], tools: tools)
        #expect(output == "aac None refused")
    }

    private static let source = MediaSource(
        id: "https://example.com/video#v", webpageURL: URL(filePath: "/"), title: "V", duration: nil,
        resolutions: [], subtitles: [], isPlaylistEntry: false)
}

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
