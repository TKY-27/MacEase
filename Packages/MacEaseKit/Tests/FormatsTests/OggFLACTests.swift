import AVFoundation
import Foundation
import Testing

@testable import Formats

@Suite struct OggFLACTests {
    private let ffmpegTags = AudioTags(title: "Fixture", artist: "FFmpeg", album: "Tests")

    private func readAll(_ reader: some PCMSource) throws -> [Float] {
        var samples: [Float] = []
        while let chunk = try reader.read() { samples += chunk }
        return samples
    }

    /// Stereo tone with distinct channels.
    private func tone(frames: Int, rate: Double) -> [Float] {
        (0..<frames).flatMap { frame -> [Float] in
            let time = Double(frame) / rate
            return [Float(sin(2 * .pi * 440 * time) * 0.4), Float(sin(2 * .pi * 660 * time) * 0.3)]
        }
    }

    private func peakFrequencyMatches(_ samples: [Float], channels: Int, rate: Double, frequency: Double) -> Bool {
        let mono = stride(from: 0, to: samples.count, by: channels).map { Double(samples[$0]) }
        let energy = { (candidate: Double) -> Double in
            var real = 0.0
            var imaginary = 0.0
            for (index, value) in mono.enumerated() {
                let angle = 2 * Double.pi * candidate * Double(index) / rate
                real += value * cos(angle)
                imaginary += value * sin(angle)
            }
            return real * real + imaginary * imaginary
        }
        return energy(frequency) > 100 * energy(frequency * 1.5)
    }

    @Test func decodesThirdPartyOggVorbis() throws {
        let reader = try OggAudioReader(url: ContainerFixtures.resource("ffmpeg-vorbis.ogg"))
        let samples = try readAll(reader)

        #expect(reader.codec == .vorbis)
        #expect(reader.sampleRate == 44_100 && reader.channels == 2)
        #expect(reader.tags == ffmpegTags)
        #expect(reader.frameCount.map { Int($0) } == samples.count / 2)
        // FFmpeg's encoder ends on granule 44,160.
        #expect(samples.count / 2 == 44_160)
        #expect(peakFrequencyMatches(samples, channels: 2, rate: 44_100, frequency: 440))
    }

    @Test func decodesThirdPartyOggOpus() throws {
        let reader = try OggAudioReader(url: ContainerFixtures.resource("ffmpeg-opus.opus"))
        let samples = try readAll(reader)

        #expect(reader.codec == .opus)
        #expect(reader.sampleRate == 48_000 && reader.channels == 2)
        #expect(reader.tags == ffmpegTags)
        #expect(samples.count / 2 == 48_000)
        #expect(peakFrequencyMatches(samples, channels: 2, rate: 48_000, frequency: 440))
    }

    @Test func decodesThirdPartyFLACWithItsArtwork() throws {
        let url = try ContainerFixtures.resource("ffmpeg-flac.flac")
        let tags = try FLACMetadata.tags(in: url)
        let file = try AVAudioFile(forReading: url)

        #expect(tags.title == "Fixture" && tags.artist == "FFmpeg" && tags.album == "Tests")
        #expect(tags.artwork?.mimeType == "image/png")
        #expect(tags.artwork?.data.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
        #expect(file.length == 44_100)
    }

    @Test(arguments: [MediaCodec.vorbis, .opus])
    func oggRoundTripIsSampleAlignedAndTrimmed(codec: MediaCodec) throws {
        let rate = codec == .opus ? 48_000.0 : 44_100.0
        let frames = 12_345
        let source = tone(frames: frames, rate: rate)
        let url = ContainerFixtures.temporaryURL("round.ogg")
        let tags = AudioTags(
            title: "Round", artwork: Artwork(data: Data([0xFF, 0xD8, 0xFF, 0xE0]), mimeType: "image/jpeg"))
        let writer = try OggAudioWriter(
            url: url, codec: codec, sampleRate: Int(rate), channels: 2, bitrate: 160_000, tags: tags)
        try writer.write(Array(source[..<10_000]))
        try writer.write(Array(source[10_000...]))
        try writer.finish()

        let reader = try OggAudioReader(url: url)
        let decoded = try readAll(reader)

        #expect(reader.tags == tags)
        #expect(decoded.count == source.count)
        #expect(reader.frameCount == Int64(frames))
        let left = stride(from: 0, to: source.count, by: 2).map { source[$0] }
        let decodedLeft = stride(from: 0, to: decoded.count, by: 2).map { decoded[$0] }
        #expect(AudioFixtures.delay(of: decodedLeft, behind: left, maximum: 64) == 0)
    }

    @Test func vorbisSurroundKeepsWAVChannelOrder() throws {
        let url = ContainerFixtures.temporaryURL("surround.ogg")
        let centre = 2
        let frames = 9_600
        let source = (0..<frames * 6).map { index -> Float in
            index % 6 == centre ? Float(sin(Double(index / 6) * 0.06) * 0.5) : 0
        }
        let writer = try OggAudioWriter(
            url: url, codec: .vorbis, sampleRate: 48_000, channels: 6, bitrate: 256_000, tags: AudioTags())
        try writer.write(source)
        try writer.finish()

        let decoded = try readAll(try OggAudioReader(url: url))

        let energy = (0..<6).map { channel in
            stride(from: channel, to: decoded.count, by: 6).reduce(0.0) { $0 + Double(decoded[$1] * decoded[$1]) }
        }
        for channel in 0..<6 where channel != centre { #expect(energy[channel] < energy[centre] / 100) }
    }

    @Test func vorbisCodecPrivateSplitsBackIntoHeaders() throws {
        let encoder = try VorbisAudioEncoder(sampleRate: 48_000, channels: 1, bitrate: 96_000)
        #expect(try VorbisAudioDecoder.headers(codecPrivate: encoder.codecPrivate) == encoder.headers)
    }

    @Test func flacWriterIsLosslessAndTagged() throws {
        let url = ContainerFixtures.temporaryURL("tagged.flac")
        let source = tone(frames: 30_000, rate: 44_100).map { ($0 * 8_388_608).rounded() / 8_388_608 }
        let tags = AudioTags(
            title: "T", artist: "A", album: "B", artwork: Artwork(data: Data([1, 2, 3]), mimeType: "image/png"))
        let writer = try FLACFileWriter(url: url, sampleRate: 44_100, channels: 2, bitsPerSample: 24, tags: tags)
        try writer.write(source)
        try writer.finish()

        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: true)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 40_000))
        try file.read(into: buffer)
        let decoded = Array(UnsafeBufferPointer(start: buffer.floatChannelData?[0], count: Int(buffer.frameLength) * 2))
        #expect(decoded == source)
        #expect(try FLACMetadata.tags(in: url) == tags)
    }

    @Test func oggRejectsUnknownCodecsByName() throws {
        let url = ContainerFixtures.temporaryURL("speex.ogg")
        let writer = try OggPacketWriter(url: url)
        try writer.write(Data("Speex   version".utf8), granule: 0, last: true)
        try writer.close()
        #expect(throws: FormatError.unsupported("Speex")) { try OggAudioReader(url: url) }
    }

    @Test func oggProbeStillChecksPictureLength() throws {
        let url = ContainerFixtures.temporaryURL("truncated-picture.opus")
        let encoder = try OpusAudioEncoder(channels: 1, bitrate: 64_000)
        let writer = try OggPacketWriter(url: url)
        try writer.writeHeader(encoder.identificationHeader)
        let field = Data("METADATA_BLOCK_PICTURE=AAAA".utf8)
        var comment = Data(count: 4)
        comment.appendLittleEndian(UInt32(1))
        comment.appendLittleEndian(UInt32(field.count))
        try writer.write(OpusHead.tagsMagic + comment + field, granule: 0, last: true)
        try writer.close()
        #expect(throws: FormatError.corrupt("truncated audio header")) {
            try OggAudioReader(url: url, allowsMultiplexedStreams: false, readingTags: false)
        }
    }

    @Test(arguments: [UInt8(3), 18])
    func onlyFrontCoversCanBeOmittedSilently(type: UInt8) throws {
        var picture = FLACPicture.encode(Artwork(data: Data([1, 2, 3]), mimeType: "image/png"))
        picture[3] = type
        let expected: Set<SkippedMediaStream> = type == 3 ? [] : [.attachment]
        let field = Data("METADATA_BLOCK_PICTURE=\(picture.base64EncodedString())".utf8)
        var comment = Data(count: 4)
        comment.appendLittleEndian(UInt32(1))
        comment.appendLittleEndian(UInt32(field.count))
        comment.append(field)
        let opus = ContainerFixtures.temporaryURL("single-picture.opus")
        let encoder = try OpusAudioEncoder(channels: 1, bitrate: 64_000)
        let writer = try OggPacketWriter(url: opus)
        try writer.writeHeader(encoder.identificationHeader)
        try writer.write(OpusHead.tagsMagic + comment, granule: 0, last: true)
        try writer.close()
        let ogg = try OggAudioReader(url: opus, allowsMultiplexedStreams: false, readingTags: false)
        #expect(ogg.commentStreams == expected)

        for (kind, body) in [(FLACBlock.picture, picture), (FLACBlock.vorbisComment, comment)] {
            let url = ContainerFixtures.temporaryURL("single-picture.flac")
            let header = FLACBlock.header(type: kind, length: body.count, last: true)
            try (FLACBlock.marker + header + body).write(to: url)
            #expect(try FLACMetadata.unpreservedStreams(in: url) == expected)
        }
    }

    @Test func repeatedCoverUsesImageBytesAcrossTagFormats() throws {
        let url = ContainerFixtures.temporaryURL("repeated-cover.flac")
        let cover = Artwork(data: Data([0xFF, 0xE0, 0xFF, 0xE1]), mimeType: "image/jpeg")
        let comment = VorbisComment.encode(AudioTags(artwork: cover))
        var picture = FLACPicture.encode(cover)
        let widthOffset = 12 + cover.mimeType.utf8.count
        picture[widthOffset + 3] = 1
        var file = FLACBlock.marker
        file.append(FLACBlock.header(type: FLACBlock.vorbisComment, length: comment.count, last: false))
        file.append(comment)
        file.append(FLACBlock.header(type: FLACBlock.picture, length: picture.count, last: true))
        file.append(picture)
        try file.write(to: url)
        let result = try FLACMetadata.inspect(in: url)
        #expect(result.streams.isEmpty)
        let bytes = try #require(result.cover)
        #expect(bytes.elementsEqual(cover.data))

        let apic = ContainerFixtures.temporaryURL("cover.apic")
        let header = Data([3]) + Data("image/jpeg\0".utf8) + Data([3, 0])
        for lastByte: UInt8 in [0xE1, 0xE0] {
            let frame = header + Data([0xFF, 0, 0xE0, 0xFF, 0, lastByte])
            try frame.write(to: apic)
            let reader = try FileHandle(forReadingFrom: apic)
            defer { try? reader.close() }
            let matches = try ID3Tag.isFrontCover(in: reader, size: frame.count, flags: 2, version: 4, matching: bytes)
            #expect(matches == (lastByte == 0xE1))
        }
    }

    @Test func damagedFLACCommentsCannotHideChapters() throws {
        let url = ContainerFixtures.temporaryURL("damaged-chapters.flac")
        let body = Data([255, 255, 255, 255]) + Data("chapter001=00:00:00.000".utf8)
        let header = FLACBlock.header(type: FLACBlock.vorbisComment, length: body.count, last: true)
        try (FLACBlock.marker + header + body).write(to: url)
        #expect(throws: FormatError.corrupt(String(localized: "Audio metadata too large"))) {
            try FLACMetadata.unpreservedStreams(in: url)
        }
    }
}
