import Foundation
import Synchronization
import Testing

@testable import Engine

/// Pinned yt-dlp site compatibility regressions.
@Suite(TestTemporaryFolders()) struct MediaSiteCompatibilityTests {
    @Test func shortenedPostsExcludeCatalogMusicAndUnplayableRenditions() async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try MediaDownloadPolicyTests.wrappedTools(
            MediaDownloadPolicyTests.pinnedTools(), in: folder,
            prefix: """
                from yt_dlp.extractor.generic import GenericIE
                def post(self, url):
                    video = dict(url='https://cdn.invalid/v', ext='mp4', vcodec='hevc', acodec='none', height=1080)
                    music = dict(url='https://cdn.invalid/music', ext='mp3', vcodec='none', acodec='mp3', format_id='audio')
                    formats = [dict(video, height=2160, vcodec='bytevc2'), dict(video, height=1440, preference=-100), music]
                    if url.endswith('/video'):
                        formats.append(video)
                    return dict(id='1', title='Post', extractor_key='TikTok', formats=formats)
                GenericIE._real_extract = post
                """)
        let pages = try ["video", "slides"].map { try #require(URL(string: "https://short.invalid/" + $0)) }
        let downloader = try MediaDownloader(tools: tools)
        let result = try await downloader.analyze(urls: pages)
        #expect(result.sources.map(\.requestedPage) == pages)
        #expect(result.sources.map(\.resolutions) == [[1080], []])
        #expect(result.sources.map(\.availableFormats) == [["mp4"], ["mp3"]])
        let source = try #require(result.sources.first)
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let request = MediaDownloadRequest(destination: folder, selections: [.init(source: source, format: .audio)])
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        #expect(outcome.outcomes == [.failed(.decodeFailed(MediaDownloader.noAudioMessage))])
    }

    @Test func niconicoPlaylistResolvesEntriesAndOmitsUnavailableOnes() async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try MediaDownloadPolicyTests.wrappedTools(
            MediaDownloadPolicyTests.pinnedTools(), in: folder,
            prefix: """
                from yt_dlp.extractor.niconico import NiconicoIE, NiconicoPlaylistIE
                from yt_dlp.utils import ExtractorError, OnDemandPagedList
                def _video(self, url):
                    vid = self._match_id(url)
                    if vid == 'sm404':
                        raise ExtractorError('Video unavailable, may not exist or was deleted', expected=True)
                    canonical = 'sm9' if vid == '1173108780' else vid
                    return {
                        'id': canonical, 'display_id': vid, 'title': 'Nico ' + canonical, 'duration': 219,
                        'formats': [
                            {'format_id': 'v1080', 'url': 'https://cdn.invalid/v1080.m3u8', 'ext': 'mp4',
                             'width': 1920, 'height': 1080, 'vcodec': 'avc1.64002a', 'acodec': 'none',
                             'protocol': 'm3u8_native', 'tbr': 4000},
                            {'format_id': 'v720', 'url': 'https://cdn.invalid/v720.m3u8', 'ext': 'mp4',
                             'width': 1280, 'height': 720, 'vcodec': 'avc1.64001f', 'acodec': 'none',
                             'protocol': 'm3u8_native', 'tbr': 2000},
                            {'format_id': 'a192', 'url': 'https://cdn.invalid/a192.m3u8', 'ext': 'mp4',
                             'vcodec': 'none', 'acodec': 'aac', 'protocol': 'm3u8_native', 'abr': 192},
                        ],
                        'subtitles': {'comments': [{'ext': 'json', 'data': '[]'}]},
                    }
                def _mylist(self, url):
                    def page(number):
                        if number > 0: return
                        for vid in ('1173108780', 'sm404'):
                            yield {'_type': 'url', 'id': vid, 'url': 'https://www.nicovideo.jp/watch/' + vid,
                                   'ie_key': NiconicoIE.ie_key()}
                    return self.playlist_result(OnDemandPagedList(page, 100), 27411728, 'Mylist')
                NiconicoIE._real_extract = _video
                NiconicoPlaylistIE._real_extract = _mylist
                """)
        let page = try #require(URL(string: "https://nico.ms/mylist/27411728"))
        let analysis = try await MediaDownloader(tools: tools).analyze(urls: [page])
        #expect(analysis.failures.isEmpty)
        try #require(analysis.sources.count == 1)
        let source = analysis.sources[0]
        #expect(source.id == "https://www.nicovideo.jp/watch/1173108780#sm9")
        #expect(source.webpageURL.absoluteString == "https://www.nicovideo.jp/watch/1173108780")
        #expect(source.resolverPage == source.webpageURL)
        #expect(source.isPlaylistEntry)
        #expect(source.playlistIndex == nil)
        #expect(source.resolutions == [1080, 720])
        #expect(source.availableFormats == ["mp4"])
        #expect(source.subtitles.isEmpty)
    }

    @Test func oversizedPlaylistStopsBeforeExtractingChildPages() async throws {
        let folder = try TestVolume.makeFolder()
        let marker = folder.appending(path: "child-fetched")
        let tools = try MediaDownloadPolicyTests.wrappedTools(
            MediaDownloadPolicyTests.pinnedTools(), in: folder,
            prefix: """
                from yt_dlp.extractor.niconico import NiconicoIE, NiconicoPlaylistIE
                from yt_dlp.utils import OnDemandPagedList
                def _video(self, url):
                    open('\(marker.path)', 'w').write(url)
                    return {'id': 'sm1', 'title': 'Video', 'url': 'https://cdn.invalid/v.mp4', 'ext': 'mp4'}
                def _mylist(self, url):
                    def page(number):
                        if number > 5: return
                        for offset in range(100):
                            vid = f'sm{number * 100 + offset + 1}'
                            yield {'_type': 'url', 'id': vid, 'url': 'https://www.nicovideo.jp/watch/' + vid,
                                   'ie_key': NiconicoIE.ie_key()}
                    return self.playlist_result(OnDemandPagedList(page, 100), '999', 'Large')
                NiconicoIE._real_extract = _video
                NiconicoPlaylistIE._real_extract = _mylist
                """)
        let page = try #require(URL(string: "https://www.nicovideo.jp/mylist/999"))
        let analysis = try await MediaDownloader(tools: tools).analyze(urls: [page])
        #expect(analysis.sources.isEmpty)
        #expect(analysis.failures.map(\.message) == ["Playlist exceeds 512 entries"])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func postExtractFieldsAndNullEntriesArePreserved() async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try MediaDownloadPolicyTests.wrappedTools(
            MediaDownloadPolicyTests.pinnedTools(), in: folder,
            prefix: """
                from yt_dlp.extractor.generic import GenericIE
                def _extract(self, url):
                    return {
                        'id': 'post1', 'entries': None, 'url': 'https://cdn.invalid/v.mp4', 'ext': 'mp4',
                        '__post_extractor': lambda: {'title': 'Resolved Title', 'duration': 42},
                    }
                GenericIE._real_extract = _extract
                """)
        let page = try #require(URL(string: "https://fixture.invalid/post"))
        let analysis = try await MediaDownloader(tools: tools).analyze(urls: [page])
        #expect(analysis.failures.isEmpty)
        let source = try #require(analysis.sources.first)
        #expect(source.title == "Resolved Title")
        #expect(source.duration == 42)
    }

    @Test func hlsEncryptionChecksAttributeOrdersSessionKeysAndProgressiveURI() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let output = try await MediaDownloadPolicyTests.python(
            MediaInputPolicy.pythonHook + """
                import json, yt_dlp
                from yt_dlp.extractor.generic import GenericIE
                ie = GenericIE(yt_dlp.YoutubeDL({'quiet': True}))
                cases = {
                    'reversed_sample_aes': '#EXTM3U\\n#EXT-X-TARGETDURATION:1\\n#EXT-X-KEY:URI="k",METHOD=SAMPLE-AES\\n#EXTINF:1,\\ns.ts\\n#EXT-X-ENDLIST\\n',
                    'aes_128_ctr': '#EXTM3U\\n#EXT-X-TARGETDURATION:1\\n#EXT-X-KEY:METHOD=AES-128-CTR,URI="k"\\n#EXTINF:1,\\ns.ts\\n#EXT-X-ENDLIST\\n',
                    'reversed_aes_128': '#EXTM3U\\n#EXT-X-TARGETDURATION:1\\n#EXT-X-KEY:URI="k",METHOD=AES-128\\n#EXTINF:1,\\ns.ts\\n#EXT-X-ENDLIST\\n',
                    'session_key_progressive': '#EXTM3U\\n#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="k"\\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,PROGRESSIVE-URI="https://cdn.invalid/p.mp4"\\nv.m3u8\\n',
                    'fairplay_drm': '#EXTM3U\\n#EXT-X-TARGETDURATION:1\\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://key"\\n#EXTINF:1,\\ns.ts\\n#EXT-X-ENDLIST\\n',
                }
                result = {}
                for name, doc in cases.items():
                    fmts, _ = ie._parse_m3u8_formats_and_subtitles(doc, 'https://cdn.invalid/m.m3u8', ext='mp4')
                    result[name] = [[f.get('protocol'), bool(f.get('has_drm'))] for f in fmts]
                print(json.dumps(result))
                """, ["yt_dlp"], tools: tools)
        let parsed = try JSONDecoder().decode([String: [[StringOrBool]]].self, from: Data(output.utf8))
        #expect(parsed["reversed_sample_aes"] == [[.text("m3u8_ffmpeg"), .flag(false)]])
        #expect(parsed["aes_128_ctr"] == [[.text("m3u8_ffmpeg"), .flag(false)]])
        #expect(parsed["reversed_aes_128"] == [[.text("m3u8_native"), .flag(false)]])
        #expect(
            parsed["session_key_progressive"] == [
                [.text("m3u8_ffmpeg"), .flag(false)], [.text("http"), .flag(false)],
            ])
        #expect(parsed["fairplay_drm"] == [[.text("m3u8_native"), .flag(true)]])
    }

    @Test func shortURLRedirectAndSplitFMP4AES128HLSDownloadEndToEnd() async throws {
        let folder = try TestVolume.makeFolder()
        let pinned = try MediaDownloadPolicyTests.pinnedTools()
        let serverRoot = folder.appending(path: "server", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: serverRoot, withIntermediateDirectories: false)
        _ = try await MediaToolProcess().run(
            executable: pinned.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc=d=2:s=320x180:r=24", "-c:v", "h264_videotoolbox",
                "-allow_sw", "1",
                "-pix_fmt", "yuv420p", "-f", "hls", "-hls_time", "1", "-hls_segment_type", "fmp4",
                "-hls_fmp4_init_filename", "v_init.mp4", "-hls_segment_filename",
                serverRoot.appending(path: "v_%03d.m4s").path, serverRoot.appending(path: "video.m3u8").path,
            ], directory: folder, tools: pinned)
        _ = try await MediaToolProcess().run(
            executable: pinned.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "sine=d=2:f=440", "-c:a", "aac", "-b:a", "128k",
                "-f", "hls", "-hls_time", "1", "-hls_segment_type", "fmp4", "-hls_fmp4_init_filename", "a_init.mp4",
                "-hls_segment_filename", serverRoot.appending(path: "a_%03d.m4s").path,
                serverRoot.appending(path: "audio.m3u8").path,
            ], directory: folder, tools: pinned)
        _ = try await MediaDownloadPolicyTests.python(
            """
            import pathlib, sys
            from yt_dlp.aes import aes_cbc_encrypt_bytes
            root = pathlib.Path(sys.argv[1])
            key, iv = b'0123456789abcdef', b'\\x00' * 15 + b'\\x01'
            (root / 'key.bin').write_bytes(key)
            for seg in sorted(root.glob('v_*.m4s')):
                plain = seg.read_bytes()
                pad = 16 - (len(plain) % 16)
                seg.write_bytes(aes_cbc_encrypt_bytes(plain + bytes([pad] * pad), key, iv))
            text = (root / 'video.m3u8').read_text()
            text = text.replace('#EXTINF:', '#EXT-X-KEY:URI="key.bin",METHOD=AES-128,IV=0x' + iv.hex() + '\\n#EXTINF:', 1)
            (root / 'video.m3u8').write_text(text)
            (root / 'master.m3u8').write_text(
                '#EXTM3U\\n#EXT-X-VERSION:7\\n'
                '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio-aac",NAME="Main Audio",DEFAULT=YES,URI="audio.m3u8"\\n'
                '#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=320x180,CODECS="avc1.640015,mp4a.40.2",AUDIO="audio-aac"\\n'
                'video.m3u8\\n')
            """, [serverRoot.path], tools: pinned)
        let methods = """
            def do_GET(self):
                    if self.path == '/short/1173108780':
                        self.send_response(301)
                        self.send_header('Location', f'http://127.1:{self.server.server_port}/watch/1173108780')
                        self.end_headers()
                        return
                    if self.path == '/watch/1173108780':
                        self.send_response(200)
                        self.send_header('Content-Type', 'text/html')
                        self.end_headers()
                        self.wfile.write(b'<html><body>watch</body></html>')
                        return
                    return super().do_GET()
            """
        try await DownloadedMediaRepairTests.serving(serverRoot, tools: pinned, methods: methods) { port in
            let tools = try MediaDownloadPolicyTests.wrappedTools(
                pinned, in: folder,
                prefix: """
                    import ipaddress
                    from yt_dlp.extractor.generic import GenericIE
                    _network = ipaddress.ip_network
                    ipaddress.ip_network = lambda block, *rest: _network(
                        '255.255.255.255/32' if block == '127.0.0.0/8' else block, *rest)
                    _orig_generic = GenericIE._real_extract
                    def _watch_or_redirect(self, url):
                        if '/watch/1173108780' in url:
                            raw = self._extract_m3u8_formats('http://127.1:\(port)/master.m3u8', 'sm9', 'mp4')
                            for fmt in raw:
                                if fmt.get('vcodec') == 'none':
                                    fmt['acodec'] = 'aac'
                            return {'id': 'sm9', 'display_id': '1173108780', 'title': 'Nico AES HLS',
                                    'duration': 2, 'formats': raw}
                        return _orig_generic(self, url)
                    GenericIE._real_extract = _watch_or_redirect
                    """)
            let shortURL = try #require(URL(string: "http://127.1:\(port)/short/1173108780"))
            let downloader = try MediaDownloader(tools: tools)
            let analysis = try await downloader.analyze(urls: [shortURL])
            #expect(analysis.failures.isEmpty)
            let source = try #require(analysis.sources.first)
            #expect(source.id == "http://127.1:\(port)/watch/1173108780#sm9")
            #expect(source.requestedPage == shortURL)
            #expect(source.resolutions == [180])
            let destination = folder.appending(path: "destination", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            final class Progress: Sendable { let seen = Mutex(false) }
            let progress = Progress()
            let request = MediaDownloadRequest(destination: destination, selections: [.init(source: source)])
            let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { snapshot in
                if let fraction = snapshot.currentFileFraction, fraction > 0 {
                    progress.seen.withLock { $0 = true }
                }
            }
            guard case .succeeded(let outputs, _) = outcome.outcomes.first, let saved = outputs.first else {
                Issue.record("Redirected AES-128 fMP4 HLS download failed: \(outcome.outcomes)")
                return
            }
            #expect(saved.lastPathComponent == "Nico AES HLS.mp4")
            let receipt = try #require(request.receipt(at: 0))
            #expect(receipt.dimensions == MediaVideoDimensions(width: 320, height: 180))
            #expect(receipt.videoCodec == "h264")
            #expect(receipt.audioCodec == "aac")
            #expect(progress.seen.withLock { $0 })
        }
    }

    @Test func storyboardFormatsNeverMaskDRMOrStreamOnlyMedia() async throws {
        let folder = try TestVolume.makeFolder()
        let cases: [(String, String)] = [
            (
                #"{"id":"d","title":"DRM","webpage_url":"https://example.com/v","formats":[{"height":720,"ext":"mp4","vcodec":"avc1","acodec":"aac","has_drm":true,"protocol":"https"},{"height":90,"ext":"mhtml","vcodec":"none","acodec":"none","protocol":"mhtml"}]}"#,
                "DRM-protected media is unsupported"
            ),
            (
                #"{"id":"r","title":"RTMP","webpage_url":"https://example.com/v","formats":[{"height":720,"ext":"flv","vcodec":"avc1","acodec":"aac","protocol":"rtmp"},{"height":90,"ext":"jpg","vcodec":"none","acodec":"none","protocol":"https"}]}"#,
                MediaToolProcess.streamOnlyMessage
            ),
            (
                #"{"id":"s","title":"SB","webpage_url":"https://example.com/v","formats":[{"height":90,"ext":"jpg","vcodec":"none","acodec":"none","protocol":"https"}]}"#,
                "The selected format or resolution is unavailable"
            ),
        ]
        for (index, entry) in cases.enumerated() {
            let bin = folder.appending(path: "bin-\(index)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
            for name in ["ffmpeg", "ffprobe", "qjs"] {
                let script = bin.appending(path: name)
                try Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            }
            let python = bin.appending(path: "python3")
            try Data("#!/bin/sh\nprintf '%s' '\(entry.0)'\n".utf8).write(to: python)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: python.path)
            let analysis = try await MediaDownloader(tools: try MediaDownloadTools(directory: bin))
                .analyze(urls: [try #require(URL(string: "https://example.com/v"))])
            #expect(analysis.sources.isEmpty)
            #expect(analysis.failures.map(\.message) == [entry.1])
        }
    }

    @Test func downloadProgressParsesColonsInFormatIDAndHLSFragments() {
        let hls = MediaDownloader.parseDownloadProgress("MACEASE:V2:NA:NA:3:6:hls:1080p:main")
        #expect(hls?.format == "hls:1080p:main")
        #expect(hls?.fraction == 0.5)
        let clamped = MediaDownloader.parseDownloadProgress("MACEASE:V2:NA:NA:5:4:hls:init")
        #expect(clamped?.format == "hls:init")
        #expect(clamped?.fraction == 1.0)
        let bytes = MediaDownloader.parseDownloadProgress("MACEASE:V2:50:200:1:4:http:720")
        #expect(bytes?.format == "http:720")
        #expect(bytes?.fraction == 0.25)
        let legacy = MediaDownloader.parseDownloadProgress("MACEASE:fixture:5:10")
        #expect(legacy?.format == "fixture")
        #expect(legacy?.fraction == 0.5)
    }

    @Test func nestedSharedSubPlaylistKeepsSubPlaylistAsResolverPage() async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try MediaDownloadPolicyTests.wrappedTools(
            MediaDownloadPolicyTests.pinnedTools(), in: folder,
            prefix: """
                from yt_dlp.extractor.generic import GenericIE
                def _extract(self, url):
                    return {
                        '_type': 'playlist', 'id': 'chan', 'title': 'Channel', 'webpage_url': url,
                        'entries': [{
                            '_type': 'playlist', 'id': 'p1', 'title': 'Post 1',
                            'extractor': 'generic', 'extractor_key': 'Generic',
                            'webpage_url': 'https://example.com/post/1',
                            'entries': [
                                {'id': 'v1', 'title': 'V1', 'webpage_url': 'https://example.com/post/1',
                                 'url': 'https://cdn.invalid/1.mp4', 'ext': 'mp4'},
                                {'id': 'v2', 'title': 'V2', 'webpage_url': 'https://example.com/post/1',
                                 'url': 'https://cdn.invalid/2.mp4', 'ext': 'mp4'},
                            ],
                        }],
                    }
                GenericIE._real_extract = _extract
                """)
        let channel = try #require(URL(string: "https://example.com/channel"))
        let analysis = try await MediaDownloader(tools: tools).analyze(urls: [channel])
        try #require(analysis.sources.count == 2)
        #expect(analysis.sources[1].playlistIndex == 2)
        #expect(analysis.sources[1].requestedPage.absoluteString == "https://example.com/post/1")
        #expect(analysis.sources[1].resolverPage.absoluteString == "https://example.com/post/1")
    }

    @Test func nestedGroupsOnOnePageUseTheirOwnItemPositions() async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try MediaDownloadPolicyTests.wrappedTools(
            MediaDownloadPolicyTests.pinnedTools(), in: folder,
            prefix: """
                from yt_dlp.extractor.generic import GenericIE
                def extract(self, url):
                    return {'_type':'playlist', 'id':'root', 'title':'Root', 'webpage_url':url, 'entries':[
                        {'_type':'playlist', 'id':str(g), 'title':'Group', 'extractor':'generic',
                         'extractor_key':'Generic', 'entries':[
                            {'id':f'{g}-{i}', 'title':'Video', 'webpage_url':url,
                             'url':'https://example.com/file.mp4', 'ext':'mp4'} for i in (1,2)
                         ]} for g in (1,2)]}
                GenericIE._real_extract = extract
                """)
        let page = try #require(URL(string: "https://example.com/nested"))
        let result = try await MediaDownloader(tools: tools).analyze(urls: [page])
        let nested = try #require(result.sources.first { $0.id.hasSuffix("#2-1") })
        let position = try #require(nested.playlistIndex)
        let arguments =
            MediaDownloader.toolArguments(tools, playlistParents: nested.playlistParents)
            + [
                "--simulate", "--print", "id", "--yes-playlist", "--playlist-items", String(position),
                "--", nested.resolverPage.absoluteString,
            ]
        let selected = try await MediaToolProcess().run(
            executable: tools.python, arguments: arguments, directory: folder, tools: tools)
        #expect(String(decoding: selected.stdout, as: UTF8.self) == "2-1\n")
    }

    @Test func transferFiltersMatchSpecialIDsInPinnedYTDLP() async throws {
        struct FilterCase: Encodable {
            let id: String
            let filters: [String]
        }
        let identifiers = ["sm9", "1173108780", "a&b", "a'b", "a\\'b", "a\nb"]
        let encoded = try JSONEncoder().encode(
            identifiers.map { FilterCase(id: $0, filters: MediaDownloader.transferFilters(identifier: $0)) })
        let output = try await MediaDownloadPolicyTests.python(
            """
            import json, sys
            from yt_dlp.utils import match_filter_func
            results = []
            for entry in json.load(open(sys.argv[1])):
                filters = [entry['filters'][1], entry['filters'][3]]
                matcher = match_filter_func(filters)
                tid = entry['id']
                results.append([
                    matcher({'id': tid, 'is_live': False, 'has_drm': False}) is None,
                    matcher({'id': tid + 'x', 'is_live': False, 'has_drm': False}) is not None,
                ])
            print(json.dumps(results))
            """, ["input.json"], input: encoded, tools: try MediaDownloadPolicyTests.pinnedTools())
        let matched = try JSONDecoder().decode([[Bool]].self, from: Data(output.utf8))
        #expect(matched == Array(repeating: [true, true], count: identifiers.count))
    }

    @Test func subtitleValidationAcceptsTabHeaderAndCRLineEndings() throws {
        let folder = try TestVolume.makeFolder()
        let subtitle = folder.appending(path: "captions.vtt")
        try Data("WEBVTT\tTitle\r\r00:00:01.000 --> 00:00:02.000\rCaption\r".utf8).write(to: subtitle)
        try DownloadSubtitles.validate(subtitle)
    }

    @Test func thumbnailRedirectsRefuseCredentialedTargets() async throws {
        let folder = try TestVolume.makeFolder()
        let pinned = try MediaDownloadPolicyTests.pinnedTools()
        let methods = """
            def do_GET(self):
                    self.send_response(302)
                    self.send_header('Location', f'https://user:secret@images.example.com:{self.server.server_port}/x.png')
                    self.end_headers()
            """
        try await DownloadedMediaRepairTests.serving(folder, tools: pinned, methods: methods) { port in
            let downloader = try MediaDownloader(
                tools: MediaDownloadPolicyTests.wrappedTools(
                    pinned, in: folder,
                    prefix: """
                        import http.client, ipaddress, socket
                        class _Plain(http.client.HTTPConnection):
                            def __init__(self, host, port=None, *, context=None, **named):
                                super().__init__(host, port, **named)
                        http.client.HTTPSConnection = _Plain
                        socket.getaddrinfo = lambda host, port, *rest, **named: [
                            (socket.AF_INET, socket.SOCK_STREAM, 6, '', ('127.0.0.1', port))]
                        _network = ipaddress.ip_network
                        ipaddress.ip_network = lambda block, *rest: _network(
                            '255.255.255.255/32' if block == '127.0.0.0/8' else block, *rest)
                        """))
            await #expect(throws: EngineError.self) {
                _ = try await downloader.thumbnail(
                    at: try #require(URL(string: "https://images.example.com:\(port)/thumb.png")))
            }
        }
    }

    private enum StringOrBool: Decodable, Equatable {
        case text(String)
        case flag(Bool)

        init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let flag = try? container.decode(Bool.self) {
                self = .flag(flag)
            } else {
                self = .text(try container.decode(String.self))
            }
        }
    }
}
