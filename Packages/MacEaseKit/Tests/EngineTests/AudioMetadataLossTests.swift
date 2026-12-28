import Formats
import Foundation
import MenuCatalog
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct AudioMetadataLossTests {
    @Test(arguments: [AudioFormat.mp3, .flac, .ogg, .opus, .m4aAAC], [Settings.OutputMode.replace, .newFile])
    func conversionOmitsMusicTagsWithoutWarnings(format: AudioFormat, mode: Settings.OutputMode) async throws {
        let folder = try TestVolume.makeFolder()
        let original = folder.appending(path: "original." + format.fileExtension)
        let source = folder.appending(path: "tagged." + format.fileExtension)
        let tags = AudioTags(title: "Song", artist: "Artist", album: "Album")
        try await AudioSignals.write(
            AudioSignals.music(seconds: 0.2), to: original, format: format, tags: tags)
        let tools = try MediaDownloadPolicyTests.pinnedTools()
        let metadata = format == .ogg || format == .opus ? "-metadata:s:a:0" : "-metadata"
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-nostdin", "-v", "error", "-n", "-i", original.path, "-map", "0", "-c", "copy",
                metadata, "genre=Jazz", metadata, "date=2026", metadata, "track=3/12",
                metadata, "comment=Recording notes", source.path,
            ], directory: folder, tools: tools, captureOutput: false)
        func musicTags(_ url: URL) async throws -> String {
            let fields = "title,artist,album,genre,date,track,comment"
            let result = try await MediaToolProcess().run(
                executable: tools.ffprobe,
                arguments: [
                    "-v", "error", "-show_entries", "format_tags=\(fields):stream_tags=\(fields)",
                    "-of", "default=noprint_wrappers=1",
                ] + MediaInputPolicy.input(url), directory: folder, tools: tools)
            return String(decoding: result.stdout, as: UTF8.self)
        }
        let sourceTags = try await musicTags(source)
        try #require(sourceTags.contains("Jazz"))
        try #require(sourceTags.contains("Recording notes"))
        let saved = try Data(contentsOf: source)
        var settings = Settings()
        settings.outputMode = mode
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let target: AudioFormat = format == .flac ? .m4aALAC : .flac
        let request = OperationRequest(op: .audioConvert, options: .audio(.convert(target)), inputs: [source])
        let outcome = await engine.run(
            OperationPlanner.batch(for: request, settings: settings), settings: settings
        ) { _ in }
        let output = folder.appending(path: "tagged." + target.fileExtension)
        #expect(outcome.outcomes == [.succeeded(outputs: [output], warnings: [])])
        #expect(outcome.record?.outputPaths == [output.path])
        if mode == .newFile {
            #expect(try Data(contentsOf: source) == saved)
        } else {
            #expect(!FileManager.default.fileExists(atPath: source.path))
        }
        #expect(try await musicTags(output).isEmpty)
        #expect(try await AudioInput(url: output).tags().isEmpty)
        #expect(try !AudioSignals.decode(output).samples.isEmpty)
    }

    @Test(arguments: [AudioFormat.mp3, .flac, .ogg, .opus, .m4aAAC, .wav, .aiff, .aac, .cafPCM, .cafALAC])
    func trimDropsTagsWithoutBlockingReplacement(format: AudioFormat) async throws {
        let folder = try TestVolume.makeFolder()
        let source = folder.appending(path: "source." + format.fileExtension)
        try await AudioSignals.write(
            AudioSignals.music(seconds: 0.2), to: source, format: format,
            tags: AudioTags(title: "Song", artist: "Artist", album: "Album"))
        var settings = Settings()
        settings.outputMode = .replace
        let context = ItemContext(
            settings: settings, staging: StagingArea(supportDirectory: folder), progress: { _ in })
        defer { context.removeStaging() }
        let result = try await AudioJob.run(.trim(start: 0, end: 0.1), on: source, context: context)
        guard case .replace(_, let output) = result else {
            Issue.record("expected a trimmed audio replacement")
            return
        }
        let (decoded, samples) = try AudioSignals.decode(output.url)
        #expect(decoded.exactFormat == format)
        #expect(try await decoded.tags().isEmpty)
        #expect(!samples.isEmpty)
        #expect(context.warnings.isEmpty)
    }
}
