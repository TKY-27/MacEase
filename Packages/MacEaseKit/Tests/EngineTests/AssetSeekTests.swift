import AVFoundation
import Formats
import Foundation
import Testing

@testable import Engine

struct AssetSeekTests {
    @Test(arguments: [1000, 1001])
    func fractionalNanosecondCutsMatchSequentialReads(ticksPerFrame: Int) async throws {
        let name = ticksPerFrame == 1000 ? "seek-30" : "seek-30000_1001"
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "mov", subdirectory: "Resources"))
        let input = try await MediaInput.open(url)
        let audio = try #require(input.audio)
        let video = try #require(input.video)
        let interval = SampleBuffers.nanoseconds(CMTime(value: Int64(ticksPerFrame), timescale: 30_000))

        func colors(start: Int64) async throws -> [[UInt8]] {
            let sampler = try await FrameSampler(
                input: input, frameDuration: interval, edit: FrameEdit(), start: start, end: .max)
            var colors: [[UInt8]] = []
            while let frame = try await sampler.next() {
                colors.append(try ImageFixtures.pixel(CGImage.make(from: frame.image), x: 16, y: 16))
            }
            return colors
        }

        func packets(_ track: MediaTrack, start: Int64, end: Int64 = .max) async throws -> [Data] {
            let copy = try await PacketCopyStage(input: input, track: track, number: 1, start: start, end: end)
            var payloads: [Data] = []
            while copy.nextTime != nil { payloads += try await copy.pull().map(\.payload) }
            return payloads
        }

        func samples(start: Int64, end: Int64 = .max) async throws -> [Float] {
            let pcm = try VideoPCMSource(input: input, track: audio, start: start, end: end)
            var samples: [Float] = []
            while let chunk = try await pcm.next() { samples += chunk.samples }
            return samples
        }

        let fullColors = try await colors(start: 0)
        let fullPackets = try await packets(video, start: 0)
        let audioBytes = try await packets(audio, start: 0).reduce(into: Data()) { $0.append($1) }
        let fullSamples = try await samples(start: 0)
        try #require(fullColors.count == 6 && Set(fullColors).count == 6)
        try #require(fullPackets.count == 6 && Set(fullPackets).count == 6)
        try #require(fullSamples.count == 6 * ticksPerFrame)
        try #require(audioBytes.count == fullSamples.count * 2)
        for index in 1...2 {
            let offset = index * ticksPerFrame
            let start = SampleBuffers.nanoseconds(CMTime(value: Int64(offset), timescale: 30_000))
            #expect(try await colors(start: start) == Array(fullColors.dropFirst(index)))
            #expect(try await packets(video, start: start) == Array(fullPackets.dropFirst(index)))
            let copied = try await packets(audio, start: start).reduce(into: Data()) { $0.append($1) }
            #expect(copied == audioBytes.dropFirst(offset * 2))
            let copiedPrefix = try await packets(audio, start: 0, end: start).reduce(into: Data()) { $0.append($1) }
            #expect(copiedPrefix == audioBytes.prefix(offset * 2))
            let prefix = try await samples(start: 0, end: start)
            #expect(prefix.count == offset)
            let clipped = try await samples(start: start)
            #expect(clipped.count == fullSamples.count - offset)
            let matches = clipped.elementsEqual(fullSamples.dropFirst(offset))
            #expect(matches)
        }
    }
}
