import Foundation
import Testing

@testable import Formats

@Suite struct DemuxerBoundaryTests {
    private func chunk(_ id: String, _ bytes: Data) -> Data {
        var size = UInt32(bytes.count).littleEndian
        return Data(id.utf8) + Data(bytes: &size, count: 4) + bytes + Data(repeating: 0, count: bytes.count % 2)
    }

    private var aviStreamFields: Data {
        var header = Data(count: 48)
        header.replaceSubrange(0..<8, with: "vidsMJPG".utf8)
        var format = Data(count: 40)
        format[4] = 1
        format[8] = 1
        format.replaceSubrange(16..<20, with: "MJPG".utf8)
        return chunk("strh", header) + chunk("strf", format)
    }

    enum IndexPattern: CaseIterable { case regular, irregular, incomplete }

    @Test(arguments: IndexPattern.allCases)
    func aviPaddedStreamUsesItsClockAndOnlyRegularCompleteIndexesForCadence(pattern: IndexPattern) throws {
        var mainHeader = Data(count: AVI.mainHeaderSize)
        mainHeader[0] = 78
        mainHeader[16] = 96
        var fields = aviStreamFields
        fields[8 + 20] = 1
        fields.replaceSubrange(32..<36, with: [0x58, 0x02, 0, 0])
        fields[8 + 32] = 96
        let stream = chunk("LIST", Data("strl".utf8) + fields)
        let headers = chunk("LIST", Data("hdrl".utf8) + chunk("avih", mainHeader) + stream)
        var media = Data("movi".utf8)
        var index = Data()
        let frames = [0, 24, pattern == .irregular ? 49 : 48, 72]
        for tick in 0..<96 {
            let payload = frames.contains(tick) ? Data([UInt8(tick)]) : Data()
            if pattern != .incomplete || tick != 95 {
                index += Data("00dc".utf8)
                index.appendLittleEndian(UInt32(tick == 0 || tick == 72 ? 16 : 0))
                index.appendLittleEndian(UInt32(media.count))
                index.appendLittleEndian(UInt32(payload.count))
            }
            media += chunk("00dc", payload)
        }
        let url = ContainerFixtures.temporaryURL("padded.avi")
        let body = Data("AVI ".utf8) + headers + chunk("LIST", media) + chunk("idx1", index)
        try chunk("RIFF", body).write(to: url)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        var reader = try AVIDemuxer(url: url)
        #expect(reader.duration == 160_000_000)
        let interval: Int64 = pattern == .regular ? 40_000_000 : 1_666_666
        #expect(reader.tracks.first?.defaultDuration == interval)
        let packets = try ContainerFixtures.packets(&reader)
        let third: Int64 = pattern == .irregular ? 81_666_666 : 80_000_000
        #expect(packets.map(\.timestamp) == [0, 40_000_000, third, 120_000_000])
        #expect(packets.map(\.isKeyframe) == [true, false, false, true])
    }

    @Test func aviIgnoresEmptyOpenDMLFrameCountBeforeSibling() throws {
        var mainHeader = Data(count: AVI.mainHeaderSize)
        mainHeader[0] = 1
        mainHeader[16] = 5
        let stream = chunk("LIST", Data("strl".utf8) + aviStreamFields)
        let odml = chunk("LIST", Data("odml".utf8) + chunk("dmlh", Data()) + chunk("JUNK", Data()))
        let headers = chunk("LIST", Data("hdrl".utf8) + chunk("avih", mainHeader) + stream + odml)
        let url = ContainerFixtures.temporaryURL("empty-dmlh.avi")
        try chunk("RIFF", Data("AVI ".utf8) + headers + chunk("LIST", Data("movi".utf8))).write(to: url)
        #expect(try AVIDemuxer(url: url).duration == 5_000)
    }

    @Test func aviRejectsPayloadBeyondMovi() throws {
        let stream = chunk("LIST", Data("strl".utf8) + aviStreamFields)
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
        let stream = chunk("LIST", Data("strl".utf8) + aviStreamFields)
        let headers = chunk("LIST", Data("hdrl".utf8) + stream)
        let url = ContainerFixtures.temporaryURL("generated.avi")
        for iteration in 0..<128 {
            state = state &* 6_364_136_223_846_793_005 &+ 1
            let count = Int(state % 31) + 1
            let payload = Data(repeating: UInt8(iteration % 251), count: count)
            let media = chunk("00dc", payload)
            let nested = iteration.isMultiple(of: 2)
            let emptyFrames = Int(state % 3) + 1
            let frames = Data(Array(repeating: chunk("00dc", Data()), count: emptyFrames).joined()) + media
            let contents = nested ? chunk("LIST", Data("rec ".utf8) + frames) : frames
            let valid = chunk("RIFF", Data("AVI ".utf8) + headers + chunk("LIST", Data("movi".utf8) + contents))
            try valid.write(to: url)
            var reader = try AVIDemuxer(url: url)
            let packet = try reader.nextPacket()
            #expect(
                packet?.timestamp == Int64(emptyFrames) * Nanoseconds.perSecond,
                "seed: \(seed), iteration: \(iteration)")
            #expect(packet?.payload == payload, "seed: \(seed), iteration: \(iteration)")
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

    @Test(arguments: ["hdrl", "strl"])
    func aviRejectsChildBeyondHeaderList(list: String) throws {
        let overrun = Data("JUNK".utf8) + Data([4, 0, 0, 0])
        let stream = chunk("LIST", Data("strl".utf8) + aviStreamFields + (list == "strl" ? overrun : Data()))
        let headers = chunk("LIST", Data("hdrl".utf8) + stream + (list == "hdrl" ? overrun : Data()))
        let movi = chunk("LIST", Data("movi".utf8))
        let url = ContainerFixtures.temporaryURL("header-overrun.avi")
        try chunk("RIFF", Data("AVI ".utf8) + headers + movi).write(to: url)
        let failure = list == "hdrl" ? "AVI header chunk overruns its list" : "AVI stream chunk overruns its list"
        #expect(throws: FormatError.corrupt(failure)) { try AVIDemuxer(url: url) }
    }

    @Test(arguments: [0, 2, 4])
    func aviReadsOpenDMLFrameCountOnlyInsideList(availableBytes: Int) throws {
        var mainHeader = Data(count: AVI.mainHeaderSize)
        mainHeader[0] = 1
        mainHeader[16] = 5
        let count = chunk("dmlh", Data([9, 0, 0, 0])).prefix(8 + availableBytes)
        let odml = chunk("LIST", Data("odml".utf8) + count)
        let stream = chunk("LIST", Data("strl".utf8) + aviStreamFields)
        let headers = chunk("LIST", Data("hdrl".utf8) + chunk("avih", mainHeader) + odml + stream)
        let url = ContainerFixtures.temporaryURL("open-dml.avi")
        try chunk("RIFF", Data("AVI ".utf8) + headers + chunk("LIST", Data("movi".utf8))).write(to: url)
        #expect(try AVIDemuxer(url: url).duration == (availableBytes == 4 ? 9_000 : 5_000))
    }

    @Test func aviRejectsShortRIFFFormBeforeReadingItsType() throws {
        let url = ContainerFixtures.temporaryURL("short-riff.avi")
        try (Data("RIFF".utf8) + [2, 0, 0, 0] + Data("AVI ".utf8)).write(to: url)
        #expect(throws: FormatError.corrupt(String(localized: "AVI chunk size out of range"))) {
            try AVIDemuxer(url: url)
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

    private let matroskaHeader = EBML.element(MatroskaID.ebml, EBML.element(MatroskaID.docType, string: "matroska"))
    private let matroskaTracks = EBML.element(
        MatroskaID.tracks,
        EBML.element(
            MatroskaID.trackEntry,
            EBML.element(MatroskaID.trackNumber, unsigned: 1) + EBML.element(MatroskaID.trackType, unsigned: 2)
                + EBML.element(MatroskaID.codecID, string: "A_MPEG/L3")))

    @Test(arguments: [true, false])
    func matroskaReadsCompletePacketsBeforeTruncatedCluster(unknownSegmentSize: Bool) throws {
        let seed: UInt64 = 0x4D4B56
        var random = FixtureRandom(seed: seed)
        let payloads = (0..<3).map { _ in (0..<8).map { _ in UInt8(truncatingIfNeeded: random.next()) } }
        let blocks = payloads.map { EBML.element(MatroskaID.simpleBlock, [0x81, 0, 0, 0x80] + $0) }
        let timestamp = EBML.element(MatroskaID.clusterTimestamp, unsigned: 0)
        let first = EBML.element(MatroskaID.cluster, timestamp + blocks[0])
        let last = EBML.element(MatroskaID.cluster, timestamp + blocks[1] + blocks[2])
        let contents = matroskaTracks + first + last
        let size = unknownSegmentSize ? [0xFF] : EBML.encodeSize(Int64(contents.count))
        let url = ContainerFixtures.temporaryURL("interrupted.mkv")
        try Data(matroskaHeader + EBML.encodeID(MatroskaID.segment) + size + contents.dropLast(3)).write(to: url)

        var reader = try MatroskaDemuxer(url: url)
        for expected in payloads.prefix(2) {
            #expect(try reader.nextPacket()?.payload == Data(expected), "seed: \(seed)")
        }
        #expect(throws: FormatError.corrupt("element overruns its parent"), "seed: \(seed)") { try reader.nextPacket() }
    }

    @Test(arguments: [MatroskaID.simpleBlock, MatroskaID.blockGroup])
    func matroskaRejectsBlockBeyondCluster(blockID: UInt32) throws {
        let block: [UInt8] = [0x81, 0, 0, 0x80, 0x33]
        let child = blockID == MatroskaID.simpleBlock ? block : EBML.element(MatroskaID.block, block)
        let sibling = EBML.element(MatroskaID.void, [])
        let cluster = EBML.element(
            MatroskaID.cluster, EBML.encodeID(blockID) + EBML.encodeSize(Int64(child.count + sibling.count)) + child)
        let url = ContainerFixtures.temporaryURL("block-overrun.mkv")
        try Data(matroskaHeader + EBML.element(MatroskaID.segment, matroskaTracks + cluster + sibling)).write(to: url)
        var reader = try MatroskaDemuxer(url: url)
        #expect(throws: FormatError.corrupt("element overruns its parent")) { try reader.nextPacket() }
    }

    @Test func matroskaReadsUnknownSizeSegmentAndClusters() throws {
        let unknownCluster = EBML.encodeID(MatroskaID.cluster) + [0xFF]
        let markers: [UInt8] = [2, 7]
        let clusters = markers.flatMap { marker in
            unknownCluster + EBML.element(MatroskaID.clusterTimestamp, unsigned: UInt64(marker))
                + EBML.element(MatroskaID.simpleBlock, [0x81, 0, 0, 0x80, marker])
        }
        let url = ContainerFixtures.temporaryURL("stream.mkv")
        try Data(matroskaHeader + EBML.encodeID(MatroskaID.segment) + [0xFF] + matroskaTracks + clusters).write(to: url)
        var reader = try MatroskaDemuxer(url: url)
        for marker in markers {
            let packet = try reader.nextPacket()
            #expect(packet?.payload == Data([marker]))
            #expect(packet?.timestamp == Int64(marker) * Nanoseconds.perMillisecond)
        }
        #expect(try reader.nextPacket() == nil)
    }

    @Test func matroskaRejectsClusterBeyondDeclaredSegment() throws {
        let block = EBML.element(MatroskaID.simpleBlock, [0x81, 0, 0, 0x80, 1])
        let contents = matroskaTracks + EBML.element(MatroskaID.cluster, block)
        let size = EBML.encodeSize(Int64(contents.count - 1))
        let url = ContainerFixtures.temporaryURL("cluster-overrun.mkv")
        try Data(matroskaHeader + EBML.encodeID(MatroskaID.segment) + size + contents).write(to: url)
        #expect(throws: FormatError.corrupt("element overruns Segment")) { try MatroskaDemuxer(url: url) }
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
