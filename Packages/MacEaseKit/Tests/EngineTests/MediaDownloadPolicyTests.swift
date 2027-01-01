import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import Engine

/// Pinned tools, run offline.
@Suite(TestTemporaryFolders()) struct MediaDownloadPolicyTests {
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

    @Test func nativeAnalysisRefusesBoundedClipsAndKeepsStandaloneMedia() async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try Self.wrappedTools(
            Self.pinnedTools(), in: folder,
            prefix: """
                from yt_dlp.extractor.generic import GenericIE
                from yt_dlp.extractor.youtube import YoutubeClipIE
                def extract(self, url):
                    result = {'id':'original', 'title':'Fixture','duration':100, 'url':'https://fixture.invalid/video.mp4', 'ext':'mp4'}
                    if url.endswith('/clip'):
                        clip = YoutubeClipIE()
                        clip._match_id = lambda url: 'clip'
                        node = {'loopCommand':{'startTimeMs':'29000','endTimeMs':'39700'}}
                        for key in reversed(('engagementPanels',None,'engagementPanelSectionListRenderer','content','clipSectionRenderer',
                                             'contents',None,'clipAttributionRenderer','onScrubExit','commandExecutorCommand','commands',None,
                                             'openPopupAction','popup','notificationActionRenderer','actionButton','buttonRenderer','command',
                                             'commandExecutorCommand','commands',None)):
                            node = [node] if key is None else {key:node}
                        node['currentVideoEndpoint'] = {'watchEndpoint':{'videoId':'abcdefghijk'}}
                        clip._extract_webpage = lambda *args: (None,node)
                        bounds = clip._real_extract(url)
                        result.update(section_start=bounds['section_start'],section_end=bounds['section_end'])
                    return result
                GenericIE._real_extract = extract
                """)
        let clip = try #require(URL(string: "https://fixture.invalid/clip"))
        let short = try #require(URL(string: "https://fixture.invalid/short"))
        let result = try await MediaDownloader(tools: tools).analyze(urls: [clip, short])
        #expect(result.sources.map(\.requestedPage) == [short])
        #expect(result.failures.map(\.url) == [clip])
        #expect(
            result.failures.first?.message
                == "Use the full video link and select the section to keep in MacEase.")
    }

    @Test func verbosePlaylistKeepsSelectionsWithinThePipeBudget() async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try Self.wrappedTools(
            Self.pinnedTools(), in: folder,
            prefix: """
                from yt_dlp import YoutubeDL
                from yt_dlp.extractor.generic import GenericIE
                def unexpected_download(self, entry):
                    raise AssertionError('Analysis must not simulate file output')
                YoutubeDL.process_info = unexpected_download
                def playlist(self, url):
                    delivery = 'https://cdn.invalid/' + 'x' * 1100
                    formats = [{'format_id':str(i), 'url':delivery + str(i), 'ext':'mp4','height':720,
                                'vcodec':'h264','acodec':'aac'} for i in range(180)]
                    captions = {'lang'+str(i):[{'url':delivery,'ext':'vtt'}] for i in range(120)}
                    return {'_type':'playlist','id':'list','title':'List','entries':[
                        {'id':str(i),'title':'Video '+str(i),'webpage_url':url+'/'+str(i),'formats':formats,
                         'subtitles':captions} for i in range(128)]}
                GenericIE._real_extract = playlist
                """)
        let page = try #require(URL(string: "https://fixture.invalid/list"))
        let result = try await MediaDownloader(tools: tools).analyze(urls: [page])
        try #require(result.sources.count == 128, "\(result.failures)")
        #expect(result.sources.allSatisfy { $0.subtitles.count == 120 && $0.resolutions == [720] })
    }

    @Test func subtitledTransfersValidateTheFreshExtractionBeforeFetchingMedia() async throws {
        let folder = try TestVolume.makeFolder()
        let movie = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources"))
        let calls = folder.appending(path: "calls")
        let tools = try Self.wrappedTools(
            Self.pinnedTools(), in: folder,
            prefix: """
                import shutil
                from yt_dlp import YoutubeDL
                from yt_dlp.extractor.generic import GenericIE
                def record(value):
                    with open('\(calls.path)', 'a') as log:
                        print(value, file=log)
                def extract(self, url):
                    key = url.rsplit('/', 1)[-1]
                    record(key)
                    track = dict(ext='vtt', data='WEBVTT\\n\\n00:00:00.000 --> 00:00:01.000\\nCaption\\n')
                    entry = dict(id=key, title=key, url='https://cdn.invalid/video.mp4', ext='mp4', height=96,
                                 subtitles={'en':[track]}, automatic_captions={'en':[dict(track)]})
                    if not self._downloader.params.get('simulate'):
                        if key == 'language': entry['subtitles'] = {'EN':[track]}
                        if key == 'format': track['ext'] = 'ttml'
                        if key in ('resolution', 'plain'): entry['height'] = 48
                        if key == 'clip': entry['section_end'] = 1
                        if key == 'redirect': entry['webpage_url'] = 'https://fixture.invalid/other/redirect'
                    return entry
                def fetch(self, name, entry, **kwargs):
                    record('fetch-' + entry['id'])
                    shutil.copyfile('\(movie.path)', name)
                    return True, True
                GenericIE._real_extract = extract
                YoutubeDL.dl = fetch
                """)
        let keys = ["valid", "language", "format", "resolution", "plain", "clip", "redirect"]
        let pages = try keys.map { try MediaDownloader.validateURL("https://fixture.invalid/" + $0) }
        let downloader = try MediaDownloader(tools: tools)
        let analysis = try await downloader.analyze(urls: pages)
        try #require(analysis.sources.map(\.requestedPage) == pages)
        let subtitle = MediaSubtitle(language: "en", automatic: false)
        let selections = analysis.sources.map {
            MediaDownloadSelection(source: $0, resolution: 96, subtitle: $0.title == "plain" ? nil : subtitle)
        }
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let request = MediaDownloadRequest(destination: folder, selections: selections)
        let result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        guard case .succeeded(let saved, _) = result.outcomes.first else {
            Issue.record("Subtitled transfer failed: \(result.outcomes)")
            return
        }
        #expect(saved.map(\.lastPathComponent) == ["valid.mp4", "valid.en.vtt"])
        #expect(
            Array(result.outcomes.dropFirst()) == [
                .failed(.decodeFailed("The selected subtitles are no longer available")),
                .failed(.decodeFailed("The selected subtitles are no longer available")),
                .failed(.decodeFailed("The selected resolution is no longer available")),
                .failed(.decodeFailed("The selected resolution is no longer available")),
                .failed(
                    .decodeFailed("Use the full video link and select the section to keep in MacEase.")),
                .failed(.decodeFailed("The selected media is no longer available")),
            ])
        let recorded = try String(contentsOf: calls, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(recorded.sorted() == (keys + keys + ["fetch-valid"]).sorted())
    }

    @Test func pinnedFragmentRetryRecoversAfterRateLimit() async throws {
        let tools = try Self.pinnedTools()
        let options = Array(MediaDownloader.toolArguments(tools).drop { $0 != "--ignore-config" })
        let result = try await Self.python(
            """
            import http.server, threading, sys, yt_dlp
            class Fragments(http.server.BaseHTTPRequestHandler):
                attempts = 0
                def do_GET(self):
                    if self.path == '/one.ts':
                        Fragments.attempts += 1
                        if Fragments.attempts == 1:
                            self.send_error(429)
                            return
                        body = b'fragment'
                    else:
                        body = b'#EXTM3U\\n#EXT-X-TARGETDURATION:1\\n#EXTINF:1,\\none.ts\\n#EXT-X-ENDLIST\\n'
                    self.send_response(200)
                    self.end_headers()
                    self.wfile.write(body)
                def log_message(self, *args): pass
            with http.server.HTTPServer(('127.0.0.1', 0), Fragments) as server:
                threading.Thread(target=server.serve_forever, daemon=True).start()
                params = yt_dlp.parse_options(sys.argv[1:]).ydl_opts
                assert not any(params.get(k) for k in ('sleep_interval_requests','sleep_interval','wait_for_video'))
                assert not any(f(1) for f in params['retry_sleep_functions'].values())
                params.update(outtmpl='result.ts', fixup='never', quiet=True, noprogress=True)
                url = f'http://127.0.0.1:{server.server_port}/list.m3u8'
                with yt_dlp.YoutubeDL(params) as ydl:
                    ydl.process_ie_result(dict(id='one', title='One', url=url, protocol='m3u8_native', ext='ts'))
                print(Fragments.attempts, open('result.ts','rb').read().decode())
            """, options, tools: tools)
        #expect(result.hasSuffix("2 fragment"))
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
        let vcodec: String?
        let acodec: String?
        var hasDRM: String? = nil
        var width: Int? = nil
        var preference: Int? = nil
        var quality: Int? = nil
        var transport: String? = nil
        var language: String? = nil
        enum CodingKeys: String, CodingKey {
            case formatID = "format_id", url, ext, height, vcodec, acodec, hasDRM = "has_drm", width, preference
            case quality, transport = "protocol", language
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(formatID, forKey: .formatID)
            try container.encode(url, forKey: .url)
            try container.encode(ext, forKey: .ext)
            try container.encodeIfPresent(height, forKey: .height)
            try container.encodeIfPresent(vcodec, forKey: .vcodec)
            try container.encodeIfPresent(acodec, forKey: .acodec)
            try container.encodeIfPresent(width, forKey: .width)
            try container.encodeIfPresent(preference, forKey: .preference)
            try container.encodeIfPresent(quality, forKey: .quality)
            try container.encodeIfPresent(transport, forKey: .transport)
            try container.encodeIfPresent(language, forKey: .language)
            switch hasDRM {
            case "false": try container.encode(false, forKey: .hasDRM)
            case "maybe": try container.encode("maybe", forKey: .hasDRM)
            default: break
            }
        }
    }

    private struct SelectorCase: Encodable {
        let arguments: [String]
        let formats: [GeneratedFormat]
        let requestedHeight: Int?

        /// Prefer intact video; audio ignores height.
        var expected: (height: Int, audio: Bool) {
            let formats = self.formats.filter { $0.hasDRM != "maybe" && $0.transport != "rtmp" }
            let videos = formats.filter {
                $0.vcodec != "none" && ($0.height ?? 0) <= (requestedHeight ?? Int.max)
            }
            let healthy = videos.filter { $0.preference != -10 }
            let height = (healthy.isEmpty ? videos : healthy).compactMap(\.height).max() ?? 0
            return (height, formats.contains { $0.acodec != "none" })
        }

        enum CodingKeys: String, CodingKey { case arguments, formats }
    }

    static let selectorPrelude =
        "import sys\nsys.argv.insert(1, 'yt_dlp')\n" + MediaDownloader.formatPolicy
        + "del sys.argv[1]\n"

    private static let selectorHarness =
        selectorPrelude + """
            import json, sys, yt_dlp
            for number, case in enumerate(json.load(open(sys.argv[1]))):
                parameters = yt_dlp.parse_options(case['arguments']).ydl_opts
                parameters.update(quiet=True, no_warnings=True, simulate=True, check_formats=False)
                with yt_dlp.YoutubeDL(parameters) as ydl:
                    entry = {'id': str(number), 'title': 't', 'extractor': 'generic', 'extractor_key': 'Generic',
                            'webpage_url': 'https://media.invalid/' + str(number), 'formats': case['formats']}
                    try:
                        result = ydl.process_ie_result(entry, download=False)
                        print(json.dumps([f['format_id'] for f in result.get('requested_formats') or [result]]))
                    except Exception as error:
                        print(json.dumps([]))
            """

    @Test func pinnedSelectorNeverPicksALowerReachableResolution() async throws {
        let tools = try Self.pinnedTools()
        let seed: UInt64 = 0x5E1E_C7ED
        var random = SeededRandom(seed: seed)
        let heights = [144, 360, 720, 1_080, 2_160]
        let ranks: [Int?] = [nil, -10, 0, 10]
        var cases: [SelectorCase] = []
        for number in 0..<300 {
            let formats = (0..<Int(1 + random.next() % 6)).map { index in
                let kind = random.next() % 3
                let height = kind == 2 ? nil : heights[Int(random.next() % UInt64(heights.count))]
                // Portrait widths make the shorter side misleading.
                let portrait = random.next() % 2 == 0
                return GeneratedFormat(
                    formatID: "f\(index)", url: "https://media.invalid/\(number)/\(index)",
                    ext: random.next() % 2 == 0 ? "mp4" : "webm", height: height,
                    vcodec: kind == 2 ? "none" : "avc1", acodec: kind == 1 ? "none" : "mp4a",
                    hasDRM: [nil, "false", "maybe"][Int(random.next() % 3)],
                    width: height.map { portrait ? $0 * 9 / 16 : $0 * 16 / 9 },
                    preference: ranks[Int(random.next() % 4)], quality: ranks[Int(random.next() % 4)],
                    transport: [nil, "https", "m3u8_native", "rtmp"][Int(random.next() % 4)])
            }
            cases.append(
                SelectorCase(
                    arguments: MediaDownloader.formatArguments(
                        MediaDownloadSelection(source: Self.source, format: .source)),
                    formats: formats, requestedHeight: nil))
            let offered = formats.filter { $0.hasDRM != "maybe" && $0.transport != "rtmp" }.compactMap(\.height)
            guard !offered.isEmpty else { continue }
            let height = offered[Int(random.next() % UInt64(offered.count))]
            cases.append(
                SelectorCase(
                    arguments: MediaDownloader.formatArguments(
                        MediaDownloadSelection(source: Self.source, format: .mp4, resolution: height)),
                    formats: formats, requestedHeight: height))
        }
        // Fetchable audio beside RTMP-only video.
        cases.append(
            SelectorCase(
                arguments: MediaDownloader.formatArguments(MediaDownloadSelection(source: Self.source)),
                formats: [
                    GeneratedFormat(
                        formatID: "audio", url: "https://media.invalid/audio", ext: "m4a", height: nil,
                        vcodec: "none", acodec: "mp4a", transport: "https"),
                    GeneratedFormat(
                        formatID: "video", url: "rtmp://media.invalid/video", ext: "flv", height: 720,
                        vcodec: "avc1", acodec: "mp4a", transport: "rtmp"),
                ], requestedHeight: nil))
        let output = try await Self.python(
            Self.selectorHarness, ["input.json"], input: try JSONEncoder().encode(cases), tools: tools)
        let selections = try output.split(separator: "\n").map {
            try JSONDecoder().decode([String].self, from: Data($0.utf8))
        }
        try #require(selections.count == cases.count, "seed \(seed)")
        for (generated, chosen) in zip(cases, selections) {
            let picked = chosen.compactMap { id in generated.formats.first { $0.formatID == id } }
            let height = picked.first?.height ?? 0
            let audio = picked.last.map { $0.acodec != "none" } ?? false
            #expect(
                height == generated.expected.height && generated.expected.audio == audio,
                "seed \(seed): \(generated.arguments) chose \(chosen) from \(generated.formats.map(\.formatID))")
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
        let arguments = MediaDownloader.formatArguments(MediaDownloadSelection(source: Self.source))
        let selectorCase = SelectorCase(arguments: arguments, formats: formats, requestedHeight: nil)
        let output = try await Self.python(
            Self.selectorHarness, ["input.json"], input: try JSONEncoder().encode([selectorCase]),
            tools: try Self.pinnedTools())
        #expect(output == #"["muxed1080"]"#)
    }

    @Test func formatTestingAndDamageFallbackAgreeAcrossModes() async throws {
        let tools = try Self.pinnedTools()
        let output = try await Self.python(
            Self.selectorPrelude + """
                video = dict(format_id='video', vcodec='avc1', acodec='none', height=1080, ext='mp4')
                mux = dict(video, format_id='mux', acodec='aac', height=720)
                audio = dict(format_id='audio', vcodec='none', acodec='aac', abr=128, ext='m4a')
                bad_video = dict(video, format_id='badVideo', format_note='1080p DAMAGED')
                bad_audio = dict(audio, format_id='badAudio', abr=320, preference=-10, language_preference=20)
                dead = dict(mux, format_id='deadMux', height=1440, __needs_testing=True)
                cases = [
                    ([mux, dead], 'mux', 'mux'),
                    ([dead, audio], 'audio', 'audio'),
                    ([video, mux, dead], 'video+mux', 'mux'),
                    ([video, audio, dict(audio, format_id='deadAudio', abr=320, __needs_testing=True)], 'video+audio', 'audio'),
                    ([bad_video, mux, bad_audio], 'mux', 'mux'),
                    ([dict(video, preference=-10), mux], 'mux', 'mux'),
                    ([video, bad_audio, audio], 'video+audio', 'audio'),
                    ([video, dict(audio, format_note='DaMaGeD', abr=640), mux], 'video+mux', 'mux'),
                    ([bad_video, bad_audio], 'badVideo+badAudio', 'badAudio'),
                ]
                def probe(path, rendition, *, test):
                    assert test
                    return not rendition['format_id'].startswith('dead'), True
                for policy in (None, 'selected', True):
                    for mode in ('analysis', 'video', 'audio'):
                        options = yt_dlp.parse_options(['--format', 'macease-' + mode + '-0']).ydl_opts
                        options.update(quiet=True, no_warnings=True, simulate=True, check_formats=policy)
                        with yt_dlp.YoutubeDL(options) as tool:
                            tool.dl = probe
                            for formats, picture, sound in cases:
                                if mode == 'video' and picture == 'audio':
                                    continue
                                entry = dict(id='clip', title='Clip', extractor='generic', extractor_key='Youtube',
                                             webpage_url='https://media.invalid/clip',
                                             formats=[dict(f, url='https://cdn.invalid/'+f['format_id']) for f in formats])
                                result = tool.process_ie_result(entry, download=False)
                                chosen = '+'.join(f['format_id'] for f in result.get('requested_formats') or [result])
                                expected = sound if mode == 'audio' else picture
                                assert chosen == expected, (mode, policy, expected, chosen)
                print('ok')
                """, tools: tools)
        #expect(output == "ok")
    }

    @Test(arguments: ["fr", "en"])
    func cappedVideoKeepsThePrimarySoundtrack(language: String) async throws {
        let formats = [
            GeneratedFormat(
                formatID: "high", url: "https://media.invalid/high", ext: "mp4", height: 1080,
                vcodec: "avc1", acodec: "aac", language: "en"),
            GeneratedFormat(
                formatID: "low", url: "https://media.invalid/low", ext: "mp4", height: 720,
                vcodec: "avc1", acodec: "aac", language: language),
        ]
        let selections = [
            MediaDownloadSelection(source: Self.source),
            MediaDownloadSelection(source: Self.source, format: .audio),
            MediaDownloadSelection(source: Self.source, resolution: 720),
        ]
        let cases = selections.map {
            SelectorCase(
                arguments: MediaDownloader.formatArguments($0), formats: formats, requestedHeight: $0.resolution)
        }
        let output = try await Self.python(
            Self.selectorHarness, ["input.json"], input: try JSONEncoder().encode(cases), tools: try Self.pinnedTools())
        let capped = language == "en" ? #"["low"]"# : #"["low", "high"]"#
        #expect(output.split(separator: "\n").map(String.init) == [#"["high"]"#, #"["high"]"#, capped])
    }

    @Test func videoLimitDoesNotRestrictAudioDonors() async throws {
        let formats = [
            GeneratedFormat(
                formatID: "silent", url: "https://media.invalid/v", ext: "mp4", height: 720, vcodec: "avc1",
                acodec: "none"),
            GeneratedFormat(
                formatID: "mux", url: "https://media.invalid/m", ext: "mp4", height: 1080, vcodec: "avc1",
                acodec: "aac"),
        ]
        let cases = [MediaDownloadFormat.mp4, .audio].map { format in
            SelectorCase(
                arguments: MediaDownloader.formatArguments(
                    MediaDownloadSelection(source: Self.source, format: format, resolution: 720)),
                formats: formats, requestedHeight: 720)
        }
        let output = try await Self.python(
            Self.selectorHarness, ["input.json"], input: try JSONEncoder().encode(cases), tools: try Self.pinnedTools())
        #expect(output.split(separator: "\n") == [#"["silent", "mux"]"#, #"["mux"]"#])
    }

    /// Ordinary preferences never outrank height.
    @Test func pinnedSelectorRanksByHeightAndKeepsSimpleSources() async throws {
        func format(
            _ id: String, _ height: Int?, video: String? = "avc1", audio: String? = "mp4a", width: Int? = nil,
            preference: Int? = nil
        ) -> GeneratedFormat {
            GeneratedFormat(
                formatID: id, url: "https://media.invalid/" + id, ext: video == "none" ? "m4a" : "mp4",
                height: height, vcodec: video, acodec: audio, width: width, preference: preference)
        }
        let best = MediaDownloadSelection(source: Self.source)
        let audio = MediaDownloadSelection(source: Self.source, format: .m4a)
        let cases: [(MediaDownloadSelection, [GeneratedFormat], String)] = [
            (
                best,
                [
                    format("muxed360", 360, preference: 10), format("video1080", 1_080, audio: "none"),
                    format("audio", nil, video: "none"),
                ], #"["video1080", "audio"]"#
            ),
            (
                best, [format("square1440", 1_440, width: 1_440), format("portrait1920", 1_920, width: 1_080)],
                #"["portrait1920"]"#
            ),
            // Audio follows the winning muxed stream.
            (
                audio, [format("muxed1080", 1_080, preference: 10), format("audio", nil, video: "none")],
                #"["muxed1080"]"#
            ),
            (audio, [format("muxed480", 480)], #"["muxed480"]"#),
            (best, [format("muxed480", 480)], #"["muxed480"]"#),
            (best, [format("direct", nil, video: nil, audio: nil)], #"["direct"]"#),
        ]
        let output = try await Self.python(
            Self.selectorHarness, ["input.json"],
            input: try JSONEncoder().encode(
                cases.map {
                    SelectorCase(arguments: MediaDownloader.formatArguments($0.0), formats: $0.1, requestedHeight: nil)
                }),
            tools: try Self.pinnedTools())
        #expect(output.split(separator: "\n").map(String.init) == cases.map(\.2))
    }

    @Test func videoAndAudioUseTheSamePostTrack() async throws {
        let modes = [MediaDownloadFormat.source, .audio].map {
            MediaDownloader.formatArguments(MediaDownloadSelection(source: Self.source, format: $0))
        }
        let output = try await Self.python(
            Self.selectorPrelude + """
                import json
                video = dict(format_id='hd', vcodec='hevc', acodec='none', height=1080, ext='mp4')
                mux = dict(video, format_id='post', height=720, acodec='aac')
                music = dict(format_id='audio', vcodec='none', acodec='mp3', ext='mp3', abr=320)
                original = dict(music, format_id='original', abr=96, language_preference=10)
                default = dict(music, format_id='default', language_preference=5)
                dub = dict(music, format_id='dub', format_note='Auto-dubbed', source_preference=100)
                desc = dict(music, format_id='desc', format_note='Audio description', language_preference=20)
                fast = dict(mux, format_id='fast', fps=60, tbr=2000)
                hdr = dict(fast, format_id='hdr', dynamic_range='HDR10', tbr=1500)
                cases = [
                    ('TikTok', [music, mux, dict(video, vcodec='foo.bytevc2')]),
                    ('tIkToK', [music, video, mux]),
                    ('DOUYIN', [dict(music, format_id='music-best'), mux, video]),
                    ('TikTok', [dict(music, format_id='extra', format_note='Music track'), video]),
                    ('TikTok', [music]),
                    ('Douyin', [music, video, original, mux]),
                    ('Youtube', [video, original, default, dub, desc]),
                    ('Generic', [video, dict(music, format_id='main', abr=96, source_preference=3), music]),
                    ('Generic', [video, dict(music, format_id='main', language_preference=2), desc]),
                    ('Generic', [dict(mux, fps=30, tbr=4000), fast, hdr, dict(hdr, format_id='best', tbr=2500)]),
                    ('Generic', [fast, dict(fast, format_id='deep', format_note='10-bit', tbr=1400)]),
                    ('Generic', [dict(video, preference=-100), dict(video, format_id='bad', format_note='UNPLAYABLE'), mux]),
                ]
                for site, formats in cases:
                    for arguments in json.loads(sys.argv[1]):
                        options = yt_dlp.parse_options(arguments).ydl_opts
                        options.update(quiet=True, simulate=True, check_formats=False)
                        with yt_dlp.YoutubeDL(options) as tool:
                            try:
                                result = tool.process_ie_result(dict(
                                    id='post', title='Post', extractor='generic', extractor_key=site,
                                    webpage_url='https://short.invalid/x',
                                    formats=[dict(f, url='https://cdn.invalid/' + f['format_id']) for f in formats]),
                                    download=False)
                                tracks = result.get('requested_formats') or [result]
                                print('+'.join(f['format_id'] for f in tracks))
                            except SystemExit as failure:
                                print('exit', failure.code)
                """,
            [String(decoding: try JSONEncoder().encode(modes), as: UTF8.self)], tools: try Self.pinnedTools())
        #expect(
            output.split(separator: "\n").map(String.init) == [
                "post", "post", "hd+post", "post", "hd+post", "post", "hd", "exit 44", "audio", "audio",
                "hd+original", "original", "hd+original", "original", "hd+main", "main", "hd+main", "main",
                "best", "best", "deep", "deep", "post", "post",
            ])
    }

    /// Pinned tools; Python runs `prefix` first.
    static func wrappedTools(_ tools: MediaDownloadTools, in folder: URL, prefix: String) throws -> MediaDownloadTools {
        let bin = folder.appending(path: "wrapped-bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        for name in ["ffmpeg", "ffprobe", "qjs"] {
            try FileManager.default.createSymbolicLink(
                at: bin.appending(path: name), withDestinationURL: tools.directory.appending(path: name))
        }
        try Data(prefix.utf8).write(to: bin.appending(path: "prefix.py"))
        let wrapper = """
            #!/bin/sh
            if [ "$3" = "-c" ]; then
              code="$4"; shift 4
              exec '\(tools.python.path)' -I -B -c "$(cat '\(bin.path)/prefix.py')
            $code" "$@"
            fi
            exec '\(tools.python.path)' "$@"
            """
        let python = bin.appending(path: "python3")
        try Data(wrapper.utf8).write(to: python)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: python.path)
        return try MediaDownloadTools(directory: bin)
    }

    /// Pinned tools that treat loopback as public.
    static func loopbackTools(_ tools: MediaDownloadTools, in folder: URL) throws -> MediaDownloadTools {
        try wrappedTools(
            tools, in: folder,
            prefix: """
                import ipaddress
                _network = ipaddress.ip_network
                ipaddress.ip_network = lambda block, *rest: _network(
                    '255.255.255.255/32' if block == '127.0.0.0/8' else block, *rest)
                """)
    }

    /// Fake public DNS; connects only logged.
    static func offlineTools(in folder: URL) throws -> MediaDownloadTools {
        try wrappedTools(
            pinnedTools(), in: folder,
            prefix: """
                import socket
                def _offline(self, address, *rest):
                    with open('\(folder.appending(path: "connections").path)', 'a') as log:
                        log.write(str(address[0]) + '\\n')
                    raise OSError('offline test')
                socket.socket.connect = _offline
                socket.socket.connect_ex = _offline
                socket.getaddrinfo = lambda host, port, *rest, **named: [
                    (socket.AF_INET, socket.SOCK_STREAM, 6, '', ('93.184.216.34', port or 443))]
                """)
    }

    /// New protocols fail until reviewed.
    @Test func fetchableProtocolsMatchThePinnedDownloaders() async throws {
        let tools = try Self.pinnedTools()
        let options = Array(MediaDownloader.toolArguments(tools).drop { $0 != "--ignore-config" })
        let output = try await Self.python(
            MediaInputPolicy.pythonHook + """
                import json, yt_dlp
                from yt_dlp.downloader import PROTOCOL_MAP, get_suitable_downloader
                parameters = yt_dlp.parse_options(sys.argv[2:]).ydl_opts
                print(json.dumps({name: get_suitable_downloader(
                    {'url': 'https://media.invalid/v', 'protocol': name}, parameters).__name__
                    for name in sorted({*PROTOCOL_MAP, 'http', 'https'})}))
                """, ["yt_dlp"] + options, tools: tools)
        let downloaders = try JSONDecoder().decode([String: String].self, from: Data(output.utf8))
        let refused: Set = [
            "fc2_live", "mhtml", "niconico_live", "rtmp", "rtmp_ffmpeg", "rtmpe", "websocket_frag",
            "youtube_live_chat", "youtube_live_chat_replay",
        ]
        #expect(Set(downloaders.keys) == refused.union(MediaDownloader.fetchableProtocols))
        let native: Set = ["BunnyCdnFD", "DashSegmentsFD", "F4mFD", "HlsFD", "HttpFD", "IsmFD", "SoopVodFD"]
        for name in MediaDownloader.fetchableProtocols {
            #expect(native.contains(downloaders[name] ?? ""), "\(name): \(downloaders[name] ?? "none")")
        }
    }

    @Test(arguments: [
        ("https://picarto.tv/USER/gallery", false),
        ("https://picarto.tv/USER/gallery/chosen-post/", false),
        ("https://artist.myportfolio.com/", false),
        ("https://artist.myportfolio.com/project", true),
        ("https://wallpapercave.com/", false),
        ("https://wallpapercave.com/w/wp12345", true),
        ("https://wallpapercave.com/w/uwp12345", false),
        ("https://www.flickr.com/photos/someone/12345678901/", true),
        ("https://www.flickr.com/photos/someone/albums/72157600000000000", true),
        ("https://www.flickr.com/photos/someone/", false),
        ("https://www.flickr.com/photos/someone/albums", false),
        ("https://www.flickr.com/photos/someone/favorites", false),
        ("https://flickr.com/search/?text=cats", false),
        ("https://www.deviantart.com/someone/gallery", false),
        ("https://bsky.app/profile/someone/feed/art", false),
        ("https://www.tumblr.com/someone", false),
        ("https://bsky.app/profile/someone/media", false),
        ("https://bsky.app/profile/someone/post/3kabc", true),
        ("https://mastodon.social/@someone/111111111111111111", true),
        ("https://www.deviantart.com/someone/gallery/12345678/folder-name", true),
    ])
    func galleryRoutesAreClassifiedBeforeAnyPageIsFetched(page: String, enumerates: Bool) async throws {
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = GalleryDownloader(tools: try Self.offlineTools(in: folder))
        do {
            _ = try await downloader.analyze(try #require(URL(string: page)))
            Issue.record("Offline analysis cannot succeed")
        } catch let error as EngineError {
            #expect(enumerates || error == .decodeFailed(GalleryDownloader.directGalleryMessage), "\(error)")
        }
        let log = folder.appending(path: "connections")
        #expect(FileManager.default.fileExists(atPath: log.path) == enumerates)
    }

    /// Direct links resolve without any request.
    @Test func directImageLinksPassAsOneImageGalleries() async throws {
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let downloader = GalleryDownloader(tools: try Self.offlineTools(in: folder))
        let page = try #require(URL(string: "https://images.example.com/photos/cat.jpg"))
        #expect(try await downloader.analyze(page).galleryCount == 1)
    }

    /// SHA-256 of the reviewed gallery-dl 1.32.20 routes.
    private static let reviewedRoutes = "e9e00d7bccd896bc6f07233884eba6906024b93ba9d2ef4070364bdf7e6860ed"

    /// Registry changes fail until reviewed.
    @Test func galleryAllowTableMatchesThePinnedRegistry() async throws {
        let tools = try Self.pinnedTools()
        let listing = try await Self.python(
            """
            import json
            from gallery_dl import extractor
            print(json.dumps(sorted({(type.__module__.rpartition('.')[2] + ':' + type.subcategory, type.example)
                                     for type in extractor.extractors()})))
            """, tools: tools)
        let registry = try JSONDecoder().decode([[String]].self, from: Data(listing.utf8))
        let routes = Set(registry.map { $0[0] })
        let reviewed = routes.sorted().map { (GalleryDownloader.allowedRoutes.contains($0) ? "+" : "-") + $0 }
        let digest = SHA256.hash(data: Data(reviewed.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
        #expect(digest == Self.reviewedRoutes, "gallery-dl routes changed; review GalleryDownloader.allowedRoutes")
        #expect(GalleryDownloader.allowedRoutes.subtracting(routes).isEmpty)
        let examples = registry.filter { URL(string: $0[1])?.scheme?.hasPrefix("http") == true }
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let classified = try await GalleryDownloader.routes(of: examples.map { $0[1] }, tools: tools, directory: folder)
        var decided: [Bool: Int] = [:]
        for (example, route) in zip(examples, classified) {
            // Unregistered instances match no extractor.
            #expect(route == example[0] || route.isEmpty, "\(example) classified as \(route)")
            let allowed = GalleryDownloader.isSingleGallery(route: route, page: try #require(URL(string: example[1])))
            #expect(allowed == GalleryDownloader.allowedRoutes.contains(route), "\(example)")
            decided[allowed, default: 0] += 1
        }
        #expect(decided[true] ?? 0 > 250 && decided[false] ?? 0 > 600, "\(decided)")
    }

    @Test func mkvKeepsEveryAudioAndSubtitleTrack() async throws {
        let tools = try Self.pinnedTools()
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let remux = try await Self.remuxToMKV(subtitles: ["mov_text"], in: folder, tools: tools)
        guard case .succeeded(let outputs, _) = remux.outcome.outcomes.first, let output = outputs.first else {
            Issue.record("MKV conversion failed: \(remux.outcome.outcomes)")
            return
        }
        let probe = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: [
                "-v", "error", "-show_entries", "stream=codec_type:stream_tags=language", "-of", "csv=p=0", output.path,
            ], directory: folder, tools: tools)
        #expect(
            String(decoding: probe.stdout, as: UTF8.self).split(separator: "\n") == [
                "video", "audio,eng", "audio,jpn", "subtitle",
            ])
    }

    /// Matroska cannot hold TTML; nothing publishes.
    @Test func mkvRefusesMixedSubtitlesItCannotKeep() async throws {
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let remux = try await Self.remuxToMKV(subtitles: ["mov_text", "ttml"], in: folder, tools: Self.pinnedTools())
        #expect(remux.outcome.outcomes.first == .failed(.decodeFailed(MediaDownloader.mkvSubtitleMessage)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: remux.destination.path).isEmpty)
    }

    @Test(arguments: [MediaDownloadFormat.mp4, .mov, .webm])
    func conversionRequiresConsentForActualOmissions(format: MediaDownloadFormat) async throws {
        let folder = try TestVolume.makeFolder()
        let result = try await Self.remuxToMKV(
            subtitles: ["mov_text"], in: folder, tools: Self.pinnedTools(), format: format, extraVideo: true)
        #expect(
            result.outcome.outcomes.first == .failed(.invalidInput(.unpreservedStreams([.video, .audio, .subtitle]))))
        #expect(try FileManager.default.contentsOfDirectory(atPath: result.destination.path).isEmpty)
    }

    @Test func consentAppliesOnlyToTheProbedDownload() async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try Self.pinnedTools()
        let result = try await Self.remuxToMKV(
            subtitles: ["mov_text"], in: folder, tools: tools, format: .webm, extraVideo: true, approve: true)
        guard case .succeeded(let outputs, let warnings) = result.outcome.outcomes.first, let output = outputs.first
        else {
            Issue.record("Approved conversion failed: \(result.outcome.outcomes)")
            return
        }
        #expect(warnings == [.streamsOmitted([.video, .audio, .subtitle])])
        let probe = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: ["-v", "error", "-show_entries", "stream=codec_type", "-of", "csv=p=0", output.path],
            directory: folder, tools: tools)
        #expect(String(decoding: probe.stdout, as: UTF8.self).split(separator: "\n") == ["video", "audio"])
    }

    /// Two audio languages, then `subtitles`.
    private static func remuxToMKV(
        subtitles: [String], in folder: URL, tools: MediaDownloadTools, format: MediaDownloadFormat = .mkv,
        extraVideo: Bool = false, approve: Bool = false
    ) async throws
        -> (outcome: BatchOutcome, destination: URL)
    {
        let captions = folder.appending(path: "captions.srt")
        try Data("1\n00:00:00,000 --> 00:00:01,000\nHello\n".utf8).write(to: captions)
        let source = folder.appending(path: "source.mp4")
        let inputs = subtitles.flatMap { _ in ["-i", captions.path] }
        let maps =
            (0..<(3 + subtitles.count)).flatMap { ["-map", String($0)] } + (extraVideo ? ["-map", "0:v:0"] : [])
        let codecs = subtitles.enumerated().flatMap { ["-c:s:\($0.offset)", $0.element] }
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc=d=1:s=64x48", "-f", "lavfi", "-i", "sine=d=1:f=440",
                "-f", "lavfi", "-i", "sine=d=1:f=880",
            ] + inputs + maps + ["-c:v", "mpeg4", "-c:a", "aac"] + codecs + [
                "-metadata:s:a:0", "language=eng", "-metadata:s:a:1", "language=jpn", source.path,
            ], directory: folder, tools: tools)
        let metadata = #"{"id":"m","title":"Multi","webpage_url":"https://example.com/video","duration":1}"#
        let bin = try Self.wrappedTools(tools, in: folder, prefix: "")
        let fake = """
            #!/bin/sh
            case "$*" in *--skip-download*) printf '%s' '\(metadata)'; exit 0;; esac
            printf '%s' '\(metadata)' > selected.json
            cp '\(source.path)' download.mp4
            """
        try Data(fake.utf8).write(to: bin.python)
        let downloader = try MediaDownloader(tools: bin)
        let page = try #require(URL(string: "https://example.com/video"))
        let analyzed = try #require(try await downloader.analyze(urls: [page]).sources.first)
        let destination = folder.appending(path: "destination", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let request = MediaDownloadRequest(
            destination: destination, selections: [MediaDownloadSelection(source: analyzed, format: format)])
        let pending = Mutex<WorkItem?>(nil)
        let batch = try downloader.makeBatch(request) { index, work in
            #expect(index == 0)
            pending.withLock { $0 = work }
        }
        let outcome = await engine.run(batch, settings: Settings()) { _ in }
        guard approve else { return (outcome, destination) }
        #expect(outcome.outcomes == [.failed(.invalidInput(.unpreservedStreams([.video, .audio, .subtitle])))])
        let work = try #require(pending.withLock { $0 })
        try FileManager.default.removeItem(at: bin.python)
        let resumed = Batch(operation: .folderDownloadMedia, items: [work])
        return (await engine.run(resumed, settings: Settings()) { _ in }, destination)
    }

    /// Generated URLs: normalization is idempotent and case-blind.
    @Test func urlNormalizationKeepsIdentityAndIgnoresHostCase() throws {
        let seed: UInt64 = 0x0C45_E5ED
        var random = SeededRandom(seed: seed)
        let hosts = [
            "www.youtube.com", "m.youtube.com", "youtu.be", "player.vimeo.com", "www.flickr.com", "ja.example.org",
            "xn--bcher-kva.example", "bücher.example", "example.com:8443", "[2606:4700::1111]",
        ]
        let paths = ["/watch", "/embed/abc", "/a%2Fb", "/%41%42", "/ü/ä", "/photos/u/albums/1", "/"]
        let queries = ["", "?v=AbC", "?a=1&a=2", "?q=%E2%9C%93&x", "?b=2&a=1"]
        let fragments = ["", "#t=10", "#Frag%20ment"]
        for _ in 0..<500 {
            let host = hosts[Int(random.next() % UInt64(hosts.count))]
            let varied = String(host.map { random.next() % 2 == 0 ? Character($0.uppercased()) : $0 })
            let scheme = ["http", "HTTPS", "Https"][Int(random.next() % 3)]
            let tail =
                paths[Int(random.next() % UInt64(paths.count))] + queries[Int(random.next() % UInt64(queries.count))]
                + fragments[Int(random.next() % UInt64(fragments.count))]
            let normalized = try MediaDownloader.validateURL(scheme + "://" + varied + tail)
            let lower = try MediaDownloader.validateURL(scheme.lowercased() + "://" + host.lowercased() + tail)
            #expect(normalized == lower, "seed \(seed): \(varied)\(tail)")
            #expect(try MediaDownloader.validateURL(normalized.absoluteString) == normalized, "seed \(seed)")
            let original = try #require(URLComponents(string: scheme + "://" + host + tail), "seed \(seed)")
            let result = try #require(URLComponents(url: normalized, resolvingAgainstBaseURL: false))
            #expect(result.percentEncodedPath == original.percentEncodedPath, "seed \(seed): \(tail)")
            #expect(result.percentEncodedQuery == original.percentEncodedQuery, "seed \(seed): \(tail)")
            #expect(result.percentEncodedFragment == original.percentEncodedFragment, "seed \(seed): \(tail)")
        }
        #expect(throws: EngineError.self) { try MediaDownloader.validateURL("https://example.com/a%zz") }
        #expect(throws: EngineError.self) { try MediaDownloader.validateURL("https://example.com/100%") }
    }

    @Test func uppercaseHostsReachTheSiteExtractor() async throws {
        let page = try MediaDownloader.validateURL("HTTPS://WWW.YOUTUBE.COM/watch?v=dQw4w9WgXcQ")
        let extractor = try await Self.python(
            """
            import sys
            from yt_dlp.extractor import gen_extractor_classes
            print(next(ie.ie_key() for ie in gen_extractor_classes() if ie.suitable(sys.argv[1])))
            """, [page.absoluteString], tools: try Self.pinnedTools())
        #expect(extractor == "Youtube")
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
