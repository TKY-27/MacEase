import CryptoKit
import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct DownloadedMediaRepairTests {
    private func tools() throws -> MediaDownloadTools {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try MediaDownloadTools(directory: root.appending(path: "Vendor/build/media-tools/bin"))
    }

    private func resource(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "mp4", subdirectory: "Resources"))
    }

    @Test(arguments: ["tail", "second-mdat", "middle", "long"])
    func stereoAACRepairIsLimitedToKnownTrailingPadding(_ placement: String) async throws {
        let tools = try tools()
        let folder = try TestVolume.makeFolder()
        let audio = folder.appending(path: "tone.aac")
        let movie = folder.appending(path: "download.mp4")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "sine=frequency=400:sample_rate=48000:duration=0.15",
                "-ac", "2", "-c:a", "aac", "-f", "adts", audio.path,
            ], directory: folder, tools: tools)
        let tone = try Data(contentsOf: audio)
        let header = Data([0xff, 0xf1, 0x4c, 0x80, 0x02, 0xdf, 0xfc])
        let padding = Data([0xa0, 0x98, 0, 0x40, 1, 0x28, 0, 0x64, 0, 0, 3, 0x50, 0, 0, 0x38])
        var source = tone
        for _ in 0..<(placement == "long" ? 5 : 4) { source += header + padding }
        if placement == "middle" { source += tone }
        try source.write(to: audio)
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-f", "lavfi", "-i", "color=s=64x64:d=0.5", "-i", audio.path,
                "-c:v", "mpeg4", "-c:a", "copy", "-bsf:a", "aac_adtstoasc", movie.path,
            ], directory: folder, tools: tools)
        var original = try Data(contentsOf: movie)
        if placement == "second-mdat" {
            let free = try #require(original.range(of: Data([0, 0, 0, 8]) + Data("free".utf8)))
            original.replaceSubrange(free, with: Data([0, 0, 0, 8]) + Data("mdat".utf8))
            try original.write(to: movie)
        }
        if placement == "middle" || placement == "long" {
            await #expect(throws: EngineError.self) { try await MediaDownloader.verify(movie, tools: tools) }
            #expect(try Data(contentsOf: movie) == original)
            return
        }
        try await MediaDownloader.verify(movie, tools: tools)
        let saved = try Data(contentsOf: movie)
        var expected = original
        for _ in 0..<4 {
            let range = try #require(expected.range(of: padding))
            expected.replaceSubrange(range, with: Data([0x21, 0x10, 0x04, 0x60, 0x8c, 0x1c]) + Data(count: 9))
        }
        #expect(saved == expected)
        let frames = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: [
                "-v", "error", "-select_streams", "a", "-show_entries", "frame=channel_layout", "-of", "csv=p=0",
                movie.path,
            ], directory: folder, tools: tools)
        let layouts = String(decoding: frames.stdout, as: UTF8.self).split(separator: "\n")
        #expect(layouts.count > 4 && layouts.allSatisfy { $0 == "stereo" })
    }

    @Test func repairOnlyRemovesAnExactEmptyTailPacket() async throws {
        let seed: UInt64 = 1007
        var random = SeededRandom(seed: seed)
        let tools = try tools()
        let fixture = try resource("h264-empty-nal-tail")
        let folder = try TestVolume.makeFolder()
        let original = try Data(contentsOf: fixture)
        let probe = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: [
                "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pos", "-of", "csv=p=0", fixture.path,
            ],
            directory: folder, tools: tools)
        let tail = try #require(
            String(decoding: probe.stdout, as: UTF8.self).split(separator: "\n").last.flatMap { Int($0) })
        let output = folder.appending(path: "copy.mp4")
        for index in 0..<8 {
            let label: Comment = "seed \(seed) case \(index)"
            var bytes = original
            if index > 0 {
                let offset = Int.random(in: 4...7, using: &random)
                bytes[tail + offset] = UInt8.random(in: 1...255, using: &random)
            }
            try bytes.write(to: output)
            let repaired = try await DownloadedMediaRepair.removeEmptyH264Tail(output, videoIndex: 0, tools: tools) {
                _ in
            }
            #expect(repaired == (index == 0), label)
            if index == 0 {
                let signatures = try await packetSignatures(output, tools: tools)
                let digest = SHA256.hash(data: Data(signatures.joined(separator: "\n").utf8)).map {
                    String(format: "%02x", $0)
                }.joined()
                #expect(digest == "f14e20abcd178110d1bb4024a45008c173224266203d3d521bd33fe5a3b3633a", label)
            } else {
                #expect(try Data(contentsOf: output) == bytes, label)
            }
        }
    }

    @Test(arguments: [false, true])
    func emptyNALTailRepairsWithoutChangingAnyMediaPacket(withMetadata: Bool) async throws {
        let tools = try tools()
        let folder = try TestVolume.makeFolder()
        let output = folder.appending(path: "download.mp4")
        let fixture = try resource("h264-empty-nal-tail")
        if withMetadata {
            let metadata = folder.appending(path: "chapter.ffmeta")
            try Data(";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=1000\ntitle=Chapter\n".utf8)
                .write(to: metadata)
            _ = try await MediaToolProcess().run(
                executable: tools.ffmpeg,
                arguments: [
                    "-v", "error", "-display_rotation", "90", "-i", fixture.path, "-i", metadata.path,
                    "-map", "0", "-c", "copy", "-map_chapters", "1", output.path,
                ], directory: folder, tools: tools)
        } else {
            try FileManager.default.copyItem(at: fixture, to: output)
        }
        await #expect(throws: EngineError.self) {
            _ = try await MediaToolProcess().run(
                executable: tools.ffmpeg,
                arguments: [
                    "-nostdin", "-v", "error", "-xerror", "-err_detect", "explode", "-i", output.path,
                    "-map", "0:v?", "-map", "0:a?", "-f", "null", "-",
                ], directory: folder, tools: tools, captureOutput: false)
        }
        try await MediaDownloader.verify(output, tools: tools)
        let actual = try await packetSignatures(output, tools: tools)
        #expect(actual.count == 143)
        let digest = SHA256.hash(data: Data(actual.joined(separator: "\n").utf8))
            .map { String(format: "%02x", $0) }.joined()
        #expect(digest == "f14e20abcd178110d1bb4024a45008c173224266203d3d521bd33fe5a3b3633a")
        if withMetadata {
            let metadata = try await MediaToolProcess().run(
                executable: tools.ffprobe,
                arguments: [
                    "-v", "quiet", "-show_entries", "stream_side_data=rotation:chapter_tags=title",
                    "-of", "default=nw=1", output.path,
                ], directory: folder, tools: tools)
            let fields = String(decoding: metadata.stdout, as: UTF8.self).split(separator: "\n")
            #expect(fields == ["rotation=90", "TAG:title=Chapter"])
        }
        try await MediaDownloader.verify(output, tools: tools)
    }

    @Test(arguments: ["timestamps", "payload"])
    func remuxCannotChangeRetainedPackets(_ change: String) async throws {
        let tools = try tools()
        let folder = try TestVolume.makeFolder()
        let wrapped = try MediaDownloadPolicyTests.wrappedTools(tools, in: folder, prefix: "")
        let output = folder.appending(path: "download.mp4")
        let original = try Data(contentsOf: resource("h264-empty-nal-tail"))
        try original.write(to: output)
        let script = """
            #!/bin/sh
            exec '\(tools.python.path)' -I -B -c '
            import pathlib, subprocess, sys
            args = sys.argv[1:]
            if "\(change)" == "timestamps":
                args[-1:-1] = ["-output_ts_offset", "0.125"]
            subprocess.run(args, check=True)
            if "\(change)" == "payload":
                movie = pathlib.Path(args[-1])
                contents = bytearray(movie.read_bytes())
                contents[contents.index(b"mdat") + 4] ^= 1
                movie.write_bytes(contents)
            ' '\(tools.ffmpeg.path)' "$@"
            """
        try FileManager.default.removeItem(at: wrapped.ffmpeg)
        try Data(script.utf8).write(to: wrapped.ffmpeg)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wrapped.ffmpeg.path)
        await #expect(throws: EngineError.decodeFailed("Media repair changed valid packets or presentation timing")) {
            _ = try await DownloadedMediaRepair.removeEmptyH264Tail(output, videoIndex: 0, tools: wrapped) { _ in
                Issue.record("Changed packets reached final verification")
            }
        }
        #expect(try Data(contentsOf: output) == original)
    }

    @Test func otherVideoCorruptionStillFailsAndKeepsTheStagedBytes() async throws {
        let tools = try tools()
        let folder = try TestVolume.makeFolder()
        let output = folder.appending(path: "damaged.mp4")
        var damaged = try Data(contentsOf: resource("ffmpeg-h264-aac"))
        let listing = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: [
                "-v", "error", "-select_streams", "v:0", "-read_intervals", "%+#1", "-show_entries", "packet=pos",
                "-of", "csv=p=0", try resource("ffmpeg-h264-aac").path,
            ], directory: folder, tools: tools)
        let offset = try #require(
            Int(String(decoding: listing.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        damaged.replaceSubrange(offset..<(offset + 4), with: [255, 255, 255, 255])
        try damaged.write(to: output)
        await #expect(throws: EngineError.self) { try await MediaDownloader.verify(output, tools: tools) }
        #expect(try Data(contentsOf: output) == damaged)
    }

    @Test func missingHLSFragmentCannotCommitAnIncompleteDownload() async throws {
        let tools = try tools()
        let folder = try TestVolume.makeFolder()
        let (missing, fragment) = try await Self.streamMissingSecondFragment(in: folder, tools: tools)
        let loopback = try MediaDownloadPolicyTests.loopbackTools(tools, in: folder)
        try await Self.serving(folder, tools: tools) { port in
            try await verifyIncompleteDownload(port: port, folder: folder, tools: loopback) {
                try fragment.write(to: missing)
            }
        }
    }

    /// A giving-up worker closes yt-dlp's shared output.
    @Test func missingFragmentKeepsItsReasonWhenAWorkerClosesTheOutput() async throws {
        let tools = try tools()
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try await Self.streamMissingSecondFragment(in: folder, tools: tools)
        // Fragment 1 waits until the output closes.
        let script = """
            import sys, time, yt_dlp
            from yt_dlp.downloader.fragment import FragmentFD
            download = FragmentFD._download_fragment
            def held(self, ctx, *args, **kwargs):
                result = download(self, ctx, *args, **kwargs)
                deadline = time.monotonic() + 30
                while ctx['fragment_index'] == 1 and not ctx['dest_stream'].closed and time.monotonic() < deadline:
                    time.sleep(0.01)
                return result
            FragmentFD._download_fragment = held
            yt_dlp.main(sys.argv[1:])
            """
        let output = folder.appending(path: "output", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        try await Self.serving(folder, tools: tools) { port in
            await #expect(throws: EngineError.decodeFailed(MediaToolProcess.missingFragmentMessage)) {
                _ = try await MediaToolProcess().run(
                    executable: tools.python,
                    arguments: [
                        "-I", "-B", "-c", script, "--ignore-config", "--no-continue",
                        "--abort-on-unavailable-fragments", "--concurrent-fragments", "4", "--quiet",
                        "--output", output.appending(path: "download.%(ext)s").path,
                        "--", "http://127.0.0.1:\(port)/playlist.m3u8",
                    ], directory: output, tools: tools, captureOutput: false)
            }
        }
    }

    /// HLS stream missing its second fragment.
    private static func streamMissingSecondFragment(
        in folder: URL, tools: MediaDownloadTools
    ) async throws -> (missing: URL, fragment: Data) {
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=4",
                "-c:a", "aac", "-f", "hls", "-hls_time", "1", "-hls_list_size", "0",
                folder.appending(path: "playlist.m3u8").path,
            ], directory: folder, tools: tools, captureOutput: false)
        let missing = folder.appending(path: "playlist1.ts")
        let fragment = try Data(contentsOf: missing)
        try FileManager.default.removeItem(at: missing)
        return (missing, fragment)
    }

    /// AES-128 HLS stays on the guarded downloader.
    @Test func aes128HLSDownloadsWithoutFFmpegFetching() async throws {
        let tools = try tools()
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let site = folder.appending(path: "site", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: false)
        let key = site.appending(path: "enc.key")
        try Data((0..<16).map(UInt8.init)).write(to: key)
        let keyInfo = folder.appending(path: "key-info")
        try Data("enc.key\n\(key.path)\n000102030405060708090a0b0c0d0e0f\n".utf8).write(to: keyInfo)
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=3",
                "-c:a", "aac", "-f", "hls", "-hls_time", "1", "-hls_list_size", "0", "-hls_key_info_file",
                keyInfo.path, site.appending(path: "playlist.m3u8").path,
            ], directory: folder, tools: tools, captureOutput: false)
        let playlist = try String(contentsOf: site.appending(path: "playlist.m3u8"), encoding: .utf8)
        #expect(playlist.contains("#EXT-X-KEY:METHOD=AES-128"))
        let loopback = try MediaDownloadPolicyTests.loopbackTools(tools, in: folder)
        try await Self.serving(site, tools: tools) { port in
            let page = try #require(URL(string: "http://127.1:\(port)/playlist.m3u8"))
            let downloader = try MediaDownloader(tools: loopback)
            let source = try #require(try await downloader.analyze(urls: [page]).sources.first)
            let destination = folder.appending(path: "destination", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            let request = MediaDownloadRequest(
                destination: destination, selections: [MediaDownloadSelection(source: source)])
            let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
            guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
                Issue.record("Encrypted HLS failed: \(outcome.outcomes)")
                return
            }
            try await MediaDownloader.verify(output, tools: tools, duration: 3)
        }
    }

    /// SAMPLE-AES needs FFmpeg, which never fetches.
    @Test func sampleAESHLSIsRefusedAndNeverReachesFFmpeg() async throws {
        let tools = try tools()
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let site = folder.appending(path: "site", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: false)
        let key = site.appending(path: "enc.key")
        try Data((0..<16).map(UInt8.init)).write(to: key)
        let keyInfo = folder.appending(path: "key-info")
        try Data("enc.key\n\(key.path)\n000102030405060708090a0b0c0d0e0f\n".utf8).write(to: keyInfo)
        let playlist = site.appending(path: "playlist.m3u8")
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2",
                "-c:a", "aac", "-f", "hls", "-hls_time", "1", "-hls_list_size", "0", "-hls_key_info_file",
                keyInfo.path, playlist.path,
            ], directory: folder, tools: tools, captureOutput: false)
        let encrypted = try String(contentsOf: playlist, encoding: .utf8)
        try Data(encrypted.replacingOccurrences(of: "METHOD=AES-128", with: "METHOD=SAMPLE-AES").utf8)
            .write(to: playlist)
        // Masters hide the key until transfer.
        try Data("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=200000,CODECS=\"mp4a.40.2\"\nplaylist.m3u8\n".utf8)
            .write(to: site.appending(path: "master.m3u8"))
        let loopback = try MediaDownloadPolicyTests.loopbackTools(tools, in: folder)
        let ffmpeg = loopback.directory.appending(path: "ffmpeg")
        let calls = folder.appending(path: "ffmpeg-calls")
        try FileManager.default.removeItem(at: ffmpeg)
        try Data("#!/bin/sh\nprintf '%s\\n' \"$@\" >> '\(calls.path)'\nexec '\(tools.ffmpeg.path)' \"$@\"\n".utf8)
            .write(to: ffmpeg)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: ffmpeg.path)
        try await Self.serving(site, tools: tools) { port in
            let downloader = try MediaDownloader(tools: loopback)
            let media = try #require(URL(string: "http://127.1:\(port)/playlist.m3u8"))
            #expect(
                try await downloader.analyze(urls: [media]).failures.map(\.message) == [
                    MediaToolProcess.streamOnlyMessage
                ])
            let master = try #require(URL(string: "http://127.1:\(port)/master.m3u8"))
            let source = try #require(try await downloader.analyze(urls: [master]).sources.first)
            let destination = folder.appending(path: "destination", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            let request = MediaDownloadRequest(
                destination: destination, selections: [MediaDownloadSelection(source: source)])
            let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
            #expect(outcome.outcomes.first == .failed(.decodeFailed(MediaToolProcess.streamOnlyMessage)))
        }
        let arguments = (try? String(contentsOf: calls, encoding: .utf8)) ?? ""
        #expect(!arguments.contains("http"), "\(arguments)")
    }

    /// Loopback file server; `methods` extend its handler.
    static func serving(
        _ folder: URL, tools: MediaDownloadTools, methods: String = "", _ body: (String) async throws -> Void
    ) async throws {
        let server = Process()
        let endpoint = Pipe()
        server.executableURL = tools.python
        server.arguments = [
            "-I", "-B", "-c",
            """
            import functools,http.server,sys
            class Quiet(http.server.SimpleHTTPRequestHandler):
                def log_message(self,*args): pass
                \(methods)
            server=http.server.ThreadingHTTPServer(('127.0.0.1',0),functools.partial(Quiet,directory=sys.argv[1]))
            print(server.server_port,flush=True)
            server.serve_forever()
            """, folder.path,
        ]
        server.standardOutput = endpoint
        server.standardError = FileHandle.nullDevice
        let terminated = AsyncStream<Void>.makeStream()
        server.terminationHandler = { _ in terminated.continuation.finish() }
        try server.run()
        let port = String(decoding: endpoint.fileHandleForReading.availableData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var failure: (any Error)?
        do {
            try await body(port)
        } catch {
            failure = error
        }
        server.terminate()
        var termination = terminated.stream.makeAsyncIterator()
        _ = await termination.next()
        #expect(!server.isRunning)
        if let failure { throw failure }
    }

    private func verifyIncompleteDownload(
        port: String, folder: URL, tools: MediaDownloadTools, restoreFragment: () throws -> Void
    ) async throws {
        // Shorthand loopback passes the literal-address check.
        let page = try #require(URL(string: "http://127.1:\(port)/playlist.m3u8"))
        let downloader = try MediaDownloader(tools: tools)
        let analysis = try await downloader.analyze(urls: [page])
        let source = try #require(analysis.sources.first)
        let destination = folder.appending(path: "destination", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let request = MediaDownloadRequest(
            destination: destination, selections: [MediaDownloadSelection(source: source)])
        let outcome = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        #expect(outcome.outcomes.first == .failed(.decodeFailed(MediaToolProcess.missingFragmentMessage)))
        guard case .failed = outcome.outcomes.first else {
            Issue.record("Missing fragments must fail: \(outcome.outcomes)")
            return
        }
        #expect(outcome.record == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)

        try restoreFragment()
        let retry = try #require(request.retryingFailed(outcome))
        let complete = await engine.run(try downloader.makeBatch(retry), settings: Settings()) { _ in }
        guard case .succeeded(let outputs, _) = complete.outcomes.first else {
            Issue.record("Restored HLS stream failed: \(complete.outcomes)")
            return
        }
        #expect(outputs.count == 1)
        #expect(complete.record?.outputPaths == outputs.map(\.path))
    }

    private func packetSignatures(_ output: URL, tools: MediaDownloadTools) async throws -> [String] {
        let result = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: [
                "-v", "error", "-show_packets", "-show_data_hash", "sha256", "-show_entries",
                "packet=stream_index,pts_time,dts_time,duration_time,size,data_hash", "-of", "csv=p=0", output.path,
            ], directory: output.deletingLastPathComponent(), tools: tools)
        return String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").map(String.init).sorted()
    }
}
