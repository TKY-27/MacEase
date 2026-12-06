import Foundation
import Testing

@testable import Formats

@Suite struct DemuxerBoundaryTests {
    @Test func aviRejectsPayloadBeyondMovi() throws {
        func chunk(_ id: String, _ bytes: Data) -> Data {
            var size = UInt32(bytes.count).littleEndian
            return Data(id.utf8) + Data(bytes: &size, count: 4) + bytes
        }
        var header = Data(count: 48)
        header.replaceSubrange(0..<8, with: "vidsMJPG".utf8)
        var format = Data(count: 40)
        format[4] = 1
        format[8] = 1
        format.replaceSubrange(16..<20, with: "MJPG".utf8)
        let stream = chunk("LIST", Data("strl".utf8) + chunk("strh", header) + chunk("strf", format))
        let headers = chunk("LIST", Data("hdrl".utf8) + stream)
        let movi = Data("LIST".utf8) + Data([12, 0, 0, 0]) + Data("movi00dc".utf8) + Data([4, 0, 0, 0])
        let bytes = chunk("RIFF", Data("AVI ".utf8) + headers + movi + Data([1, 2, 3, 4]))
        let url = ContainerFixtures.temporaryURL("outside-movi.avi")
        try bytes.write(to: url)
        var reader = try AVIDemuxer(url: url)
        #expect(throws: FormatError.self) { try reader.nextPacket() }
    }

    @Test func aviGeneratedChunksStayInsideMovi() throws {
        let seed: UInt64 = 0x415649
        var state = seed
        func chunk(_ id: String, _ bytes: Data) -> Data {
            var size = UInt32(bytes.count).littleEndian
            return Data(id.utf8) + Data(bytes: &size, count: 4) + bytes + Data(repeating: 0, count: bytes.count % 2)
        }
        var header = Data(count: 48)
        header.replaceSubrange(0..<8, with: "vidsMJPG".utf8)
        var format = Data(count: 40)
        format[4] = 1
        format[8] = 1
        format.replaceSubrange(16..<20, with: "MJPG".utf8)
        let stream = chunk("LIST", Data("strl".utf8) + chunk("strh", header) + chunk("strf", format))
        let headers = chunk("LIST", Data("hdrl".utf8) + stream)
        let url = ContainerFixtures.temporaryURL("generated.avi")
        for iteration in 0..<128 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            let count = Int(state % 31) + 1
            let payload = Data(repeating: UInt8(iteration % 251), count: count)
            let media = chunk("00dc", payload)
            let nested = iteration.isMultiple(of: 2)
            let contents = nested ? chunk("LIST", Data("rec ".utf8) + media) : media
            let valid = chunk("RIFF", Data("AVI ".utf8) + headers + chunk("LIST", Data("movi".utf8) + contents))
            try valid.write(to: url)
            var reader = try AVIDemuxer(url: url)
            #expect(try reader.nextPacket()?.payload == payload, "seed: \(seed), iteration: \(iteration)")
            #expect(try reader.nextPacket() == nil, "seed: \(seed), iteration: \(iteration)")
            let clipped = Int(state % UInt64(media.count))
            var declared = UInt32(4 + clipped).littleEndian
            let shortened =
                Data("LIST".utf8) + Data(bytes: &declared, count: 4)
                + Data((nested ? "rec " : "movi").utf8) + media
            let damagedMovi = nested ? chunk("LIST", Data("movi".utf8) + shortened) : shortened
            let damaged = chunk("RIFF", Data("AVI ".utf8) + headers + damagedMovi)
            try damaged.write(to: url)
            do {
                var bounded = try AVIDemuxer(url: url)
                let packet = try bounded.nextPacket()
                if nested && clipped == 0 {
                    #expect(packet?.payload == payload, "seed: \(seed), iteration: \(iteration)")
                } else {
                    #expect(packet == nil, "seed: \(seed), iteration: \(iteration)")
                }
            } catch is FormatError {
            }
            state = state &* 6_364_136_223_846_793_005 &+ 1
            let cutoff = Int(state % UInt64(valid.count + 1))
            try valid.prefix(cutoff).write(to: url)
            do {
                var truncated = try AVIDemuxer(url: url)
                var packets = 0
                while let packet = try truncated.nextPacket() {
                    packets += 1
                    #expect(packet.payload == payload, "seed: \(seed), iteration: \(iteration)")
                    try #require(packets <= 1, "seed: \(seed), iteration: \(iteration)")
                }
            } catch is FormatError {
            }
        }
    }

    @Test func aviRejectsListTypeOutsideChunk() throws {
        let bytes =
            Data("RIFF".utf8) + [16, 0, 0, 0] + Data("AVI LIST".utf8)
            + [1, 0, 0, 0] + Data("movi".utf8)
        #expect(bytes.count == 24)
        let url = ContainerFixtures.temporaryURL("short-list.avi")
        try bytes.write(to: url)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        #expect(throws: FormatError.self) { try AVIDemuxer(url: url) }
    }

    @Test(arguments: ["-1dc", "+1dc", "١١dc", "00dc", "99wb"])
    func aviStreamNumbersRequireTwoASCIIDigits(identifier: String) {
        let expected = identifier == "00dc" ? 0 : identifier == "99wb" ? 99 : nil
        #expect(AVIDemuxer.streamNumber(identifier) == expected)
    }

    @Test func aviIgnoresNegativeLegacyStreamNumber() throws {
        var bytes = try Data(contentsOf: ContainerFixtures.resource("ffmpeg-mjpeg-pcm.avi"))
        let index = try #require(bytes.range(of: Data("idx1".utf8)))
        let entry = index.upperBound + MemoryLayout<UInt32>.size
        bytes.replaceSubrange(entry..<(entry + 4), with: "-1dc".utf8)
        let url = ContainerFixtures.temporaryURL("negative-stream.avi")
        try bytes.write(to: url)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        var demuxer = try AVIDemuxer(url: url)
        #expect(!(try ContainerFixtures.packets(&demuxer)).isEmpty)
    }

    @Test func aviRejectsMissingLegacyStream() throws {
        var bytes = try Data(contentsOf: ContainerFixtures.resource("ffmpeg-mjpeg-pcm.avi"))
        let index = try #require(bytes.range(of: Data("idx1".utf8)))
        let entry = index.upperBound + MemoryLayout<UInt32>.size
        bytes.replaceSubrange(entry..<(entry + 4), with: "99dc".utf8)
        let url = ContainerFixtures.temporaryURL("missing-stream.avi")
        try bytes.write(to: url)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        #expect(throws: FormatError.corrupt("idx1 names a missing stream")) { try AVIDemuxer(url: url) }
    }

    @Test(arguments: 1...4)
    func flvRejectsIncompletePreviousTagSize(missingBytes: Int) throws {
        let original = try Data(contentsOf: ContainerFixtures.resource("ffmpeg-h264-aac.flv"))
        let url = ContainerFixtures.temporaryURL("missing-size.flv")
        try original.dropLast(missingBytes).write(to: url)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        #expect(throws: FormatError.self) {
            var demuxer = try FLVDemuxer(url: url)
            _ = try ContainerFixtures.packets(&demuxer)
        }
    }

    @Test func matroskaRejectsTrackBeyondSegment() throws {
        let track = EBML.element(
            MatroskaID.trackEntry,
            EBML.element(MatroskaID.trackNumber, unsigned: 1)
                + EBML.element(MatroskaID.trackType, unsigned: 2)
                + EBML.element(MatroskaID.codecID, string: "A_MPEG/L3"))
        var segment = EBML.element(MatroskaID.segment, EBML.element(MatroskaID.tracks, track))
        segment[4] -= 1
        let bytes = Data(EBML.element(MatroskaID.ebml, EBML.element(MatroskaID.docType, string: "webm")) + segment)
        let url = ContainerFixtures.temporaryURL("overrun.webm")
        try bytes.write(to: url)
        #expect(throws: FormatError.self) { try MatroskaDemuxer(url: url) }
    }

    @Test func matroskaRejectsOverflowingLacedTimestamp() throws {
        let track = EBML.element(
            MatroskaID.trackEntry,
            EBML.element(MatroskaID.trackNumber, unsigned: 1)
                + EBML.element(MatroskaID.trackType, unsigned: 2)
                + EBML.element(MatroskaID.codecID, string: "A_MPEG/L3")
                + EBML.element(MatroskaID.defaultDuration, unsigned: UInt64(Nanoseconds.perMillisecond)))
        let clusterTimestamp = UInt64(Int64.max / Nanoseconds.perMillisecond)
        let cluster = EBML.element(
            MatroskaID.cluster,
            EBML.element(MatroskaID.clusterTimestamp, unsigned: clusterTimestamp)
                + EBML.element(MatroskaID.simpleBlock, [0x81, 0, 0, 0x84, 1, 0xFF, 0xFF]))
        let bytes = Data(
            EBML.element(MatroskaID.ebml, EBML.element(MatroskaID.docType, string: "webm"))
                + EBML.element(MatroskaID.segment, EBML.element(MatroskaID.tracks, track) + cluster))
        let url = ContainerFixtures.temporaryURL("laced-overflow.webm")
        try bytes.write(to: url)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        var demuxer = try MatroskaDemuxer(url: url)
        #expect(throws: FormatError.self) { try demuxer.nextPacket() }
    }
}
