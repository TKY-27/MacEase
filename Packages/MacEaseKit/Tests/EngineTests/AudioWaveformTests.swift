import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct AudioWaveformTests {
    @Test func peaksKeepQuietIntervalsAndBothChannels() async throws {
        let folder = try AudioSignals.temporaryFolder()
        let url = folder.appending(path: "wave.wav")
        let rate = 48_000.0
        var samples = [Float](repeating: 0, count: 96_000)
        samples[12_000 * 2] = 0.75
        samples[36_000 * 2 + 1] = -0.5
        try await AudioSignals.write(samples, to: url, format: .wav, sampleRate: rate)
        let summary = try await AudioWaveform.load(url: url, bins: 4)
        #expect(summary.sampleRate == rate)
        #expect(summary.duration == 1)
        #expect(summary.peaks == [0, 0.75, 0, 0.5])
        let detail = try await AudioWaveform.load(url: url, range: 0.5..<1, bins: 2)
        #expect(detail.start == 0.5)
        #expect(detail.peaks == [0, 0.5])
    }

    @Test func videoWaveformFollowsTheSoundtrackAndSkipsSilentVideos() async throws {
        let video = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac.mp4", withExtension: nil, subdirectory: "Resources"))
        let summary = try #require(try await AudioWaveform.load(videoURL: video, bins: 8))
        #expect(summary.peaks.count == 8)
        #expect(abs(summary.duration - 2) < 0.1)
        #expect(summary.peaks.allSatisfy { $0 > 0.05 })
        let silent = try #require(
            Bundle.module.url(forResource: "x265-hlg.mov", withExtension: nil, subdirectory: "Resources"))
        #expect(try await AudioWaveform.load(videoURL: silent) == nil)
    }

    @Test func concurrentPreviewsReleaseTheirStagingWhenTheSourceIsDropped() async throws {
        let folder = try AudioSignals.temporaryFolder()
        let url = folder.appending(path: "wave.flac")
        try await AudioSignals.write(AudioSignals.music(), to: url, format: .flac)
        let staging = StagingArea(supportDirectory: folder)
        let outputs: [URL]
        do {
            let preview = try await AudioPreviewSource.openForPreviewPlayback(url, staging: staging)
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await preview.playbackURL()
            }
            await #expect(throws: CancellationError.self) { try await cancelled.value }
            async let first = preview.playbackURL()
            async let second = preview.playbackURL()
            outputs = try await [first, second]
            #expect(outputs[0] == outputs[1])
            #expect(FileManager.default.fileExists(atPath: outputs[0].path))
            try Data([0]).write(to: url)
            await #expect(throws: EngineError.self) { try await preview.playbackURL() }
        }
        for output in outputs {
            #expect(!FileManager.default.fileExists(atPath: output.deletingLastPathComponent().path))
        }
        let registry = try Data(contentsOf: folder.appending(path: "staging.json"))
        #expect(try JSONDecoder().decode([String].self, from: registry).isEmpty)
    }

    @Test func previewSourceRefusesChangedOriginal() async throws {
        let folder = try AudioSignals.temporaryFolder()
        let url = folder.appending(path: "wave.wav")
        try await AudioSignals.write(AudioSignals.music(), to: url, format: .wav)
        let preview = try await AudioPreviewSource.open(url, staging: StagingArea(supportDirectory: folder))
        #expect(try await preview.playbackURL() == url)
        try Data([0]).write(to: url)
        await #expect(throws: EngineError.self) { try await preview.playbackURL() }
        await preview.close()
    }
}
