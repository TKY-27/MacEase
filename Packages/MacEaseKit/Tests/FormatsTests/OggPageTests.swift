import Foundation
import Testing

@testable import Formats

@Suite struct OggPageTests {
    @Test func recoversPageAfterDamagedPrefixAtEOF() throws {
        let url = ContainerFixtures.temporaryURL("damaged-prefix.ogg")
        let writer = try OggPacketWriter(url: url)
        try writer.write(Data("hello".utf8), granule: 1, last: true)
        try writer.close()
        let page = try Data(contentsOf: url)
        try (Data([0x58]) + page).write(to: url)
        let reader = try OggPacketReader(url: url)
        #expect(try reader.next()?.data == Data("hello".utf8))
    }

    @Test(arguments: [Int64(-1), -2, .min])
    func completedPageRequiresGranule(granule: Int64) throws {
        let url = ContainerFixtures.temporaryURL("missing-granule.opus")
        let encoder = try OpusAudioEncoder(channels: 1, bitrate: 64_000)
        let packet = try #require(try encoder.encode([Float](repeating: 0, count: OpusAudioEncoder.frameSamples)).first)
        let writer = try OggPacketWriter(url: url)
        try writer.writeHeader(encoder.identificationHeader)
        try writer.writeHeader(OpusHead.tagsMagic + VorbisComment.encode(AudioTags()))
        try writer.write(packet, granule: granule, last: false)
        try writer.write(packet, granule: granule, last: true)
        try writer.close()

        let failure = FormatError.corrupt(String(localized: "Ogg granule out of range"))
        #expect(throws: failure) { _ = try OggAudioReader(url: url) }
    }

    @Test func recoversGeneratedPagesAcrossReadWindows() throws {
        let seed: UInt64 = 0x4F4747
        var state = seed
        for iteration in 0..<64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            let url = ContainerFixtures.temporaryURL("generated.ogg")
            let writer = try OggPacketWriter(url: url)
            let expected = (0..<3).map { Data("packet-\(iteration)-\($0)".utf8) }
            try writer.writeHeader(expected[0])
            try writer.writeHeader(expected[1])
            try writer.write(expected[2], granule: 3, last: true)
            try writer.close()
            let original = try Data(contentsOf: url)
            let pages = original.indices.filter { original[$0...].starts(with: Data("OggS".utf8)) }
            try #require(pages.count == 3, "seed: \(seed), iteration: \(iteration)")
            let prefixCount = (1 << 16) - Int(state % 80) - 1
            var damaged = Data(repeating: 0x58, count: prefixCount)
            for index in pages.indices {
                let end = index + 1 < pages.count ? pages[index + 1] : original.endIndex
                damaged.append(original[pages[index]..<end])
                if index + 1 < pages.count {
                    state = state &* 6_364_136_223_846_793_005 &+ 1
                    let gap = index == 0 && iteration.isMultiple(of: 2) ? 150_000 : 1
                    damaged.append(Data(repeating: 0x58, count: gap + Int(state % 12)))
                }
            }
            try damaged.write(to: url)
            let reader = try OggPacketReader(url: url)
            for packet in expected {
                #expect(try reader.next()?.data == packet, "seed: \(seed), iteration: \(iteration)")
            }
            #expect(try reader.next() == nil, "seed: \(seed), iteration: \(iteration)")
        }
    }

    @Test func detectsChainedStreamAfterSyncLoss() throws {
        var chained = Data()
        for marker in [UInt8(1), 2] {
            let url = ContainerFixtures.temporaryURL("link.ogg")
            let writer = try OggPacketWriter(url: url)
            try writer.write(Data([marker]), granule: 1, last: true)
            try writer.close()
            if !chained.isEmpty { chained.append(0x58) }
            chained.append(try Data(contentsOf: url))
        }
        let url = ContainerFixtures.temporaryURL("damaged-chain.ogg")
        try chained.write(to: url)
        #expect(throws: OggReadError.chainedStream) { try OggPacketReader(url: url) }
    }

    @Test func packetsWithinPageDoNotNeedGranules() throws {
        let url = ContainerFixtures.temporaryURL("packet-granules.opus")
        let encoder = try OpusAudioEncoder(channels: 1, bitrate: 64_000)
        let frames = OpusAudioEncoder.frameSamples * 3
        let encoded = try encoder.encode([Float](repeating: 0, count: frames))
        try #require(encoded.count == 3)
        let writer = try OggPacketWriter(url: url)
        try writer.writeHeader(encoder.identificationHeader)
        try writer.writeHeader(OpusHead.tagsMagic + VorbisComment.encode(AudioTags()))
        for (index, packet) in encoded.enumerated() {
            try writer.write(
                packet, granule: Int64((index + 1) * OpusAudioEncoder.frameSamples), last: index == encoded.count - 1)
        }
        try writer.close()

        let packets = try OggPacketReader(url: url)
        _ = try packets.next()
        _ = try packets.next()
        #expect(try packets.next()?.granule == -1)
        #expect(try packets.next()?.granule == -1)
        #expect(try packets.next()?.granule == Int64(frames))
        let reader = try OggAudioReader(url: url)
        #expect(try reader.read()?.count == frames - encoder.preSkip)
        #expect(try reader.read() == nil)
    }

    @Test(arguments: [MediaCodec.vorbis, .opus])
    func continuedCommentDoesNotNeedGranule(codec: MediaCodec) throws {
        let url = ContainerFixtures.temporaryURL("continued-comment.ogg")
        let tags = AudioTags(title: String(repeating: "a", count: 70_000))
        let frames = 4_800
        let writer = try OggAudioWriter(
            url: url, codec: codec, sampleRate: 48_000, channels: 1, bitrate: 96_000, tags: tags)
        try writer.write([Float](repeating: 0, count: frames))
        try writer.finish()

        let reader = try OggAudioReader(url: url)
        #expect(reader.tags == tags)
        var decodedFrames = 0
        while let samples = try reader.read() { decodedFrames += samples.count }
        #expect(decodedFrames == frames)
    }
}
