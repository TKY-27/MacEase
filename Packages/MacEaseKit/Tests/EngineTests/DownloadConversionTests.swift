import AVFoundation
import Foundation
import Synchronization
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct DownloadConversionTests {
    @Test func videoRangesAreValidatedBeforeTransfer() throws {
        let downloader = try MediaDownloader(tools: MediaDownloadPolicyTests.pinnedTools())
        let folder = try TestVolume.makeFolder()
        let page = try #require(URL(string: "https://media.invalid/movie"))
        let subtitle = MediaSubtitle(language: "en", automatic: false)
        let source = MediaSource(
            id: "movie", webpageURL: page, title: "Movie", duration: 10, resolutions: [],
            subtitles: [subtitle], isPlaylistEntry: false)
        let nine = (0..<9).map { Double($0)..<Double($0 + 1) }
        let invalid: [[Range<Double>]] = [
            [-1..<1], [0..<Double.infinity], [0..<0.099], [9..<11], [0..<2, 1..<3], [2..<3, 0..<1], nine,
        ]
        var selections = invalid.map { MediaDownloadSelection(source: source, format: .mp4, videoRanges: $0) }
        selections.append(.init(source: source, format: .source, videoRanges: [0..<1]))
        selections.append(.init(source: source, format: .mov, videoRanges: [0..<1]))
        selections.append(.init(source: source, format: .mp4, subtitle: subtitle, videoRanges: [0..<1]))
        for selection in selections {
            #expect(throws: EngineError.invalidInput(.invalidNumericParameter)) {
                try downloader.makeBatch(.init(destination: folder, selections: [selection]))
            }
        }
        let valid = MediaDownloadSelection(source: source, format: .mp4, videoRanges: Array(nine.prefix(8)))
        _ = try downloader.makeBatch(.init(destination: folder, selections: [valid]))
    }

    @Test(arguments: ["embedded", "donor", "silent"])
    func videoRangesSaveOnlySelectedFramesAndRejectShortSources(audio: String) async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let picture =
            "color=gray:s=320x180:r=20:d=2,drawbox=color=white:t=fill:enable='between(n,5,14)',"
            + "drawbox=color=black:t=fill:enable='between(n,25,34)'"
        var arguments = ["-v", "error", "-f", "lavfi", "-i", picture]
        if audio != "silent" {
            arguments += ["-f", "lavfi", "-i", "sine=d=2:r=48000,volume=0:enable='lt(t,1)'"]
        }
        arguments += ["-map", "0:v", "-c:v", "mpeg4"]
        if audio == "embedded" { arguments += ["-map", "1:a", "-c:a", "aac"] }
        arguments.append("movie.mp4")
        if audio == "donor" { arguments += ["-map", "1:a", "-c:a", "aac", "sound.m4a"] }
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg, arguments: arguments, directory: folder, tools: tools)
        let wrapped = try MediaDownloadPolicyTests.wrappedTools(
            tools, in: folder,
            prefix: """
                import json, shutil, sys
                receipt = dict(id='movie', title='Movie', webpage_url='https://media.invalid/movie', duration=3)
                shutil.copyfile('\(folder.path)/movie.mp4', 'download.mp4')
                if '\(audio)' == 'donor':
                    shutil.copyfile('\(folder.path)/sound.m4a', 'download.m4a')
                    receipt['macease_components'] = ['download.mp4', 'download.m4a']
                with open('selected.json', 'w') as output:
                    json.dump(receipt, output)
                sys.exit(0)
                """)
        let page = try #require(URL(string: "https://media.invalid/movie"))
        let source = MediaSource(
            id: page.absoluteString + "#movie", webpageURL: page, title: "Movie", duration: 3,
            resolutions: [], subtitles: [], isPlaylistEntry: false)
        let destination = folder.appending(path: "saved", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let request = MediaDownloadRequest(
            destination: destination,
            selections: [
                .init(source: source, format: .mp4, videoRanges: [0.25..<0.75, 1.25..<1.75]),
                .init(source: source, format: .mp4, videoRanges: [1.5..<2.5]),
            ])
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let batch = try MediaDownloader(tools: wrapped).makeBatch(request)
        let result = await engine.run(batch, settings: Settings()) { _ in }
        #expect(result.outcomes.last == .failed(.decodeFailed(MediaDownloader.videoRangesMessage)))
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["Movie.mp4"])
        guard case .succeeded(let outputs, []) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("Video range conversion failed: \(result.outcomes)")
            return
        }
        #expect(request.receipt(at: 0)?.audioCodec == (audio == "silent" ? nil : "aac"))
        let pixels = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: ["-v", "error"] + MediaInputPolicy.input(saved) + [
                "-map", "0:v", "-vf", "scale=1:1,format=gray", "-fps_mode", "passthrough", "-f", "rawvideo", "-",
            ], directory: folder, tools: tools
        ).stdout
        try #require(pixels.count == 20)
        #expect(pixels.prefix(10).allSatisfy { $0 > 220 })
        #expect(pixels.suffix(10).allSatisfy { $0 < 30 })
        if audio != "silent" {
            let samples = try await MediaToolProcess().run(
                executable: tools.ffmpeg,
                arguments: ["-v", "error"] + MediaInputPolicy.input(saved) + [
                    "-map", "0:a", "-ar", "8000", "-ac", "1", "-f", "u8", "-",
                ], directory: folder, tools: tools
            ).stdout
            #expect(abs(samples.count - 8_000) < 200)
            #expect(samples.prefix(3_800).allSatisfy { abs(Int($0) - 128) < 4 })
            #expect(samples.suffix(3_800).contains { abs(Int($0) - 128) > 8 })
        }
        guard audio == "donor" else { return }
        let rounded = MediaSource(
            id: source.id, webpageURL: page, title: "Movie", duration: 2.02, resolutions: [], subtitles: [],
            isPlaylistEntry: false)
        let tail = MediaDownloadSelection(
            source: rounded, format: .mp4, customName: "Tail", videoRanges: [1..<2.02])
        let tailRequest = MediaDownloadRequest(destination: destination, selections: [tail])
        let kept = await engine.run(try MediaDownloader(tools: wrapped).makeBatch(tailRequest), settings: Settings()) {
            _ in
        }
        guard case .succeeded(let tailOutputs, []) = kept.outcomes.first else {
            Issue.record("Rounded end rejected: \(kept.outcomes)")
            return
        }
        #expect(tailOutputs.map(\.lastPathComponent) == ["Tail.mp4"])
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=d=0.5:r=48000", "-c:a", "aac", "sound.m4a"],
            directory: folder, tools: tools)
        let short = await engine.run(try MediaDownloader(tools: wrapped).makeBatch(tailRequest), settings: Settings()) {
            _ in
        }
        #expect(short.outcomes == [.failed(.decodeFailed(MediaDownloader.videoRangesMessage))])
    }

    @Test(arguments: [false, true])
    func verificationReusesOnlyTheCurrentMediaProbe(needsRepair: Bool) async throws {
        let folder = try TestVolume.makeFolder()
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let wrapped = try MediaDownloadPolicyTests.wrappedTools(tools, in: TestVolume.makeFolder(), prefix: "")
        let log = folder.appending(path: "probes.log")
        let wrapper = """
            #!/bin/sh
            echo "$*" >> '\(log.path)'
            exec '\(tools.ffprobe.path)' "$@"
            """
        try FileManager.default.removeItem(at: wrapped.ffprobe)
        try Data(wrapper.utf8).write(to: wrapped.ffprobe)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapped.ffprobe.path)
        func streamProbes() throws -> [Substring] {
            try String(contentsOf: log, encoding: .utf8).split(separator: "\n").filter { !$0.contains("-show_packets") }
        }

        let name = needsRepair ? "h264-empty-nal-tail" : "ffmpeg-h264-aac"
        let source = try #require(Bundle.module.url(forResource: name, withExtension: "mp4", subdirectory: "Resources"))
        let output = folder.appending(path: "download.mp4")
        try FileManager.default.copyItem(at: source, to: output)
        let original = try FileStamp(of: output, includingIdentity: true)
        let staged = StagedFile(
            url: output, name: output.lastPathComponent, check: .downloadedMedia(wrapped, duration: nil))
        var file = staged
        let probe = try #require(try await file.verifyDownload(in: folder) { _ in })
        let stamp = try #require(file.verifiedDownload?.file)
        #expect(stamp.matchesIdentity(output.path))
        #expect(original.matchesIdentity(output.path) == !needsRepair)
        #expect(probe.streams.map(\.codecType) == ["video", "audio"])
        #expect(probe.streams.map(\.codecName) == ["h264", "aac"])
        #expect(probe.primaryVideo?.dimensions == MediaVideoDimensions(width: 160, height: 96))
        #expect(probe.primaryVideo?.packets == (needsRepair ? nil : "48"))
        let repeated = try await file.verifyDownload(in: folder) { _ in }
        #expect(repeated == nil)
        let calls = try streamProbes()
        #expect(calls.count == (needsRepair ? 2 : 1))
        #expect(calls.allSatisfy { !$0.contains("format_tags") })
        #expect(calls.first?.contains("-count_packets") == true)
        #expect(calls.last?.contains("-count_packets") == !needsRepair)

        let audio = try #require(
            Bundle.module.url(forResource: "ffmpeg-aac-40-center", withExtension: "m4a", subdirectory: "Resources"))
        try Data(contentsOf: audio).write(to: output, options: .atomic)
        #expect(!stamp.matchesIdentity(output.path))
        var next = staged
        let replacement = try #require(try await next.verifyDownload(in: folder) { _ in })
        #expect(replacement.streams.map(\.codecType) == ["audio"])
        #expect(next.verifiedDownload?.file.matchesIdentity(output.path) == true)
        #expect(try streamProbes().count == calls.count + 1)

        if !needsRepair {
            let movie = folder.appending(path: "movie.mp4")
            try FileManager.default.copyItem(at: source, to: movie)
            let (_, _, receipt) = try await download(movie, as: .source, tools: wrapped)
            #expect(receipt?.dimensions == MediaVideoDimensions(width: 160, height: 96))
            #expect(receipt?.videoCodec == "h264")
            #expect(receipt?.audioCodec == "aac")
            let downloadProbes = try streamProbes().dropFirst(calls.count + 1)
            #expect(downloadProbes.last?.contains("-count_packets") == true)
            #expect(downloadProbes.allSatisfy { !$0.contains("format_tags") })
        }
    }

    @Test(arguments: ["progressive", "late", "damaged"])
    func explicitMP4KeepsOnlyVerifiedProgressiveFiles(layout: String) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let fixture = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources"))
        let source = folder.appending(path: "movie.mp4")
        if layout == "late" {
            _ = try await MediaToolProcess().run(
                executable: tools.ffmpeg, arguments: ["-v", "error", "-i", fixture.path, "-c", "copy", source.path],
                directory: folder, tools: tools)
        } else {
            var data = try Data(contentsOf: fixture)
            if layout == "damaged" {
                let listing = try await MediaToolProcess().run(
                    executable: tools.ffprobe,
                    arguments: [
                        "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1", "-show_entries",
                        "packet=pos", "-of", "csv=p=0", fixture.path,
                    ], directory: folder, tools: tools)
                let offset = try #require(
                    Int(String(decoding: listing.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                )
                data.replaceSubrange(offset..<(offset + 4), with: [255, 255, 255, 255])
            }
            try data.write(to: source)
        }
        let (result, destination, receipt) = try await download(source, as: .mp4, tools: tools)
        if layout == "damaged" {
            guard case .failed(.decodeFailed) = result.outcomes.first else {
                Issue.record("Corrupt video escaped verification: \(result.outcomes)")
                return
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
            return
        }
        guard case .succeeded(let outputs, []) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("Explicit MP4 failed: \(result.outcomes)")
            return
        }
        let original = try Data(contentsOf: source)
        let output = try Data(contentsOf: saved)
        #expect((output == original) == (layout == "progressive"))
        let movie = try #require(output.range(of: Data("moov".utf8)))
        let media = try #require(output.range(of: Data("mdat".utf8)))
        #expect(movie.upperBound < media.lowerBound)
        #expect(receipt?.videoCodec == "h264")
        #expect(receipt?.audioCodec == "aac")
    }

    @Test(arguments: ["mkv", "mp4"])
    func largeTagsDoNotOverflowVerification(suffix: String) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let movie = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources"))
        let source = folder.appending(path: "source." + suffix)
        let metadata = folder.appending(path: "tags.txt")
        let value = String(repeating: "x", count: 11 * 1_024 * 1_024)
        try ";FFMETADATA1\none=\(value)\ntwo=\(value)\nthree=\(value)\n".write(
            to: metadata, atomically: false, encoding: .utf8)
        var arguments = ["-v", "error", "-i", movie.path, "-i", metadata.path]
        let copy = ["-map", "0", "-map_metadata", "1", "-c", "copy"]
        let expected: URL
        if suffix == "mp4" {
            expected = folder.appending(path: "expected.mp4")
            let tracks = copy + ["-map", "0:a", "-movflags", "+use_metadata_tags"]
            arguments += tracks + ["-disposition:a:0", "0", "-disposition:a:1", "default", source.path]
            arguments += tracks + ["-disposition:a:0", "default", "-disposition:a:1", "0", expected.path]
        } else {
            expected = source
            arguments += copy + [source.path]
        }
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg, arguments: arguments, directory: folder, tools: tools)
        let size = try #require(try FileStamp(of: source).size)
        try #require(size > 33 * 1_024 * 1_024)
        if suffix == "mp4" {
            try #require(!FileManager.default.contentsEqual(atPath: source.path, andPath: expected.path))
        }
        let (result, _, receipt) = try await download(source, as: .source, tools: tools)
        guard case .succeeded(let outputs, []) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("Large-tag download failed: \(result.outcomes)")
            return
        }
        #expect(FileManager.default.contentsEqual(atPath: expected.path, andPath: saved.path))
        #expect(receipt?.dimensions == MediaVideoDimensions(width: 160, height: 96))
        #expect(receipt?.videoCodec == "h264")
        #expect(receipt?.audioCodec == "aac")
    }

    @Test func originalAudioDefaultRepairRejectsLostQuickTimeTags() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let movie = try #require(
            Bundle.module.url(forResource: "h264-empty-nal-tail", withExtension: "mp4", subdirectory: "Resources"))
        let source = folder.appending(path: "source.mp4")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-i", movie.path, "-map", "0", "-map", "0:a", "-c", "copy",
                "-disposition:a:0", "0", "-disposition:a:1", "default",
                "-metadata", "com.apple.quicktime.author=Camera operator", "-movflags", "+use_metadata_tags",
                source.path,
            ], directory: folder, tools: tools)
        let (result, destination, _) = try await download(source, as: .source, tools: tools)
        #expect(result.outcomes == [.failed(.decodeFailed("The remuxed media is incomplete"))])
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    @Test func postVideoAndAudioOnlyUseTheEmbeddedTone() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let post = folder.appending(path: "post.mp4")
        let catalog = folder.appending(path: "music.mp3")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=d=1:s=320x180",
                "-f", "lavfi", "-i", "sine=f=440:d=1", "-f", "lavfi", "-i", "sine=f=880:d=1",
                "-map", "0:v", "-map", "1:a", "-c:v", "mpeg4", "-c:a", "aac", post.path,
                "-map", "2:a", "-c:a", "libmp3lame", catalog.path,
                "-map", "0:v", "-c:v", "hevc_videotoolbox", "-tag:v", "hev1", folder.appending(path: "hd.mp4").path,
            ], directory: folder, tools: tools)
        let expected = try await audioHash(post, tools: tools)
        #expect(try await audioHash(catalog, tools: tools) != expected)
        try await DownloadedMediaRepairTests.serving(folder, tools: tools) { port in
            let wrapped = try MediaDownloadPolicyTests.wrappedTools(
                tools, in: folder,
                prefix: """
                    import ipaddress
                    from yt_dlp.extractor.generic import GenericIE
                    _network = ipaddress.ip_network
                    ipaddress.ip_network = lambda block, *rest: _network(
                        '255.255.255.255/32' if block == '127.0.0.0/8' else block, *rest)
                    def extract(self, url):
                        base = 'http://127.1:\(port)/'
                        formats = [
                            dict(format_id='audio', url=base+'music.mp3', ext='mp3', vcodec='none', acodec='mp3'),
                            dict(format_id='play', url=base+'post.mp4', ext='mp4', vcodec='mpeg4', acodec='aac', height=180)]
                        if url.endswith('/split'):
                            formats.append(dict(format_id='bytevc1', url=base+'hd.mp4', ext='mp4',
                                                vcodec='hevc', acodec='none', height=1080))
                        return dict(id='post', title='Post', extractor_key='TikTok', formats=formats)
                    GenericIE._real_extract = extract
                    """)
            let downloader = try MediaDownloader(tools: wrapped)
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            for path in ["muxed", "split"] {
                let page = try #require(URL(string: "https://short.invalid/" + path))
                let selected = try #require(try await downloader.analyze(urls: [page]).sources.first)
                let request = MediaDownloadRequest(
                    destination: folder, selections: [.init(source: selected), .init(source: selected, format: .audio)])
                let result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
                try #require(result.outcomes.count == 2)
                for (index, outcome) in result.outcomes.enumerated() {
                    guard case .succeeded(let outputs, _) = outcome, let output = outputs.first else {
                        Issue.record("Failed \(path) track \(index): \(outcome)")
                        return
                    }
                    #expect(output.pathExtension == (index == 0 ? "mp4" : "m4a"))
                    #expect(try await audioHash(output, tools: tools) == expected)
                    let types = try await streamFields(output, tools: tools, fields: "codec_type")
                    #expect(types.filter { $0 == "codec_type=video" }.count == (index == 0 ? 1 : 0))
                    #expect(types.filter { $0 == "codec_type=audio" }.count == 1)
                    if path == "split", index == 0 {
                        let fields = try await streamFields(output, tools: tools)
                        #expect(fields.contains("codec_name=hevc"))
                        #expect(fields.contains("codec_tag_string=hvc1"))
                    }
                }
            }
        }
    }

    @Test func splitInputsKeepExtrasOrWaitForConsent() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let movie = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources"))
        let captions = folder.appending(path: "line.srt")
        try Data("1\n00:00:00,000 --> 00:00:00,500\nHello\n".utf8).write(to: captions)
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-i", movie.path, "-i", captions.path,
                "-f", "lavfi", "-i", "testsrc2=s=64x48:d=1", "-f", "lavfi", "-i", "sine=f=880:d=1",
                "-map", "0:v", "-map", "1:s", "-c:v", "copy", "-c:s", "mov_text", "picture.mp4",
                "-map", "2:v", "-map", "0:a", "-map", "3:a", "-c:v", "mpeg4", "-c:a", "aac",
                "-attach", captions.path, "-metadata:s:t:0", "mimetype=text/plain", "donor.mkv",
            ], directory: folder, tools: tools)
        try await DownloadedMediaRepairTests.serving(folder, tools: tools) { port in
            let wrapped = try MediaDownloadPolicyTests.wrappedTools(
                tools, in: folder,
                prefix: """
                    import ipaddress
                    from yt_dlp.extractor.generic import GenericIE
                    _network = ipaddress.ip_network
                    ipaddress.ip_network = lambda block, *rest: _network(
                        '255.255.255.255/32' if block == '127.0.0.0/8' else block, *rest)
                    def extract(self, url):
                        base = 'http://127.1:\(port)/'
                        return dict(id='split', title='Split', formats=[
                            dict(format_id='picture', url=base+'picture.mp4', ext='mp4', height=1080,
                                 vcodec='avc1', acodec='none'),
                            dict(format_id='donor', url=base+'donor.mkv', ext='mkv', height=48,
                                 vcodec='mpeg4', acodec='aac')])
                    GenericIE._real_extract = extract
                    """)
            let downloader = try MediaDownloader(tools: wrapped)
            let page = try #require(URL(string: "https://media.invalid/split"))
            let selected = try #require(try await downloader.analyze(urls: [page]).sources.first)
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            let request = MediaDownloadRequest(
                destination: folder,
                selections: [MediaDownloadFormat.source, .mkv, .mp4, .webm, .mp3].map {
                    MediaDownloadSelection(source: selected, format: $0)
                })
            let held = Mutex<[Int: WorkItem]>([:])
            let batch = try downloader.makeBatch(request) { index, work in held.withLock { $0[index] = work } }
            let outcome = await engine.run(batch, settings: Settings()) { _ in }
            for index in [0, 1] {
                guard case .succeeded(let outputs, []) = outcome.outcomes[index], let saved = outputs.first else {
                    Issue.record("Lossless merge failed: \(outcome.outcomes[index])")
                    return
                }
                #expect(saved.pathExtension == "mkv")
                let kinds = try await streamFields(saved, tools: tools, fields: "codec_type")
                #expect(
                    kinds.filter { $0.hasPrefix("codec_type=") } == [
                        "codec_type=video", "codec_type=audio", "codec_type=audio", "codec_type=subtitle",
                        "codec_type=attachment",
                    ])
            }
            let losses: [UnpreservedStream] = [.audio, .subtitle, .attachment]
            for index in [2, 3] {
                #expect(outcome.outcomes[index] == .failed(.invalidInput(.unpreservedStreams(losses))))
                #expect(request.receipt(at: index) == nil)
                let work = try #require(held.withLock { $0[index] })
                #expect(work.inputs.count == 2)
                #expect(work.inputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
            }
            #expect(request.receipt(at: 4)?.audioCodec == "mp3")
            #expect(request.receipt(at: 4)?.videoCodec == nil)
            var automatic = Settings()
            automatic.unpreservedStreams = .omitFromNewFiles
            let direct = MediaDownloadRequest(destination: folder, selections: [request.selections[2]])
            let omitted = await engine.run(try downloader.makeBatch(direct), settings: automatic) { _ in }
            guard case .succeeded(_, let warnings) = omitted.outcomes.first else {
                Issue.record("Automatic omission failed: \(omitted.outcomes)")
                return
            }
            #expect(warnings == [.streamsOmitted(losses)])
            try FileManager.default.removeItem(at: wrapped.python)
            let resumed = Batch(
                operation: .folderDownloadMedia,
                items: try [2, 3].map { index in
                    try #require(held.withLock { $0[index] })
                })
            let result = await engine.run(resumed, settings: Settings()) { _ in }
            for outcome in result.outcomes {
                guard case .succeeded(let outputs, let warnings) = outcome, let saved = outputs.first else {
                    Issue.record("Consent failed: \(outcome)")
                    return
                }
                #expect(warnings == [.streamsOmitted(losses)])
                let kinds = try await streamFields(saved, tools: tools, fields: "codec_type")
                #expect(kinds.filter { $0.hasPrefix("codec_type=") } == ["codec_type=video", "codec_type=audio"])
            }
            #expect(request.receipt(at: 2)?.videoCodec == "h264")
            #expect(request.receipt(at: 3)?.videoCodec == "vp9")
        }
    }

    @Test func originalPlaybackMatchesAudioOnlyAndPreservesTrackRoles() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source.mkv")
        let chapter = ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=900\ntitle=Intro\n"
        try Data(chapter.utf8).write(to: folder.appending(path: "chapter.txt"))
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:d=1",
                "-f", "lavfi", "-i", "sine=f=440:d=1", "-f", "lavfi", "-i", "sine=f=880:d=1",
                "-i", "chapter.txt", "-map", "0:v", "-map", "1:a", "-map", "2:a", "-map_chapters", "3",
                "-c:v", "mpeg4", "-c:a", "flac", "-disposition:a:0", "original+visual_impaired",
                "-disposition:a:1", "default+comment+hearing_impaired", "-metadata", "title=Two tones",
                "-attach", "chapter.txt", "-metadata:s:t:0", "mimetype=text/plain", source.path,
            ], directory: folder, tools: tools)
        func dispositions(_ file: URL) async throws -> [String] {
            let result = try await MediaToolProcess().run(
                executable: tools.ffprobe,
                arguments: [
                    "-v", "error", "-select_streams", "a", "-show_entries",
                    "stream_disposition=default,original,comment,hearing_impaired,visual_impaired",
                    "-of", "csv=p=0", file.path,
                ], directory: folder, tools: tools)
            return String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").map(String.init)
        }
        try #require(try await dispositions(source) == ["0,1,0,0,1", "1,0,1,1,0"])
        let expected = try await audioHash(source, tools: tools, codec: "pcm_s16le")
        try #require(try await playback(source, tools: tools) != expected)
        let (result, _, _) = try await download(source, as: .audio, tools: tools, additionalFormats: [.source, .mkv])
        try #require(result.outcomes.count == 3)
        guard case .succeeded(let audio, []) = result.outcomes.first, let selected = audio.first else {
            Issue.record("Audio Only failed: \(result.outcomes)")
            return
        }
        let selectedPCM = try await playback(selected, tools: tools)
        #expect(selectedPCM == expected)
        for outcome in result.outcomes.dropFirst() {
            guard case .succeeded(let outputs, []) = outcome, let saved = outputs.first else {
                Issue.record("Video remux failed: \(outcome)")
                return
            }
            #expect(try await dispositions(saved) == ["1,1,0,0,1", "0,0,1,1,0"])
            #expect(try await playback(saved, tools: tools) == selectedPCM)
            let fields = try await streamFields(
                saved, tools: tools, fields: "codec_type:format_tags=title:chapter_tags=title")
            #expect(fields.contains("codec_type=attachment"))
            #expect(fields.contains("TAG:title=Two tones"))
            #expect(fields.contains("TAG:title=Intro"))
        }
    }

    @Test(arguments: [("ts", false), ("mp4", true), ("mov", true), ("mp4", false), ("m4v", false)])
    func originalVideoKeepsAncillaryTracksAndQuickTimeTags(suffix: String, timecode: Bool) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source." + suffix)
        let author = "com.apple.quicktime.author=Camera operator"
        let location = "com.apple.quicktime.location.ISO6709=+35.0000+139.0000/"
        var arguments = [
            "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:d=1",
            "-f", "lavfi", "-i", "sine=f=440:d=1", "-f", "lavfi", "-i", "sine=f=880:d=1",
        ]
        if suffix == "ts" {
            try Data("private payload".utf8).write(to: folder.appending(path: "payload.bin"))
            arguments += ["-f", "data", "-i", "payload.bin"]
        }
        arguments += ["-map", "0:v", "-map", "1:a", "-map", "2:a"]
        if suffix == "ts" {
            arguments += ["-map", "3:d", "-c:v", "mpeg2video", "-c:a", "mp2", "-c:d", "copy", "-bsf:d", "setts=ts=0"]
        } else {
            arguments += [
                "-c:v", "mpeg4", "-c:a", "aac", "-disposition:a:0", "0", "-disposition:a:1", "default",
                "-metadata", author, "-metadata", location, "-movflags", "+use_metadata_tags",
            ]
            if timecode { arguments += ["-timecode", "01:02:03:04"] }
        }
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg, arguments: arguments + [source.path], directory: folder, tools: tools)
        let fields =
            "codec_type,codec_name,codec_tag_string:stream_tags=timecode:format_tags=com.apple.quicktime.author,com.apple.quicktime.location.ISO6709"
        let original = try await streamFields(source, tools: tools, fields: fields)
        let expected = try await audioHash(source, tools: tools, codec: "pcm_s16le")
        if suffix == "ts" {
            try #require(original.contains("codec_name=bin_data"))
        } else {
            try #require(original.contains("TAG:" + author) && original.contains("TAG:" + location))
            try #require(try await playback(source, tools: tools) != expected)
            if timecode {
                try #require(
                    original.contains("codec_tag_string=tmcd") && original.contains("TAG:timecode=01:02:03:04"))
            }
        }
        let (result, _, _) = try await download(source, as: .source, tools: tools, additionalFormats: [.audio])
        try #require(result.outcomes.count == 2)
        guard case .succeeded(let video, []) = result.outcomes[0], let saved = video.first,
            case .succeeded(let audio, []) = result.outcomes[1], let selected = audio.first
        else {
            Issue.record("Original download failed: \(result.outcomes)")
            return
        }
        #expect(saved.pathExtension == (timecode ? "mov" : suffix))
        #expect(try await streamFields(saved, tools: tools, fields: fields) == original)
        if suffix == "ts" { #expect(try Data(contentsOf: saved) == Data(contentsOf: source)) }
        #expect(try await playback(selected, tools: tools) == expected)
        #expect(try await playback(saved, tools: tools) == expected)
    }

    @Test(arguments: [("mp4", true, false), ("mp4", false, true), ("mp4", true, true), ("mov", true, true)])
    func originalQuickTimePlaybackPreservesChaptersAndArtwork(suffix: String, chapters: Bool, cover: Bool) async throws
    {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source." + suffix)
        let author = "com.apple.quicktime.author=Camera operator"
        let location = "com.apple.quicktime.location.ISO6709=+35.0000+139.0000/"
        let combined = chapters && cover
        var arguments = [
            "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:d=1",
            "-f", "lavfi", "-i", "sine=f=440:d=1", "-f", "lavfi", "-i", "sine=f=880:d=1",
            "-f", "lavfi", "-i", "color=c=yellow:s=64x64:r=1:d=1",
        ]
        if chapters {
            let chapter = ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=900\ntitle=Intro\n"
            try Data(chapter.utf8).write(to: folder.appending(path: "chapter.txt"))
            arguments += ["-i", "chapter.txt"]
        }
        arguments += [
            "-map", "0:v", "-map", "1:a", "-map", "2:a", "-c:v:0", "mpeg4", "-c:a", "aac",
            "-disposition:a:0", "0", "-disposition:a:1", "default",
        ]
        if chapters { arguments += ["-map_chapters", "4"] }
        if combined {
            arguments += [
                "-metadata", author, "-metadata", location, "-movflags", "+use_metadata_tags",
                "-timecode", "01:02:03:04", source.path, "-map_chapters", "-1",
            ]
        }
        if cover {
            let picture = combined ? "v:0" : "v:1"
            arguments += ["-map", "3:v", "-c:" + picture, "png", "-disposition:" + picture, "attached_pic"]
        }
        arguments.append(combined ? "cover.mp4" : source.path)
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg, arguments: arguments, directory: folder, tools: tools)
        if combined {
            // FFmpeg writes either mdta or covr.
            let artwork = try Data(contentsOf: folder.appending(path: "cover.mp4"))
            let metadata = try #require(artwork.range(of: Data("meta".utf8))).lowerBound - 4
            var movie = try Data(contentsOf: source)
            let size = try #require(movie.range(of: Data("moov".utf8))).lowerBound - 4
            movie.append(artwork[metadata...])
            let length = UInt32(movie.count - size).bigEndian
            movie.replaceSubrange(size..<(size + 4), with: withUnsafeBytes(of: length, Array.init))
            try movie.write(to: source)
        }
        let fields =
            "codec_type,codec_name,codec_tag_string:stream_disposition=attached_pic:stream_tags=timecode"
            + ":format_tags:chapter=id,start,end:chapter_tags=title"
        let original = try await streamFields(source, tools: tools, fields: fields)
        if chapters { try #require(original.contains("codec_tag_string=text") && original.contains("TAG:title=Intro")) }
        if cover {
            try #require(original.contains("codec_name=png") && original.contains("DISPOSITION:attached_pic=1"))
        }
        if combined {
            try #require(original.contains("TAG:" + author) && original.contains("TAG:" + location))
            try #require(original.contains("codec_tag_string=tmcd") && original.contains("TAG:timecode=01:02:03:04"))
        }
        let expected = try await audioHash(source, tools: tools, codec: "pcm_s16le")
        try #require(try await playback(source, tools: tools) != expected)
        let (result, _, _) = try await download(source, as: .source, tools: tools, additionalFormats: [.audio])
        try #require(result.outcomes.count == 2)
        guard case .succeeded(let video, []) = result.outcomes[0], let saved = video.first,
            case .succeeded(let audio, []) = result.outcomes[1], let selected = audio.first
        else {
            Issue.record("Original download failed: \(result.outcomes)")
            return
        }
        #expect(try await streamFields(saved, tools: tools, fields: fields) == original)
        #expect(try await playback(selected, tools: tools) == expected)
        #expect(try await playback(saved, tools: tools) == expected)
        let before = try Data(contentsOf: source)
        let after = try Data(contentsOf: saved)
        #expect(before.count == after.count)
        #expect(zip(before, after).compactMap { $0 == $1 ? nil : $0 ^ $1 } == [1, 1])
    }

    @Test func splitMergeMakesOnlyTheSelectedAudioDefault() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let picture = folder.appending(path: "picture.mp4")
        let donor = folder.appending(path: "donor.webm")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:d=1",
                "-f", "lavfi", "-i", "sine=f=440:d=1", "-f", "lavfi", "-i", "sine=f=880:r=48000:d=1",
                "-map", "0:v", "-map", "1:a", "-c:v", "mpeg4", "-c:a", "aac", "-disposition:a:0", "default",
                picture.path, "-map", "2:a", "-c:a", "libopus", "-disposition:a:0", "0", donor.path,
            ], directory: folder, tools: tools)
        func tracks(_ file: URL) async throws -> [String] {
            let result = try await MediaToolProcess().run(
                executable: tools.ffprobe,
                arguments: [
                    "-v", "error", "-select_streams", "a", "-show_entries",
                    "stream=codec_name:stream_disposition=default",
                    "-of", "csv=p=0", file.path,
                ], directory: folder, tools: tools)
            return String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").map(String.init)
        }
        try #require(try await tracks(picture) == ["aac,1"])
        try #require(try await tracks(donor) == ["opus,0"])
        let result = try await splitDownload(donor, formats: [.audio, .source, .mkv], tools: tools)
        try #require(result.outcomes.count == 3)
        guard case .succeeded(let audio, []) = result.outcomes.first, let selected = audio.first else {
            Issue.record("Audio Only failed: \(result.outcomes)")
            return
        }
        #expect(selected.pathExtension == "opus")
        let expected = try await audioHash(selected, tools: tools, codec: "pcm_s16le")
        for outcome in result.outcomes.dropFirst() {
            guard case .succeeded(let outputs, []) = outcome, let saved = outputs.first else {
                Issue.record("Audio merge failed: \(outcome)")
                return
            }
            #expect(try await tracks(saved) == ["opus,1", "aac,0"])
            #expect(try await audioHash(saved, tools: tools, codec: "pcm_s16le") == expected)
        }
    }

    @Test func splitMergeRequiresConsentForTransportStreamData() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let donor = folder.appending(path: "donor.ts")
        try Data("private payload".utf8).write(to: folder.appending(path: "payload.bin"))
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:d=1",
                "-f", "lavfi", "-i", "sine=d=1", "-f", "data", "-i", "payload.bin",
                "-map", "0:v", "-c:v", "mpeg4", "picture.mp4",
                "-map", "1:a", "-map", "2:d", "-c:a", "aac", "-c:d", "copy", "-bsf:d", "setts=ts=0",
                "-f", "mpegts", donor.path,
            ], directory: folder, tools: tools)
        try #require(try await streamFields(donor, tools: tools).contains("codec_name=bin_data"))
        let formats: [MediaDownloadFormat] = [.source, .mkv, .mp4, .mov, .webm]
        let result = try await splitDownload(donor, formats: formats, tools: tools)
        let refusal = ItemOutcome.failed(.invalidInput(.unpreservedStreams([.data])))
        #expect(result.outcomes == Array(repeating: refusal, count: formats.count))
    }

    @Test func splitMergeDisclosesTimecodeAndConflictingChaptersTogether() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let donor = folder.appending(path: "donor.mkv")
        for name in ["Picture", "Sound"] {
            let chapter = ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=900\ntitle=\(name)\n"
            try Data(chapter.utf8).write(to: folder.appending(path: name + ".txt"))
        }
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:d=1",
                "-f", "lavfi", "-i", "sine=d=1", "-i", "Picture.txt", "-i", "Sound.txt",
                "-map", "0:v", "-map_chapters", "2", "-c:v", "mpeg4", "-timecode", "01:02:03:04", "picture.mp4",
                "-map", "1:a", "-map_chapters", "3", "-c:a", "aac", donor.path,
            ], directory: folder, tools: tools)
        let result = try await splitDownload(donor, formats: [.mkv], tools: tools)
        #expect(result.outcomes == [.failed(.invalidInput(.unpreservedStreams([.timecode, .chapter])))])
    }

    @Test func splitMKVRefusesTTMLEvenWithAutomaticOmission() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let donor = folder.appending(path: "donor.mp4")
        try Data("1\n00:00:00,000 --> 00:00:00,500\nHello\n".utf8).write(to: folder.appending(path: "line.srt"))
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:d=1",
                "-f", "lavfi", "-i", "sine=d=1", "-i", "line.srt", "-map", "0:v", "-c:v", "mpeg4", "picture.mp4",
                "-map", "1:a", "-map", "2:s", "-c:a", "aac", "-c:s", "ttml", donor.path,
            ], directory: folder, tools: tools)
        try #require(try await streamFields(donor, tools: tools).contains("codec_name=ttml"))
        var settings = Settings()
        settings.unpreservedStreams = .omitFromNewFiles
        let result = try await splitDownload(donor, formats: [.mkv, .source], tools: tools, settings: settings)
        #expect(result.outcomes.first == .failed(.decodeFailed(MediaDownloader.mkvSubtitleMessage)))
        guard case .succeeded(_, [.streamsOmitted([.subtitle])]) = result.outcomes.last else {
            Issue.record("Original Format omitted TTML without warning: \(result.outcomes)")
            return
        }
    }

    private func splitDownload(
        _ donor: URL, formats: [MediaDownloadFormat], tools: MediaDownloadTools, settings: Settings = Settings()
    ) async throws -> BatchOutcome {
        let folder = donor.deletingLastPathComponent()
        var result: BatchOutcome?
        try await DownloadedMediaRepairTests.serving(folder, tools: tools) { port in
            let wrapped = try MediaDownloadPolicyTests.wrappedTools(
                tools, in: folder,
                prefix: """
                    import ipaddress
                    from yt_dlp.extractor.generic import GenericIE
                    _network = ipaddress.ip_network
                    ipaddress.ip_network = lambda block, *rest: _network(
                        '255.255.255.255/32' if block == '127.0.0.0/8' else block, *rest)
                    def extract(self, url):
                        base = 'http://127.1:\(port)/'
                        opus = '\(donor.pathExtension)' == 'webm'
                        return dict(id='pair', title='Pair', formats=[
                            dict(format_id='picture', url=base+'picture.mp4', ext='mp4', height=180,
                                 vcodec='mpeg4', acodec='aac' if opus else 'none'),
                            dict(format_id='original', url=base+'\(donor.lastPathComponent)', ext='\(donor.pathExtension)',
                                 vcodec='none', acodec='opus' if opus else 'aac', format_note='original')])
                    GenericIE._real_extract = extract
                    """)
            let downloader = try MediaDownloader(tools: wrapped)
            let page = try #require(URL(string: "https://media.invalid/pair"))
            let selected = try #require(try await downloader.analyze(urls: [page]).sources.first)
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            let request = MediaDownloadRequest(
                destination: folder, selections: formats.map { MediaDownloadSelection(source: selected, format: $0) })
            result = await engine.run(try downloader.makeBatch(request), settings: settings) { _ in }
        }
        return try #require(result)
    }

    @Test func mp4NormalizesRepeatedHEVCParametersForQuickTime() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source.mp4")
        let video = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=30:d=1",
                "-c:v", "hevc_videotoolbox", "-g", "10", "-bf", "0", "-f", "hevc", "pipe:1",
            ], directory: folder, tools: tools)
        let elementary = folder.appending(path: "clip.hevc")
        try video.stdout.write(to: elementary)
        let headers = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "hevc", "-i", "clip.hevc", "-c:v", "copy", "-map", "0:V:0",
                "-bsf:v", "filter_units=pass_types=32-34", "-frames:v", "1", "-f", "data", "pipe:1",
            ], directory: folder, tools: tools)
        try #require(!headers.stdout.isEmpty)
        // Only the first keyframe repeats the headers.
        try (headers.stdout + video.stdout).write(to: elementary)
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-r", "30", "-f", "hevc", "-i", "clip.hevc", "-c:v", "copy", "-tag:v", "hev1",
                source.path,
            ], directory: folder, tools: tools)
        let (result, _, _) = try await download(source, as: .mp4, tools: tools)
        guard case .succeeded(let outputs, []) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("HEVC normalization failed: \(result.outcomes)")
            return
        }
        #expect(try await streamFields(saved, tools: tools).contains("codec_tag_string=hvc1"))
        #expect(try await parameterSets(saved, tools: tools).isEmpty)
        let original = try await decodedVideoHash(source, tools: tools)
        #expect(try await decodedVideoHash(saved, tools: tools) == original)
        let asset = AVURLAsset(url: saved)
        let frame = try await AVAssetImageGenerator(asset: asset).image(at: .zero)
        #expect(frame.image.width == 320 && frame.image.height == 180)
    }

    @Test(arguments: ["304x180", "192x108"])
    func mp4KeepsInBandHEVCWhenFrameDimensionsChange(second: String) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source.mp4")
        var elementary = Data()
        for size in ["320x180", second] {
            let part = try await MediaToolProcess().run(
                executable: tools.ffmpeg,
                arguments: [
                    "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=\(size):r=25:d=0.4",
                    "-c:v", "hevc_videotoolbox", "-bf", "0", "-f", "hevc", "pipe:1",
                ], directory: folder, tools: tools)
            elementary.append(part.stdout)
        }
        try elementary.write(to: folder.appending(path: "joined.hevc"))
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-r", "25", "-f", "hevc", "-i", "joined.hevc", "-c:v", "copy", "-tag:v", "hev1",
                source.path,
            ], directory: folder, tools: tools)
        func frameSizes(_ file: URL) async throws -> [String] {
            let frames = try await MediaToolProcess().run(
                executable: tools.ffprobe,
                arguments: [
                    "-v", "error", "-select_streams", "V:0", "-show_entries", "frame=width,height",
                    "-of", "csv=p=0", file.path,
                ], directory: folder, tools: tools)
            return String(decoding: frames.stdout, as: UTF8.self).split(separator: "\n").compactMap { line in
                let fields = line.split(separator: ",")
                guard fields.count >= 2, let width = Int(fields[0]), let height = Int(fields[1]) else { return nil }
                return "\(width)x\(height)"
            }
        }
        let expected = Array(repeating: "320x180", count: 10) + Array(repeating: second, count: 10)
        try #require(try await frameSizes(source) == expected)
        let (result, _, _) = try await download(source, as: .mp4, tools: tools)
        guard case .succeeded(let outputs, []) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("Dynamic HEVC merge failed: \(result.outcomes)")
            return
        }
        #expect(try await streamFields(saved, tools: tools).contains("codec_tag_string=hev1"))
        #expect(try await frameSizes(saved) == expected)
    }

    @Test(arguments: ["hev1", "hdr", "sdr"])
    func mp4PreservesFrameRateAndColorTags(kind: String) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: kind == "hev1" ? "source.mp4" : "source.webm")
        var arguments = ["-v", "error"]
        if kind == "hdr" {
            // Bundled libvpx encodes only eight bits.
            let frame = try #require(
                Data(
                    base64Encoded:
                        "REtJRgAAIABWUDkwQAG0ADwAAAABAAAA/////wAAAAAuAAAAAAAAAAAAAACSSYNCUAn4BZsAHBIODCwAAChh9jAAAGcPXW/////83QH///0jDqKlGbqiMAaA"
                ))
            let ivf = folder.appending(path: "blue.ivf")
            var clip = frame.prefix(32)
            for tick in UInt8(0)..<30 {
                var packet = frame.dropFirst(32)
                packet[packet.startIndex + 4] = tick
                clip.append(packet)
            }
            try clip.write(to: ivf)
            arguments += [
                "-i", ivf.path, "-c:v", "copy",
                "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc",
            ]
        } else {
            arguments += [
                "-f", "lavfi", "-i",
                "testsrc2=d=0.5:s=320x180:r=60,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709",
                "-c:v", kind == "hev1" ? "hevc_videotoolbox" : "libvpx-vp9", "-pix_fmt", "yuv420p",
                "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
            ]
            if kind == "hev1" { arguments += ["-tag:v", "hev1"] }
        }
        if kind == "hev1" {
            _ = try await MediaToolProcess().run(
                executable: tools.ffmpeg, arguments: arguments + ["original.mp4"], directory: folder, tools: tools)
            arguments = [
                "-v", "error", "-i", "original.mp4", "-c:v", "copy", "-bsf:v", "hevc_mp4toannexb", "-tag:v", "hev1",
            ]
        }
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg, arguments: arguments + [source.path], directory: folder, tools: tools)
        let input = try await streamFields(source, tools: tools)
        if kind == "hdr" { #expect(input.contains("pix_fmt=yuv420p10le")) }
        if kind == "hev1" { #expect(input.contains("codec_tag_string=hev1")) }
        let (result, _, receipt) = try await download(source, as: .mp4, tools: tools)
        guard case .succeeded(let outputs, _) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("MP4 conversion failed: \(result.outcomes)")
            return
        }
        let fields = try await streamFields(saved, tools: tools)
        #expect(receipt?.videoCodec == (kind == "sdr" ? "h264" : "hevc"))
        #expect(receipt?.dimensions == MediaVideoDimensions(width: 320, height: 180))
        if kind == "hev1" {
            try #require(try await parameterSets(source, tools: tools) == [32, 33, 34])
            #expect(try await parameterSets(saved, tools: tools).isEmpty)
            let original = try await decodedVideoHash(source, tools: tools)
            #expect(try await decodedVideoHash(saved, tools: tools) == original)
        }
        #expect(fields.contains("avg_frame_rate=60/1"))
        #expect(fields.contains(kind == "sdr" ? "codec_name=h264" : "codec_name=hevc"))
        if kind != "sdr" { #expect(fields.contains("codec_tag_string=hvc1")) }
        if kind == "hdr" {
            #expect(fields.contains("profile=Main 10"))
            #expect(fields.contains("pix_fmt=yuv420p10le"))
            #expect(fields.contains("color_transfer=smpte2084"))
            #expect(fields.contains("color_primaries=bt2020"))
            #expect(fields.contains("color_space=bt2020nc"))
        } else {
            #expect(fields.contains("color_transfer=bt709"))
            #expect(fields.contains("color_primaries=bt709"))
            #expect(fields.contains("color_space=bt709"))
        }
    }

    private func parameterSets(_ file: URL, tools: MediaDownloadTools) async throws -> Set<UInt8> {
        let bytes = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: ["-v", "error", "-i", file.path, "-map", "0:v:0", "-c:v", "copy", "-f", "data", "pipe:1"],
            directory: file.deletingLastPathComponent(), tools: tools
        ).stdout
        var offset = 0
        var found = Set<UInt8>()
        try #require(!bytes.isEmpty)
        while offset < bytes.count {
            try #require(bytes.count - offset >= 4)
            let length = bytes[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) }
            offset += 4
            try #require(length >= 2 && length <= bytes.count - offset)
            let kind = (bytes[offset] >> 1) & 63
            if (32...34).contains(kind) { found.insert(kind) }
            offset += length
        }
        return found
    }

    private func decodedVideoHash(_ file: URL, tools: MediaDownloadTools) async throws -> Data {
        try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-xerror", "-i", file.path, "-map", "0:v:0", "-c:v", "rawvideo",
                "-fps_mode", "passthrough", "-f", "streamhash", "pipe:1",
            ], directory: file.deletingLastPathComponent(), tools: tools
        ).stdout
    }

    @Test(arguments: [MediaDownloadFormat.mp4, .mov])
    func transcodePreservesVariablePresentationTimes(format: MediaDownloadFormat) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "variable.webm")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:r=25:d=0.24",
                "-vf", "settb=1/1000,setpts='40*N+10*mod(N,2)'", "-enc_time_base:v", "1/1000",
                "-fps_mode", "passthrough", "-c:v", "libvpx-vp9", source.path,
            ], directory: folder, tools: tools)
        func timestamps(_ file: URL) async throws -> [Int] {
            let frames = try await MediaToolProcess().run(
                executable: tools.ffprobe,
                arguments: [
                    "-v", "error", "-select_streams", "v:0", "-show_entries", "frame=pts_time",
                    "-of", "default=nk=1:nw=1", file.path,
                ], directory: folder, tools: tools)
            return String(decoding: frames.stdout, as: UTF8.self).split(separator: "\n").compactMap {
                Double($0).map { Int(($0 * 1000).rounded()) }
            }
        }
        let expected = [0, 50, 80, 130, 160, 210]
        try #require(try await timestamps(source) == expected)
        let (result, _, _) = try await download(source, as: format, tools: tools)
        guard case .succeeded(let outputs, _) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("VFR conversion failed: \(result.outcomes)")
            return
        }
        #expect(try await timestamps(saved) == expected)
    }

    @Test func reservedColorTagsAndRGBMatrixDoNotBreakYUVEncoding() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "reserved.mp4")
        var clip = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc2=s=320x180:d=0.4", "-c:v", "mpeg4",
                "-movflags", "+write_colr+frag_keyframe+empty_moov", "-f", "mp4", "pipe:1",
            ], directory: folder, tools: tools
        ).stdout
        let tags = try #require(clip.range(of: Data("nclx".utf8))).upperBound
        clip.replaceSubrange(tags..<(tags + 6), with: [0, 3, 0, 3, 0, 0])
        try clip.write(to: source)
        let fields = try await streamFields(source, tools: tools)
        try #require(fields.contains("color_primaries=reserved"))
        try #require(fields.contains("color_transfer=reserved"))
        try #require(fields.contains("color_space=gbr"))
        let (result, _, receipt) = try await download(source, as: .mp4, tools: tools)
        guard case .succeeded(let outputs, _) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("Reserved tags prevented conversion: \(result.outcomes)")
            return
        }
        #expect(receipt?.videoCodec == "h264")
        #expect(try await streamFields(saved, tools: tools).contains("pix_fmt=yuv420p"))
    }

    private func streamFields(
        _ url: URL, tools: MediaDownloadTools,
        fields: String =
            "codec_name,profile,codec_tag_string,avg_frame_rate,pix_fmt,color_transfer,color_primaries,color_space"
    ) async throws -> [String] {
        let result = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: ["-v", "error", "-show_entries", "stream=" + fields, "-of", "default"]
                + MediaInputPolicy.input(url),
            directory: url.deletingLastPathComponent(), tools: tools)
        return String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    @Test(arguments: [false, true])
    func webMRequiresIntactInput(damaged: Bool) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let fixture = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources"))
        let source = folder.appending(path: "source.mp4")
        var bytes = try Data(contentsOf: fixture)
        if damaged {
            let result = try await MediaToolProcess().run(
                executable: tools.ffprobe,
                arguments: [
                    "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pos", "-of", "csv=p=0",
                    fixture.path,
                ],
                directory: folder, tools: tools)
            let positions = String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").compactMap { Int($0) }
            try #require(positions.count == 48)
            let offset = positions[24]
            bytes.replaceSubrange(offset..<(offset + 4), with: [255, 255, 255, 255])
        }
        try bytes.write(to: source)
        let (outcome, destination, _) = try await download(source, as: .webm, tools: tools)
        if damaged {
            guard case .failed(.decodeFailed) = outcome.outcomes.first else {
                Issue.record("Damaged video was published: \(outcome.outcomes)")
                return
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        } else {
            #expect(
                try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["source.webm"],
                "\(outcome.outcomes)")
        }
    }

    @Test func aiffVerificationRejectsWrappedAndInconsistentLengths() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let output = folder.appending(path: "download.aiff")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "sine=d=0.001:r=45000", "-c:a", "pcm_s24be", output.path,
            ], directory: folder, tools: tools)
        try await MediaDownloader.verify(output, tools: tools)
        let valid = try Data(contentsOf: output)
        let common = try #require(valid.range(of: Data("COMM".utf8)))
        let sound = try #require(valid.range(of: Data("SSND".utf8)))
        for (index, decrement) in [(7, UInt8(2)), (common.upperBound + 9, 1), (sound.upperBound + 3, 6)] {
            var damaged = valid
            damaged[index] -= decrement
            try damaged.write(to: output)
            await #expect(throws: EngineError.decodeFailed("Media metadata is incomplete")) {
                try await MediaDownloader.verify(output, tools: tools)
            }
            if index == sound.upperBound + 3 {
                let (outcome, destination, _) = try await download(output, as: .opus, tools: tools)
                #expect(outcome.outcomes.first == .failed(.decodeFailed("Media metadata is incomplete")))
                #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
            }
        }
        try valid.write(to: output)
        let file = try FileHandle(forWritingTo: output)
        try file.truncate(atOffset: (1 << 32) + UInt64(valid.count))
        try file.close()
        await #expect(throws: EngineError.decodeFailed("Media metadata is incomplete")) {
            try await MediaDownloader.verify(output, tools: tools)
        }
    }

    private func paddedAAC(_ source: URL, frames: Int, tools: MediaDownloadTools) async throws -> Data {
        let folder = source.deletingLastPathComponent()
        let silence = Data([0x21, 0x10, 0x04, 0x60, 0x8c, 0x1c])
        let frame = Data([0xff, 0xf1, 0x4c, 0x80, 0x01, 0xbf, 0xfc]) + silence
        let padding = Data([0xa0, 0x98, 0, 0x40, 1, 0x28, 0, 0x64, 0, 0, 3, 0x50, 0, 0, 0x38])
        var audio = Data()
        for _ in 0..<frames { audio += frame }
        audio += Data([0xff, 0xf1, 0x4c, 0x80, 0x02, 0xdf, 0xfc]) + padding
        try audio.write(to: folder.appending(path: "source.aac"))
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "aac", "-i", "source.aac", "-c:a", "copy", "-bsf:a", "aac_adtstoasc", source.path,
            ], directory: folder, tools: tools)
        var expected = try Data(contentsOf: source)
        let range = try #require(expected.range(of: padding))
        expected.replaceSubrange(range, with: silence + Data(count: 9))
        return expected
    }

    @Test func splitAACRepairsPaddingBeforeMerging() async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let donor = folder.appending(path: "source.m4a")
        let expected = folder.appending(path: "expected.m4a")
        let repaired = try await paddedAAC(donor, frames: 8, tools: tools)
        try repaired.write(to: expected)
        let fixture = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources"))
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-i", fixture.path, "-map", "0:v:0", "-t", "0.2", "-c", "copy", "picture.mp4",
            ], directory: folder, tools: tools)
        let result = try await splitDownload(donor, formats: [.mp4], tools: tools)
        guard case .succeeded(let outputs, _) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("Split AAC repair failed: \(result.outcomes)")
            return
        }
        let expectedHash = try await audioHash(expected, tools: tools)
        #expect(try await audioHash(saved, tools: tools) == expectedHash)
        let picture = try await decodedVideoHash(folder.appending(path: "picture.mp4"), tools: tools)
        #expect(try await decodedVideoHash(saved, tools: tools) == picture)
    }

    @Test(arguments: [MediaDownloadFormat.audio, .m4a])
    func loneAACRepairsOnlyThePaddingAfterRenaming(format: MediaDownloadFormat) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source.mp4")
        // Compact packet listings also exceed 32 MiB.
        let expected = try await paddedAAC(source, frames: format == .m4a ? 280_000 : 8, tools: tools)
        let (outcome, _, _) = try await download(source, as: format, tools: tools)
        guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
            Issue.record("AAC repair failed: \(outcome.outcomes)")
            return
        }
        #expect(output.pathExtension == "m4a")
        #expect(try Data(contentsOf: output).elementsEqual(expected))
    }

    @Test(arguments: [MediaDownloadFormat.mov, .opus, .aiff])
    func explicitFormatsSaveCompatibleStreams(format: MediaDownloadFormat) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let fixture = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources"))
        let source = folder.appending(path: "source.mp4")
        try FileManager.default.copyItem(at: fixture, to: source)
        let (result, _, receipt) = try await download(source, as: format, tools: tools)
        guard case .succeeded(let outputs, _) = result.outcomes.first, let saved = outputs.first else {
            Issue.record("Conversion failed: \(result.outcomes)")
            return
        }
        #expect(saved.pathExtension == format.rawValue)
        let bytes = try Data(contentsOf: saved)
        if format == .mov {
            #expect(bytes.dropFirst(4).starts(with: "ftypqt  ".utf8))
            let asset = AVURLAsset(url: saved)
            #expect(try await asset.load(.isPlayable))
            #expect(receipt?.videoCodec == "h264")
            #expect(receipt?.audioCodec == "aac")
            let video = try await decodedVideoHash(source, tools: tools)
            let audio = try await audioHash(source, tools: tools)
            #expect(try await decodedVideoHash(saved, tools: tools) == video)
            #expect(try await audioHash(saved, tools: tools) == audio)
        } else {
            #expect(receipt?.videoCodec == nil)
            #expect(receipt?.audioCodec == (format == .opus ? "opus" : "pcm_s24be"))
            #expect(bytes.starts(with: (format == .opus ? "OggS" : "FORM").utf8))
        }
    }

    @Test(
        arguments: [("webm", "d=1"), ("ogg", "d=1"), ("webm", "r=48000:d=1.01353"), ("webm", "r=48000:d=0.01")],
        [MediaDownloadFormat.audio, .opus])
    func opusUsesOggWithConventionalExtension(input: (String, String), format: MediaDownloadFormat) async throws {
        let (container, tone) = input
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source." + container)
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: ["-v", "error", "-f", "lavfi", "-i", "sine=\(tone)", "-c:a", "libopus", source.path],
            directory: folder, tools: tools)
        let (outcome, _, _) = try await download(source, as: format, tools: tools)
        guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
            Issue.record("Opus failed: \(outcome.outcomes)")
            return
        }
        #expect(output.pathExtension == "opus")
        #expect(try Data(contentsOf: output).starts(with: Data("OggS".utf8)))
        let expected = try await audioHash(source, tools: tools)
        #expect(try await audioHash(output, tools: tools) == expected)
        let samples = try await audioHash(source, tools: tools, codec: "pcm_s16le")
        #expect(try await audioHash(output, tools: tools, codec: "pcm_s16le") == samples)
    }

    @Test(arguments: ["pcm_s24le", "ac3", "adpcm_ima_qt"])
    func originalAudioCopiesPacketPayloads(codec: String) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: codec == "adpcm_ima_qt" ? "source.mov" : "source.mkv")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "testsrc=d=1:s=64x48", "-f", "lavfi", "-i", "sine=d=1",
                "-c:v", "mpeg4", "-c:a", codec, source.path,
            ], directory: folder, tools: tools)
        let (outcome, _, _) = try await download(source, as: .audio, tools: tools)
        guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
            Issue.record("Original audio failed: \(outcome.outcomes)")
            return
        }
        let expected = try await audioHash(source, tools: tools)
        #expect(try await audioHash(output, tools: tools) == expected)
    }

    @Test(arguments: [
        (MediaDownloadFormat.m4a, "aac"), (.m4a, "alac"), (.mp3, "libmp3lame"), (.wav, "pcm_s24le"), (.flac, "flac"),
        (.opus, "libopus"), (.aiff, "pcm_s16be"),
    ])
    func matchingAudioDownloadKeepsTheWholeFile(format: MediaDownloadFormat, codec: String) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source." + format.rawValue)
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "sine=d=0.5:r=48000", "-c:a", codec,
                "-metadata", "title=Original", source.path,
            ], directory: folder, tools: tools)
        let (outcome, _, _) = try await download(source, as: format, tools: tools)
        guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
            Issue.record("Matching audio failed: \(outcome.outcomes)")
            return
        }
        #expect(output.pathExtension == format.rawValue)
        #expect(try Data(contentsOf: output) == Data(contentsOf: source))
    }

    @Test(arguments: [false, true])
    func explicitAudioFormatUsesTheProbedTrack(firstIsMP3: Bool) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source.mkv")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "sine=d=1:f=440", "-f", "lavfi", "-i", "sine=d=1:f=880",
                "-map", "0:a", "-map", "1:a", "-c:a:0", firstIsMP3 ? "libmp3lame" : "ac3",
                "-c:a:1", firstIsMP3 ? "ac3" : "libmp3lame", "-disposition:a:0", "0", "-disposition:a:1", "default",
                source.path,
            ], directory: folder, tools: tools)
        let format: MediaDownloadFormat = firstIsMP3 ? .mp3 : .wav
        let (outcome, _, _) = try await download(source, as: format, tools: tools)
        guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
            Issue.record("Selected track failed: \(outcome.outcomes)")
            return
        }
        if firstIsMP3 {
            let expected = try await audioHash(source, tools: tools)
            #expect(try await audioHash(output, tools: tools) == expected)
        } else {
            let expected = folder.appending(path: "first.wav")
            _ = try await MediaToolProcess().run(
                executable: tools.ffmpeg,
                arguments: [
                    "-v", "error", "-i", source.path, "-map", "0:a:0", "-c:a", "pcm_s24le", expected.path,
                ], directory: folder, tools: tools)
            let expectedHash = try await audioHash(expected, tools: tools)
            #expect(try await audioHash(output, tools: tools) == expectedHash)
        }
    }

    private func playback(_ file: URL, tools: MediaDownloadTools) async throws -> Data {
        try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-i", file.path, "-vn", "-sn", "-dn", "-c:a", "pcm_s16le", "-f", "streamhash", "-",
            ], directory: file.deletingLastPathComponent(), tools: tools
        ).stdout
    }

    private func audioHash(_ file: URL, tools: MediaDownloadTools, codec: String = "copy") async throws -> Data {
        try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-i", file.path, "-map", "0:a:0", "-c", codec, "-f", "streamhash", "-",
            ], directory: file.deletingLastPathComponent(), tools: tools
        ).stdout
    }

    private func download(
        _ source: URL, as format: MediaDownloadFormat, tools: MediaDownloadTools,
        additionalFormats: [MediaDownloadFormat] = []
    ) async throws -> (
        BatchOutcome, URL, MediaDownloadReceipt?
    ) {
        let folder = source.deletingLastPathComponent()
        let loopback = try MediaDownloadPolicyTests.loopbackTools(tools, in: folder)
        let destination = folder.appending(path: "saved", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        var result: BatchOutcome?
        var receipt: MediaDownloadReceipt?
        try await DownloadedMediaRepairTests.serving(folder, tools: tools) { port in
            let page = try #require(URL(string: "http://127.1:\(port)/\(source.lastPathComponent)"))
            let downloader = try MediaDownloader(tools: loopback)
            let analysis = try await downloader.analyze(urls: [page])
            let selected = try #require(analysis.sources.first, "\(analysis.failures)")
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            let request = MediaDownloadRequest(
                destination: destination,
                selections: ([format] + additionalFormats).map { .init(source: selected, format: $0) })
            result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
            receipt = request.receipt(at: 0)
        }
        return (try #require(result), destination, receipt)
    }
}
