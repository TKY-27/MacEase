import AVFoundation
import CoreVideo
import Formats
import Foundation
import MenuCatalog
import Testing
import VideoToolbox

@testable import Engine

@Suite(TestTemporaryFolders(), .serialized) struct VideoCompressionTests {
    private static let targetBytes: Int64 = 200_000
    private static let clipWidth = 320
    private static let clipHeight = 180
    private static let clipFrames = 120
    private static let clipFPS: Int32 = 30
    private static let canEncodeHEVC: Bool = {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: 320, height: 180, codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        if let session { VTCompressionSessionInvalidate(session) }
        return status == noErr && session != nil
    }()

    private func fixture() throws -> URL {
        let source = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources"))
        let url = try TestVolume.makeFolder().appending(path: "clip.mp4")
        try FileManager.default.copyItem(at: source, to: url)
        return url
    }

    private func run(_ compression: VideoCompression, on url: URL) async throws -> ItemOutcome {
        var settings = Settings()
        settings.outputMode = .replace
        let support = FileManager.default.temporaryDirectory.appending(path: "VideoCompression-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: support) }
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let request = OperationRequest(op: .videoCompress, options: .video(.compress(compression)), inputs: [url])
        let batch = OperationPlanner.batch(for: request, settings: settings)
        #expect(batch.items.allSatisfy { $0.lane == .hardwareVideo })
        let result = await engine.run(batch, settings: settings) { _ in }
        return try #require(result.outcomes.first)
    }

    private func output(_ outcome: ItemOutcome) throws -> URL {
        guard case .succeeded(let urls, _) = outcome, let url = urls.first else {
            Issue.record("expected compression success, got \(outcome)")
            throw CancellationError()
        }
        return url
    }

    @Test func generatedCompressionTargetsRespectResolutionSteps() async throws {
        let seed: UInt64 = 7009
        var random = SeededRandom(seed: seed)
        let tools = try mediaFixtureTools()
        for index in 0..<4 {
            let label: Comment = "seed \(seed) case \(index)"
            let folder = try TestVolume.makeFolder()
            let url = folder.appending(path: "clip.mp4")
            let height = Int.random(in: 310...440, using: &random) * 2
            let width = height * 2
            _ = try await MediaToolProcess().run(
                executable: tools.ffmpeg,
                arguments: [
                    "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=\(width)x\(height):rate=24",
                    "-frames:v", "12", "-c:v", "h264_videotoolbox", "-b:v", "4M", url.path,
                ], directory: folder, tools: tools, captureOutput: false)
            let original = try Data(contentsOf: url)
            let target = Int64(original.count / Int.random(in: 2...6, using: &random))
            let result = try await run(VideoCompression(goal: .bytes(target), allowsDownscale: true), on: url)
            switch result {
            case .succeeded(let outputs, _):
                let output = try #require(outputs.first, label)
                #expect(try Data(contentsOf: output).count <= target, label)
                let size = try await MediaInput.open(output).displaySize
                #expect(size.height == height || (size.height < height && [480, 720].contains(size.height)), label)
                #expect(size.width == size.height * 2, label)
            case .failed(.targetUnreachable(let smallest)):
                #expect(smallest > target, label)
                #expect(try Data(contentsOf: url) == original, label)
            default: Issue.record("seed \(seed) case \(index): \(result)")
            }
        }
    }

    @Test func everyCompressionAndExtractionMenuPresetResolves() throws {
        for op in [OperationID.videoCompress, .videoExtractAudio] {
            for preset in op.presets {
                #expect(OperationPlanner.options(for: op, preset: preset, settings: Settings()) != nil)
            }
        }
        let options = try #require(OperationPlanner.options(for: .videoCompress, preset: "mb-10", settings: Settings()))
        guard case .video(.compress(let compression)) = options else {
            Issue.record("expected a compression target")
            return
        }
        #expect(compression.goal == .bytes(9_700_000))
    }

    @Test func audioBudgetPreservesTheBestFittingResolution() {
        let compression = VideoCompression(goal: .bytes(10_000_000))
        let fullHD = VideoEncoding(
            codec: .hevc, width: 1920, height: 1080, frameDuration: 40_000_000, bitrate: nil)
        func budget(_ total: Double) -> Double {
            VideoCompressor.audioBudget(total, encoding: fullHD, compression: compression)
        }
        #expect(budget(2_200_000) == 126_400)
        #expect(budget(1_020_000) == 98_400)
        #expect(budget(100_000) == 64_000)
        #expect(budget(3_000_000) == 600_000)
    }

    @Test func leadingMatroskaSamplesMatchIndexedFrames() async throws {
        let folder = try TestVolume.makeFolder()
        let source = try await texturedClip(in: folder)
        let movie = folder.appending(path: "preview.mkv")
        try await Transcoder.run(
            MediaInput.open(source), plan: TranscodePlan(container: .mkv, video: .copy, audio: nil), to: movie
        ) { _ in }
        let times = [0.25, 0.75, 1.25, 1.75, 2.25, 2.75]
        let indexed = try await MediaPreview(videoAt: movie).frames(at: times, width: 160, exactFrame: true)
        let frames = try await CompressionPreview.leadingFrames(MediaInput.open(movie), times: times, width: 160)
        #expect(frames.count == times.count)
        for (frame, reference) in zip(frames, indexed) {
            #expect(try PixelBuffer(cgImage: frame).rgba == PixelBuffer(cgImage: reference).rgba)
        }
    }

    @Test(.enabled(if: Self.canEncodeHEVC), arguments: ["mp4", "mov"])
    func previewComparesLastPictureWhileAudioContinues(_ container: String) async throws {
        let folder = try TestVolume.makeFolder()
        let movie = folder.appending(path: "sample.\(container)")
        let tools = try mediaFixtureTools()
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=1",
                "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=3",
                "-c:v", "h264_videotoolbox", "-b:v", "4M", "-c:a", container == "mp4" ? "aac" : "pcm_s16le",
                "-b:a", "64k", movie.path,
            ], directory: folder, tools: tools, captureOutput: false)
        let preview = try await CompressionPreview.render(
            movie, options: .video(.compress(VideoCompression(goal: .bytes(150_000)))), settings: Settings(),
            staging: StagingArea(supportDirectory: folder))
        let frames = try #require(preview?.frames)
        try #require(frames.count == 6)
        #expect(frames[5].second > 2.5)
        for pair in [frames.map(\.original), frames.map(\.output)] {
            let last = try PixelBuffer(cgImage: pair[5]).rgba
            #expect(try PixelBuffer(cgImage: pair[0]).rgba != last)
            #expect(try PixelBuffer(cgImage: pair[4]).rgba == last)
        }
    }

    @Test(.enabled(if: Self.canEncodeHEVC)) func flvPreviewLeavesTheTailForFullInspection() async throws {
        let folder = try TestVolume.makeFolder()
        let source = try await texturedClip(in: folder)
        let movie = folder.appending(path: "preview.flv")
        try await Transcoder.run(
            MediaInput.open(source), plan: TranscodePlan(container: .flv, video: .copy, audio: nil), to: movie
        ) { _ in }
        var bytes = try Data(contentsOf: movie)
        bytes.append(contentsOf: [18, 0, 0, 2, 0, 16, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 13])
        try bytes.write(to: movie)
        let inspected = try await MediaInput.open(movie)
        #expect(inspected.skippedStreams.contains(.metadata))
        var first = try #require(try inspected.demuxer)
        var second = try #require(try inspected.demuxer)
        #expect(first.skippedStreams.contains(.metadata))
        let initial = try #require(try first.nextPacket())
        #expect(try first.nextPacket() != initial)
        #expect(try second.nextPacket() == initial)
        try bytes.write(to: movie, options: .atomic)
        #expect(throws: FormatError.io("FLV source changed")) { try inspected.demuxer }
        bytes.removeLast()
        try bytes.write(to: movie)
        await #expect(throws: FormatError.corrupt("truncated FLV tag")) { try await MediaInput.open(movie) }
        let preview = try await CompressionPreview.render(
            movie, options: .video(.compress(VideoCompression(goal: .bytes(Self.targetBytes)))), settings: Settings(),
            staging: StagingArea(supportDirectory: folder))
        #expect(preview?.sampleDuration == 3)
        #expect(preview?.frames.count == 6)
    }

    @Test func flvPreviewMeasuresMissingDuration() async throws {
        let source = try fixture()
        let movie = source.deletingLastPathComponent().appending(path: "duration.flv")
        try await Transcoder.run(
            MediaInput.open(source), plan: TranscodePlan(container: .flv, video: .copy, audio: nil), to: movie
        ) { _ in }
        var bytes = try Data(contentsOf: movie)
        let field = try #require(bytes.range(of: Data("duration".utf8)))
        bytes.resetBytes(in: (field.upperBound + 1)..<(field.upperBound + 9))
        try bytes.write(to: movie)
        let preview = try await MediaInput.open(movie, forPreview: true)
        #expect(preview.duration == 1_958 * Nanoseconds.perMillisecond)
        #expect(try preview.demuxer?.duration == preview.duration)
        #expect(preview.video?.codec == .h264)
    }

    @Test func videoCopyBudgetCountsOnlyVisiblePackets() async throws {
        let ordinary = try fixture()
        let hiddenTail = try #require(
            Bundle.module.url(forResource: "h264-empty-nal-tail", withExtension: "mp4", subdirectory: "Resources"))
        for url in [ordinary, hiddenTail] {
            let track = try #require(try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first)
            let bytes = try await videoPayloads(url).reduce(Int64(0)) { $0 + Int64($1.count) }
            if url == hiddenTail { #expect(try await track.load(.totalSampleDataLength) > bytes) }
            #expect(try await VideoCompressor.copiedVideoFillsTarget(track, target: bytes))
            #expect(try await !VideoCompressor.copiedVideoFillsTarget(track, target: bytes + 1))
        }
        let edited = try #require(
            Bundle.module.url(forResource: "x265-pq", withExtension: "mp4", subdirectory: "Resources"))
        let track = try #require(try await AVURLAsset(url: edited).loadTracks(withMediaType: .video).first)
        #expect(try await !VideoCompressor.copiedVideoFillsTarget(track, target: 1))
    }

    @Test func sizeCorrectionKeepsTheClosestVerifiedFit() async throws {
        func search(_ sizes: [Int], failure: (any Error)? = nil) async throws -> [Int] {
            let folder = try TestVolume.makeFolder()
            var rates: [Int] = []
            let result = try await VideoCompressor.bestFit(target: 200_000, bitrate: 392_000, audioBitrate: 0) { rate in
                if rates.count == sizes.count, let failure { throw failure }
                let size = try #require(sizes.dropFirst(rates.count).first)
                rates.append(rate)
                let url = folder.appending(path: "\(rates.count).mp4")
                try Data(repeating: 1, count: size).write(to: url)
                return (url, Int64(size))
            }
            let expected = sizes.filter { $0 <= 200_000 }.max()
            let retained = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            #expect(retained == [result.url?.lastPathComponent].compactMap { $0 })
            #expect(try result.url.map { try Data(contentsOf: $0).count } == expected)
            #expect(Int(result.smallest) == sizes.min())
            return rates
        }
        let undershoot = try await search([142_000, 183_000, 193_000])
        try #require(undershoot.count == 3)
        #expect(undershoot[2] > undershoot[1])
        let overshoot = try await search([142_000, 203_000, 191_000])
        try #require(overshoot.count == 3)
        #expect(overshoot[0] < overshoot[2] && overshoot[2] < overshoot[1])
        _ = try await search([184_000])
        _ = try await search([142_000, 192_000])
        _ = try await search([142_000, 183_000, 201_000])
        _ = try await search([142_000, 137_000])
        _ = try await search([232_000, 213_000])
        _ = try await search([142_000, 183_000], failure: AssetWriterSink.failure(AVError(.diskFull)))
        await #expect(throws: EngineError.encodeFailed("asset writer failed")) {
            try await search([142_000, 183_000], failure: AssetWriterSink.failure(nil))
        }
        await #expect(throws: CancellationError.self) {
            try await search([142_000, 183_000], failure: CancellationError())
        }
    }

    @Test func bitrateCompressionMeetsByteBoundsAndDecodes() async throws {
        let url = try await texturedClip(in: TestVolume.makeFolder())
        let before = try #require(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(before > Self.targetBytes)
        let result = try output(try await run(VideoCompression(goal: .bytes(Self.targetBytes)), on: url))
        let bytes = try #require(try result.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(bytes <= Self.targetBytes)
        #expect(Double(bytes) >= Double(Self.targetBytes) * 0.92)
        let opened = try await MediaInput.open(result)
        #expect(opened.video?.codec == .hevc)
        #expect(opened.container == .mp4)
        guard case .asset(let asset, let video?, _) = opened.backend else {
            Issue.record("expected an MP4 video track")
            return
        }
        let descriptions = try await video.load(.formatDescriptions)
        #expect(descriptions.first.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_HEVC)
        let reader = try AssetTrackReader(asset: asset, track: video, number: 1, mode: .frames)
        var count = 0
        while try await reader.nextFrame() != nil { count += 1 }
        #expect(count == Self.clipFrames)
    }

    @Test(.enabled(if: Self.canEncodeHEVC)) func qualityCompressionKeepsOriginalWhenOutputWouldGrow() async throws {
        let folder = try TestVolume.makeFolder()
        let textured = try await texturedClip(in: folder)
        let originalInput = try await MediaInput.open(textured)
        let source = folder.appending(path: "efficient.mp4")
        let lowRate = VideoEncoding(
            codec: .hevc, width: Self.clipWidth, height: Self.clipHeight,
            frameDuration: originalInput.frameDuration, bitrate: 20_000)
        try await Transcoder.run(
            originalInput,
            plan: TranscodePlan(container: .mp4, video: .encode(lowRate, FrameEdit()), audio: nil), to: source
        ) { _ in }
        let original = try Data(contentsOf: source)
        let efficient = try await MediaInput.open(source)
        var highQuality = lowRate
        highQuality.bitrate = nil
        highQuality.quality = 1
        let candidate = folder.appending(path: "candidate.mp4")
        try await Transcoder.run(
            efficient,
            plan: TranscodePlan(container: .mp4, video: .encode(highQuality, FrameEdit()), audio: nil), to: candidate
        ) { _ in }
        #expect(try Data(contentsOf: candidate).count > original.count)
        let opened = try await MediaInput.open(candidate)
        guard case .asset(let asset, let video?, _) = opened.backend else {
            Issue.record("Expected a playable compression candidate")
            return
        }
        let reader = try AssetTrackReader(asset: asset, track: video, number: 1, mode: .frames)
        var frames = 0
        while try await reader.nextFrame() != nil { frames += 1 }
        #expect(frames == Self.clipFrames)
        let outcome = try await run(VideoCompression(goal: .quality(1)), on: source)
        #expect(outcome == .skipped(.outputNotSmaller))
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func targetAboveOriginalKeepsBytesWithoutEncoding() async throws {
        let url = try fixture()
        let original = try Data(contentsOf: url)
        let result = try await run(VideoCompression(goal: .bytes(10_000_000)), on: url)
        #expect(result == .skipped(.alreadyDone))
        #expect(try Data(contentsOf: url) == original)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == [
                url.lastPathComponent
            ])
    }

    @Test func targetEqualToOriginalKeepsBytesWithoutEncoding() async throws {
        let url = try fixture()
        let original = try Data(contentsOf: url)
        let result = try await run(VideoCompression(goal: .bytes(Int64(original.count))), on: url)
        #expect(result == .skipped(.alreadyDone))
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func stagedCompressionMeetsByteBoundsBeforeCommit() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "VideoStaging-\(UUID().uuidString)")
        TestTemporaryFolders.register(folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try await texturedClip(in: folder)
        let original = try Data(contentsOf: url)
        let settings = Settings()
        let compression = VideoCompression(goal: .bytes(Self.targetBytes))
        let request = OperationRequest(op: .videoCompress, options: .video(.compress(compression)), inputs: [url])
        let batch = OperationPlanner.batch(for: request, settings: settings)
        let work = try #require(batch.items.first)
        let context = ItemContext(
            settings: settings, staging: StagingArea(supportDirectory: folder), progress: { _ in })
        defer { context.removeStaging() }
        let result = try await work.body(context)
        guard case .replace(_, let staged) = result else {
            Issue.record("expected a staged replacement")
            return
        }
        let bytes = try #require(try staged.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(bytes <= Self.targetBytes)
        #expect(Double(bytes) >= Double(Self.targetBytes) * 0.92)
        #expect(try Data(contentsOf: url) == original)
        let opened = try await MediaInput.open(staged.url)
        #expect(opened.video?.codec == .hevc)
    }

    @Test func unreachableTargetKeepsOriginalBytesAndReportsSmallest() async throws {
        let url = try fixture()
        let original = try Data(contentsOf: url)
        let result = try await run(VideoCompression(goal: .bytes(128)), on: url)
        guard case .failed(.targetUnreachable(let smallest)) = result else {
            Issue.record("expected targetUnreachable, got \(result)")
            return
        }
        #expect(smallest > 128)
        #expect(try Data(contentsOf: url) == original)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == [
                url.lastPathComponent
            ])
    }

    @Test func scaledAACFallsBackWhenEncodingVideoToSize() async throws {
        let original = try fixture()
        let url = original.deletingLastPathComponent().appending(path: "scaled.mov")
        let movie = AVMutableMovie(url: original)
        let audio = try #require(try await movie.loadTracks(withMediaType: .audio).first)
        let range = try await audio.load(.timeRange)
        audio.scaleTimeRange(range, toDuration: CMTimeMultiply(range.duration, multiplier: 2))
        try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
        let input = try await MediaInput.open(url)
        let track = try #require(input.audio)
        let stage = try await PacketCopyStage(input: input, track: track, number: 2, start: 0, end: .max)
        await #expect(throws: EngineError.audioCopyTimingUnsupported) {
            while stage.nextTime != nil { _ = try await stage.pull() }
        }

        let library = PresetLibrary(supportDirectory: url.deletingLastPathComponent())
        var preset = try #require(library.bundled.first { $0.id == "discord" })
        preset.video?.maxWidth = 128
        preset.video?.maxBytes = 260_000
        let result = try output(try await run(VideoCompression(goal: .platform(preset)), on: url))
        let bytes = try #require(try result.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(bytes <= 252_200)
        let opened = try await MediaInput.open(result)
        #expect(opened.displaySize.width == 128)
        #expect(opened.audio?.codec == .aac)
        let packets = try await payloads(result, video: false)
        #expect(!packets.isEmpty)
        #expect(packets.reduce(0) { $0 + $1.count } < 64_000)
    }

    @Test func nativeAACWithChangingFormatsRefusesSingleFormatCopy() async throws {
        let original = try fixture()
        let url = original.deletingLastPathComponent().appending(path: "joined.mov")
        let surround = try #require(
            Bundle.module.url(forResource: "ffmpeg-aac-40-center", withExtension: "m4a", subdirectory: "Resources"))
        let asset = AVURLAsset(url: surround, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let source = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        let movie = AVMutableMovie(url: original)
        let audio = try #require(try await movie.loadTracks(withMediaType: .audio).first)
        try audio.insertTimeRange(
            try await source.load(.timeRange), of: source, at: try await audio.load(.timeRange).end,
            copySampleData: false)
        try movie.writeHeader(to: url, fileType: .mov, options: .addMovieHeaderToDestination)
        let input = try await MediaInput.open(url)
        let track = try #require(input.audio)
        try #require(track.codec == .aac)
        guard case .asset(_, _, let native?) = input.backend else {
            Issue.record("expected native audio")
            return
        }
        let formats = try await native.load(.formatDescriptions)
        try #require(formats.count == 2)
        await #expect(throws: EngineError.unsupportedCodec(MediaCodec.aac.displayName)) {
            _ = try await PacketCopyStage(input: input, track: track, number: 2, start: 0, end: .max)
        }
    }

    @Test func smallPlatformClipRemuxesWithoutReencodingVideo() async throws {
        let url = try fixture()
        let before = try await videoPayloads(url)
        let library = PresetLibrary(supportDirectory: FileManager.default.temporaryDirectory)
        let preset = try #require(library.bundled.first { $0.id == "discord" })
        let result = try output(try await run(VideoPlanner.compression(for: preset, settings: Settings()), on: url))
        #expect(try await videoPayloads(result) == before)
        let opened = try await MediaInput.open(result)
        #expect(opened.video?.codec == .h264)
        #expect(opened.audio?.codec == .aac)
    }

    @Test(.enabled(if: Self.canEncodeHEVC)) func editedPresetProducesMOVWithHEVC() async throws {
        let url = try fixture()
        let soundtrack = try await payloads(url, video: false)
        try #require(!soundtrack.isEmpty)
        let library = PresetLibrary(supportDirectory: FileManager.default.temporaryDirectory)
        var preset = try #require(library.bundled.first { $0.id == "discord" })
        preset.video?.formats = ["mov"]
        preset.video?.videoCodec = "hevc"
        let result = try output(try await run(VideoCompression(goal: .platform(preset)), on: url))
        let opened = try await MediaInput.open(result)
        #expect(result.pathExtension == "mov")
        #expect(try await payloads(result, video: false) == soundtrack)
        #expect(opened.container == .mov)
        #expect(opened.video?.codec == .hevc)
        #expect(opened.audio?.codec == .aac)
        guard case .asset(_, let video?, _) = opened.backend else {
            Issue.record("expected MOV video track")
            return
        }
        let descriptions = try await video.load(.formatDescriptions)
        #expect(descriptions.first.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_HEVC)
    }

    @Test func editedPresetKeepsListedSourceFormat() async throws {
        let url = try fixture()
        let library = PresetLibrary(supportDirectory: FileManager.default.temporaryDirectory)
        var preset = try #require(library.bundled.first { $0.id == "discord" })
        preset.video?.formats = ["mov", "mp4"]
        let result = try output(try await run(VideoCompression(goal: .platform(preset)), on: url))
        #expect(result.pathExtension == "mp4")
        #expect(try await MediaInput.open(result).container == .mp4)
    }

    @Test(arguments: [true, false]) func editedPresetProducesWebMWithVP9AndOpus(targeted: Bool) async throws {
        let url = try fixture()
        let library = PresetLibrary(supportDirectory: try TestVolume.makeFolder())
        var preset = try #require(library.bundled.first { $0.id == "discord" })
        preset.video?.formats = ["webm"]
        preset.video?.videoCodec = "vp9"
        preset.video?.audioCodec = "opus"
        if !targeted { preset.video?.maxBytes = nil }
        try library.save(preset)
        let edited = try #require(try library.preset(id: "discord"))
        let result = try output(try await run(VideoCompression(goal: .platform(edited)), on: url))
        let opened = try await MediaInput.open(result)
        #expect(result.pathExtension == "webm")
        #expect(opened.container == .webm)
        #expect(opened.video?.codec == .vp9)
        #expect(opened.audio?.codec == .opus)
    }

    @Test(arguments: [
        ([String](), "h264", "aac"),
        (["avi"], "h264", "aac"),
        (["webm"], "hevc", "opus"),
        (["mov", "webm"], "h264", "aac"),
        (["mkv"], "av1", "aac"),
        (["mkv"], "vp9", "mp3"),
    ])
    func unsupportedEditedPresetCannotBeSavedOrRun(formats: [String], videoCodec: String, audioCodec: String)
        async throws
    {
        let folder = try TestVolume.makeFolder()
        let library = PresetLibrary(supportDirectory: folder)
        var preset = try #require(library.bundled.first { $0.id == "discord" })
        preset.video?.formats = formats
        preset.video?.videoCodec = videoCodec
        preset.video?.audioCodec = audioCodec
        #expect(throws: EngineError.invalidInput(.unsupportedVideoPreset)) {
            try library.save(preset)
        }
        #expect(try library.overrides().isEmpty)

        let url = try fixture()
        let original = try Data(contentsOf: url)
        let result = try await run(VideoCompression(goal: .platform(preset)), on: url)
        #expect(result == .failed(.invalidInput(.unsupportedVideoPreset)))
        #expect(try Data(contentsOf: url) == original)
    }

    @Test(arguments: [
        AspectRange(min: AspectRatio(width: 2, height: 1), max: AspectRatio(width: 1, height: 1), fit: .crop),
        AspectRange(min: AspectRatio(width: .nan, height: 1), max: AspectRatio(width: 2, height: 1), fit: .crop),
    ])
    func malformedAspectPreservesOriginal(aspect: AspectRange) async throws {
        let url = try fixture()
        let original = try Data(contentsOf: url)
        let library = PresetLibrary(supportDirectory: FileManager.default.temporaryDirectory)
        var preset = try #require(library.bundled.first { $0.id == "instagram" })
        preset.video?.aspect = aspect

        let result = try await run(VideoCompression(goal: .platform(preset)), on: url)

        #expect(result == .failed(.invalidInput(.invalidNumericParameter)))
        #expect(try Data(contentsOf: url) == original)
    }

    @Test func instagramCropsToPortraitWithoutStretching() async throws {
        let url = try fixture()
        let library = PresetLibrary(supportDirectory: FileManager.default.temporaryDirectory)
        let preset = try #require(library.bundled.first { $0.id == "instagram" })
        let result = try output(try await run(VideoPlanner.compression(for: preset, settings: Settings()), on: url))
        let opened = try await MediaInput.open(result)
        #expect(opened.displaySize == PixelSize(width: 54, height: 96))
        #expect(opened.video?.codec == .h264)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: result))
        let (frame, _) = try await generator.image(at: .zero)
        let pixels = try PixelBuffer(cgImage: frame)
        #expect(pixels.width == 54 && pixels.height == 96)
        let sourceGenerator = AVAssetImageGenerator(asset: AVURLAsset(url: try fixture()))
        let (sourceFrame, _) = try await sourceGenerator.image(at: .zero)
        let sourcePixels = try PixelBuffer(cgImage: sourceFrame)
        let cropOrigin = (sourcePixels.width - 54) / 2
        func columnMeans(_ image: PixelBuffer, from origin: Int) -> [Double] {
            (0..<54).map { x in
                (0..<image.height).reduce(0.0) { sum, y in
                    sum + Double(image.rgba[(y * image.width + origin + x) * 4])
                } / Double(image.height)
            }
        }
        let difference =
            zip(columnMeans(pixels, from: 0), columnMeans(sourcePixels, from: cropOrigin))
            .map { abs($0 - $1) }.reduce(0, +) / 54
        // A stretched crop shifts the bars visibly.
        #expect(difference < 12, "mean column difference \(difference)")
    }

    @Test func lineOverFiveMinutesFailsBeforeReplacingOriginal() async throws {
        let source = try fixture()
        let input = try await MediaInput.open(source)
        let track = try #require(input.video)
        let stage = try await PacketCopyStage(input: input, track: track, number: 1, start: 0, end: input.duration)
        let packet = try #require(try await stage.pull().first)
        var longTrack = track
        let longDuration = 301 * Nanoseconds.perSecond
        longTrack.defaultDuration = longDuration
        let url = source.deletingLastPathComponent().appending(path: "long.mkv")
        var muxer = try MatroskaMuxer(url: url, tracks: [longTrack], webm: false)
        var longPacket = packet
        longPacket.timestamp = 0
        longPacket.duration = longDuration
        try muxer.write(longPacket)
        try muxer.finish()
        let original = try Data(contentsOf: url)
        let library = PresetLibrary(supportDirectory: FileManager.default.temporaryDirectory)
        let preset = try #require(library.bundled.first { $0.id == "line" })
        let result = try await run(VideoPlanner.compression(for: preset, settings: Settings()), on: url)
        #expect(result == .failed(.invalidInput(.tooLong(limitSeconds: 300))))
        #expect(try Data(contentsOf: url) == original)
    }

    private func videoPayloads(_ url: URL) async throws -> [Data] {
        try await payloads(url, video: true)
    }

    private func payloads(_ url: URL, video: Bool) async throws -> [Data] {
        let input = try await MediaInput.open(url)
        let track = try #require(video ? input.video : input.audio)
        let stage = try await PacketCopyStage(input: input, track: track, number: 1, start: 0, end: input.duration)
        var payloads: [Data] = []
        while stage.nextTime != nil { payloads += try await stage.pull().map(\.payload) }
        return payloads
    }

    private func texturedClip(in folder: URL) async throws -> URL {
        let url = folder.appending(path: "textured.mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Self.clipWidth,
                AVVideoHeightKey: Self.clipHeight,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000],
            ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Self.clipWidth, kCVPixelBufferHeightKey as String: Self.clipHeight,
            ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? EngineError.encodeFailed("fixture writer start") }
        writer.startSession(atSourceTime: .zero)
        var random: UInt64 = 1
        for index in 0..<Self.clipFrames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            let pool = try #require(adaptor.pixelBufferPool)
            var created: CVPixelBuffer?
            let status = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created)
            #expect(status == kCVReturnSuccess)
            let frame = try #require(created)
            CVPixelBufferLockBaseAddress(frame, [])
            let base = try #require(CVPixelBufferGetBaseAddress(frame))
            let rowBytes = CVPixelBufferGetBytesPerRow(frame)
            for y in 0..<Self.clipHeight {
                let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
                for x in 0..<Self.clipWidth {
                    random = random &* 6_364_136_223_846_793_005 &+ 1
                    let grain = Int(random >> 59)
                    let inSquare = (x + index * 3) % Self.clipWidth < 60 && y > 40 && y < 140
                    row[x * 4] = UInt8(clamping: (inSquare ? 220 : x * 255 / Self.clipWidth) + grain)
                    row[x * 4 + 1] = UInt8(clamping: y * 255 / Self.clipHeight + grain)
                    row[x * 4 + 2] = UInt8(clamping: (index * 2) % 255 + grain)
                    row[x * 4 + 3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(frame, [])
            guard adaptor.append(frame, withPresentationTime: CMTime(value: Int64(index), timescale: Self.clipFPS))
            else {
                throw writer.error ?? EngineError.encodeFailed("fixture append")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
        return url
    }
}
