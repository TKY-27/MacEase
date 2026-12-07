import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct DownloadConversionTests {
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
        let (outcome, destination) = try await download(source, as: .webm, tools: tools)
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

    @Test(arguments: ["webm", "ogg"])
    func originalOpusUsesOggWithConventionalExtension(container: String) async throws {
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source." + container)
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: ["-v", "error", "-f", "lavfi", "-i", "sine=d=1", "-c:a", "libopus", source.path],
            directory: folder, tools: tools)
        let (outcome, _) = try await download(source, as: .audio, tools: tools)
        guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
            Issue.record("Original Opus failed: \(outcome.outcomes)")
            return
        }
        #expect(output.pathExtension == "opus")
        #expect(try Data(contentsOf: output).starts(with: Data("OggS".utf8)))
        let expected = try await audioHash(source, tools: tools)
        #expect(try await audioHash(output, tools: tools) == expected)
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
        let (outcome, _) = try await download(source, as: .audio, tools: tools)
        guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
            Issue.record("Original audio failed: \(outcome.outcomes)")
            return
        }
        let expected = try await audioHash(source, tools: tools)
        #expect(try await audioHash(output, tools: tools) == expected)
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
        let (outcome, _) = try await download(source, as: format, tools: tools)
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

    private func audioHash(_ file: URL, tools: MediaDownloadTools) async throws -> Data {
        try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-v", "error", "-i", file.path, "-map", "0:a:0", "-c", "copy", "-f", "streamhash", "-",
            ], directory: file.deletingLastPathComponent(), tools: tools
        ).stdout
    }

    private func download(_ source: URL, as format: MediaDownloadFormat, tools: MediaDownloadTools) async throws -> (
        BatchOutcome, URL
    ) {
        let folder = source.deletingLastPathComponent()
        let loopback = try MediaDownloadPolicyTests.loopbackTools(tools, in: folder)
        let destination = folder.appending(path: "saved", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        var result: BatchOutcome?
        try await DownloadedMediaRepairTests.serving(folder, tools: tools) { port in
            let page = try #require(URL(string: "http://127.1:\(port)/\(source.lastPathComponent)"))
            let downloader = try MediaDownloader(tools: loopback)
            let analysis = try await downloader.analyze(urls: [page])
            let selected = try #require(analysis.sources.first, "\(analysis.failures)")
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            let request = MediaDownloadRequest(
                destination: destination, selections: [.init(source: selected, format: format)])
            result = await engine.run(try downloader.makeBatch(request), settings: Settings()) { _ in }
        }
        return (try #require(result), destination)
    }
}
