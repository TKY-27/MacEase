import AVFoundation
import Formats
import Foundation
import Synchronization
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct AudioReviewTests {
    @Test(arguments: [AudioFormat.ogg, .opus])
    func reopenedOggUsesOnlyTheInspectedFile(format: AudioFormat) async throws {
        let url = try AudioSignals.temporaryFolder().appending(path: "input." + format.fileExtension)
        let samples = AudioSignals.music(seconds: 0.25, sampleRate: 48_000)
        try await AudioSignals.write(samples, to: url, format: format, sampleRate: 48_000)
        let input = try AudioInput(url: url)
        let fresh = try OggAudioReader(url: url)
        let reopened = try input.open()
        var count = 0
        while let expected = try fresh.read() {
            let actual = try reopened.read()
            #expect(actual == expected)
            count += expected.count
        }
        #expect(count == samples.count)
        #expect(try reopened.read() == nil)
        #expect(try await input.tags() == fresh.tags)

        try Data(contentsOf: url).write(to: url, options: .atomic)
        #expect(throws: EngineError.unexpected("Ogg source changed")) { try input.open() }
        await #expect(throws: EngineError.unexpected("Ogg source changed")) { try await input.tags() }
    }

    @Test(arguments: [AudioFormat.ogg, .opus])
    func oggCreationRefusesExistingFiles(format: AudioFormat) throws {
        let folder = try AudioSignals.temporaryFolder()
        let existing = folder.appending(path: "sound." + format.fileExtension)
        let original = Data([1, 2, 3])
        try original.write(to: existing)
        let reason = String(cString: strerror(EEXIST))
        #expect(throws: EngineError.unexpected("cannot create \(existing.lastPathComponent): \(reason)")) {
            _ = try AudioFileEncoder(
                url: existing, target: AudioTarget(format: format, kilobits: 128), sampleRate: 48_000, channels: 2)
        }
        #expect(try Data(contentsOf: existing) == original)
    }

    @Test func onlyDiskFullDuringRefinementKeepsAnEarlierFit() async throws {
        let folder = try AudioSignals.temporaryFolder()
        let source = folder.appending(path: "sound.m4a")
        try Data([1]).write(to: source)
        let context = ItemContext(
            settings: Settings(), staging: StagingArea(supportDirectory: folder), progress: { _ in })
        defer { context.removeStaging() }
        let fit = Data(repeating: 2, count: 900)
        var partial: URL?
        func search(failure: any Error, initially: Bool = false) async throws -> URL {
            try await AudioJob.bestFit(
                for: source, format: .m4aAAC, context: context, bytes: 1_000,
                supported: [128, 160, 192, 224, 256, 320], planned: 320
            ) { rate, staged in
                if !initially && rate == 320 {
                    try Data(repeating: 1, count: 2_000).write(to: staged)
                } else if rate == 160 {
                    try fit.write(to: staged)
                } else {
                    partial = staged
                    try Data([3]).write(to: staged)
                    throw failure
                }
            }
        }
        let diskErrors: [any Error] = [
            POSIXError(.ENOSPC), POSIXError(.EDQUOT), CocoaError(.fileWriteOutOfSpace), AVError(.diskFull),
            NSError(
                domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC)]),
        ]
        for failure in diskErrors {
            partial = nil
            let result = try await search(failure: failure)
            #expect(try Data(contentsOf: result) == fit)
            let failedOutput = try #require(partial)
            #expect(!FileManager.default.fileExists(atPath: failedOutput.path))
        }
        await #expect(throws: POSIXError(.ENOSPC)) { try await search(failure: POSIXError(.ENOSPC), initially: true) }
        await #expect(throws: POSIXError(.EIO)) { try await search(failure: POSIXError(.EIO)) }
        await #expect(throws: CancellationError.self) { try await search(failure: CancellationError()) }
        await #expect(throws: EngineError.decodeFailed("truncated")) {
            try await search(failure: EngineError.decodeFailed("truncated"))
        }
        #expect(try Data(contentsOf: source) == Data([1]))
    }

    @Test func extractedPCMRetainsSilenceAcrossTimestampGap() async throws {
        let folder = try AudioSignals.temporaryFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let source = folder.appending(path: "sparse.mkv")
        let output = folder.appending(path: "sparse.wav")
        let rate: Int64 = 48_000
        let laterFrame: Int64 = 12_000
        let track = MediaTrack(
            number: 1, kind: .audio(sampleRate: Double(rate), channels: 1),
            codec: .pcm(bits: 16, float: false, bigEndian: false))
        var muxer = try MatroskaMuxer(url: source, tracks: [track], webm: false)
        try muxer.write(
            MediaPacket(
                track: 1, timestamp: 0, duration: 4 * Nanoseconds.perSecond / rate, isKeyframe: true,
                payload: Data(repeating: 0x40, count: 8)))
        try muxer.write(
            MediaPacket(
                track: 1, timestamp: laterFrame * Nanoseconds.perSecond / rate,
                duration: 4 * Nanoseconds.perSecond / rate, isKeyframe: true,
                payload: Data(repeating: 0xC0, count: 8)))
        try muxer.finish()

        let input = try await MediaInput.open(source)
        let audio = try #require(input.audio)
        try await VideoAudio.encode(
            input, track: audio, sampleRate: Double(rate), target: AudioTarget(format: .wav, kilobits: 0),
            to: output
        ) { _ in }

        let (_, samples) = try AudioSignals.decode(output)
        #expect(samples.count == Int(laterFrame) + 4)
        #expect(samples.prefix(4).allSatisfy { $0 > 0 })
        #expect(samples[4..<Int(laterFrame)].allSatisfy { $0 == 0 })
        #expect(samples.suffix(4).allSatisfy { $0 < 0 })
    }

    @Test func targetSizeDoesNotReserveSpaceForSourceTags() async throws {
        let folder = try AudioSignals.temporaryFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let source = folder.appending(path: "tagged.opus")
        let tags = AudioTags(
            title: String(repeating: "T", count: 8_000), artist: String(repeating: "A", count: 8_000),
            album: String(repeating: "B", count: 8_000))
        try await AudioSignals.write(
            AudioSignals.music(seconds: 2, sampleRate: 48_000, channels: 1), to: source, format: .opus,
            sampleRate: 48_000, channels: 1, kilobits: 256, tags: tags)
        let target: Int64 = 58_000
        let context = ItemContext(
            settings: Settings(), staging: StagingArea(supportDirectory: folder), progress: { _ in })
        defer { context.removeStaging() }

        let result = try await AudioJob.run(.compress(.targetBytes(target)), on: source, context: context)

        guard case .replace(_, let staged) = result else {
            Issue.record("expected a compressed audio output")
            return
        }
        let size = try #require(staged.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(Int64(size) <= target)
        #expect(Int64(size) > target - 24_000)
        #expect(try await AudioInput(url: staged.url).tags().isEmpty)
        #expect(context.warnings.isEmpty)
        #expect(try await AudioInput(url: source).tags() == tags)
    }

    @Test func shortOpusFitsWithoutSweepingEveryBitrate() async throws {
        let folder = try AudioSignals.temporaryFolder()
        let source = folder.appending(path: "brief.opus")
        try await AudioSignals.write(
            AudioSignals.music(seconds: 0.3, sampleRate: 48_000), to: source, format: .opus,
            sampleRate: 48_000, kilobits: 320)
        let attempts = Mutex(0)
        let context = ItemContext(
            settings: Settings(), staging: StagingArea(supportDirectory: folder),
            phase: { phase in if phase == .encoding { attempts.withLock { $0 += 1 } } }, progress: { _ in })
        defer { context.removeStaging() }

        let result = try await AudioJob.run(.compress(.targetBytes(10_000)), on: source, context: context)
        guard case .replace(_, let staged) = result else {
            Issue.record("expected a compressed audio output")
            return
        }
        let size = try #require(staged.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect((9_200...10_000).contains(size))
        #expect((1...11).contains(attempts.withLock { $0 }))
        #expect(try AudioSignals.decode(staged.url).samples.count == 28_800)
    }

    @Test func targetSizeReachesMinimumBitrateAcrossContainerOverhead() async throws {
        let folder = try AudioSignals.temporaryFolder()
        defer {
            do {
                try FileManager.default.removeItem(at: folder)
            } catch {
                Issue.record("failed to remove audio test folder: \(error)")
            }
        }
        let source = folder.appending(path: "brief.opus")
        let minimum = folder.appending(path: "minimum.opus")
        try await AudioSignals.write(
            AudioSignals.music(seconds: 0.1, sampleRate: 48_000, channels: 1), to: source, format: .opus,
            sampleRate: 48_000, channels: 1, kilobits: 256)
        let input = try AudioInput(url: source)
        let lowest = try #require(
            AudioFormat.opus.supportedKilobits(sampleRate: input.sampleRate, channels: input.channels).first)
        let baseline = try AudioFileEncoder(
            url: minimum, target: AudioTarget(format: .opus, kilobits: lowest), sampleRate: input.sampleRate,
            channels: input.channels)
        let decoded = try input.open()
        while let chunk = try decoded.read() { try await baseline.write(chunk) }
        try await baseline.finish()
        let target = try #require(minimum.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let context = ItemContext(
            settings: Settings(), staging: StagingArea(supportDirectory: folder), progress: { _ in })
        defer { context.removeStaging() }

        let result = try await AudioJob.run(.compress(.targetBytes(Int64(target))), on: source, context: context)

        guard case .replace(_, let staged) = result else {
            Issue.record("expected a compressed audio output")
            return
        }
        let size = try #require(staged.url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size <= target)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func unreachableTaggedTargetReportsMinimumEncodedSize() async throws {
        let folder = try AudioSignals.temporaryFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let source = folder.appending(path: "short.opus")
        let minimum = folder.appending(path: "minimum.opus")
        let samples = AudioSignals.music(seconds: 0.5, sampleRate: 48_000, channels: 1)
        let tags = AudioTags(
            title: String(repeating: "T", count: 5_000), artist: String(repeating: "A", count: 5_000),
            album: String(repeating: "B", count: 5_000), artwork: AudioSignals.pngArtwork())
        try await AudioSignals.write(
            samples, to: source, format: .opus, sampleRate: 48_000, channels: 1, kilobits: 256, tags: tags)
        let input = try AudioInput(url: source)
        let lowest = try #require(
            AudioFormat.opus.supportedKilobits(sampleRate: input.sampleRate, channels: input.channels).first)
        let baseline = try AudioFileEncoder(
            url: minimum, target: AudioTarget(format: .opus, kilobits: lowest), sampleRate: input.sampleRate,
            channels: input.channels, bitDepth: input.bitDepth, isFloat: input.isFloat)
        let decoded = try input.open()
        while let chunk = try decoded.read() { try await baseline.write(chunk) }
        try await baseline.finish()
        let expected = try #require(minimum.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let context = ItemContext(
            settings: Settings(), staging: StagingArea(supportDirectory: folder), progress: { _ in })
        defer { context.removeStaging() }

        try #require(expected > 1)
        let limit = Int64(expected) - 1
        do {
            _ = try await AudioJob.run(.compress(.targetBytes(limit)), on: source, context: context)
            Issue.record("expected unreachable target below the minimum of \(expected) bytes")
        } catch EngineError.targetUnreachable(let smallestBytes) {
            #expect(smallestBytes == Int64(expected))
            #expect(FileManager.default.fileExists(atPath: source.path))
            #expect(try await AudioInput(url: source).tags() == tags)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }
}
