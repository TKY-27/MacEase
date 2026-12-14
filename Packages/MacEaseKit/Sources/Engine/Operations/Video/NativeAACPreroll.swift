import AVFoundation
import Formats
import Foundation

/// Recover AVFoundation's opaque AAC preroll attachments.
enum NativeAACPreroll {
    private static let aacLowComplexity: UInt8 = 2
    private static let frames: UInt32 = 1_024
    private static let sizeLimit = 64 * 1_024

    static func recover(
        track: MediaTrack, first: MediaPacket, next: MediaPacket, directory: URL
    ) async throws -> MediaPacket? {
        guard track.codec == .aac, track.codecDelay > 0,
            case .audio(let sampleRate, _) = track.kind, let rate = CMTimeScale(exactly: sampleRate), rate > 0,
            let config = track.codecPrivate, config.count <= sizeLimit,
            let firstByte = config.first, firstByte >> 3 == aacLowComplexity,
            (1...sizeLimit).contains(first.payload.count), (1...sizeLimit).contains(next.payload.count),
            first.discardPadding == nil, first.timestamp >= 0, next.timestamp >= first.timestamp,
            let duration = try track.aacFrameDuration()
        else { return nil }
        let frame = CMTime(value: Int64(frames), timescale: rate)
        let delay = Transcoder.readerTime(track.codecDelay).convertScale(rate, method: .roundHalfAwayFromZero)
        guard delay == frame,
            Transcoder.readerTime(duration).convertScale(rate, method: .roundHalfAwayFromZero) == frame,
            abs(next.timestamp - first.timestamp - duration) <= max(track.timestampQuantum ?? 0, 1)
        else { return nil }

        let format = try AudioTrackFormat.description(for: track)
        let prefixBytes = try prefix(first: first.payload, next: next.payload, format: format, rate: UInt32(rate))
        let url = directory.appending(path: "preroll-\(UUID().uuidString).m4a")
        try Task.checkCancellation()
        try prefixBytes.write(to: url, options: .withoutOverwriting)
        let packet: MediaPacket
        do {
            packet = try await readPreroll(url, first: first, number: track.number, frame: frame)
        } catch {
            try FileManager.default.removeItem(at: url)
            throw error
        }
        try FileManager.default.removeItem(at: url)
        return packet
    }

    private static func readPreroll(_ url: URL, first: MediaPacket, number: Int, frame: CMTime) async throws
        -> MediaPacket
    {
        let asset = AVURLAsset(url: url)
        guard let audio = try await asset.loadTracks(withMediaType: .audio).first else {
            throw EngineError.audioCopyTimingUnsupported
        }
        let reader = try AssetTrackReader(asset: asset, track: audio, number: number, mode: .packets)
        guard var packet = try await reader.nextPackets()?.first, packet.payload == first.payload,
            packet.trimDurationAtStart == SampleBuffers.nanoseconds(frame), packet.outputTimestamp == 0
        else { throw EngineError.audioCopyTimingUnsupported }
        packet.timestamp = first.timestamp
        packet.outputTimestamp = first.timestamp
        return packet
    }

    /// One priming packet, one audible packet.
    private static func prefix(first: Data, next: Data, format: CMAudioFormatDescription, rate: UInt32) throws -> Data {
        var block: CMBlockBuffer?
        guard
            CMAudioFormatDescriptionCopyAsBigEndianSoundDescriptionBlockBuffer(
                allocator: nil, audioFormatDescription: format, flavor: .isoFamily, blockBufferOut: &block
            ) == noErr, let block, (16...sizeLimit).contains(CMBlockBufferGetDataLength(block))
        else {
            throw EngineError.audioCopyTimingUnsupported
        }
        var entry = Data(count: CMBlockBufferGetDataLength(block))
        try entry.withUnsafeMutableBytes { bytes in
            guard let address = bytes.baseAddress,
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: address) == noErr
            else { throw EngineError.audioCopyTimingUnsupported }
        }
        // CoreMedia leaves data_reference_index unset.
        entry[14] = 0
        entry[15] = 1

        let header = box("ftyp", Data("isom".utf8) + words(0) + Data("isommp42".utf8))
        let matrix = words(65_536, 0, 0, 0, 65_536, 0, 0, 0, 1 << 30)
        let movie = box(
            "mvhd", words(0, 0, 0, rate, frames, 65_536, 1 << 24, 0, 0) + matrix + Data(count: 24) + words(2))
        let track = box("tkhd", words(3, 0, 0, 1, 0, frames, 0, 0, 0, 1 << 24) + matrix + words(0, 0))
        let edits = box("edts", box("elst", words(0, 1, frames, frames, 65_536)))
        let media = box("mdhd", words(0, 0, 0, rate, 2 * frames, 0x55C4_0000))
        let handler = box("hdlr", words(0, 0) + Data("soun".utf8) + Data(count: 13))
        let reference = box("dinf", box("dref", words(0, 1) + box("url ", words(1))))
        var tables = box("stsd", words(0, 1) + entry)
        tables += box("stts", words(0, 1, 2, frames))
        tables += box("stsc", words(0, 1, 1, 2, 1))
        tables += box("stsz", words(0, 0, 2, UInt32(first.count), UInt32(next.count)))
        tables += box("stco", words(0, 1, UInt32(header.count + 8)))
        // ISO 14496-12 roll_distance = −1.
        let roll = Data("roll".utf8)
        tables += box("sgpd", words(1 << 24) + roll + words(2, 1) + Data([0xFF, 0xFF]))
        tables += box("sbgp", words(0) + roll + words(1, 2, 1))
        let mediaInfo = box("minf", box("smhd", words(0, 0)) + reference + box("stbl", tables))
        let audio = box("trak", track + edits + box("mdia", media + handler + mediaInfo))
        return header + box("mdat", first + next) + box("moov", movie + audio)
    }

    private static func box(_ tag: String, _ payload: Data) -> Data {
        words(UInt32(payload.count + 8)) + Data(tag.utf8) + payload
    }

    private static func words(_ values: UInt32...) -> Data {
        var bytes = Data()
        for value in values { withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) } }
        return bytes
    }
}
