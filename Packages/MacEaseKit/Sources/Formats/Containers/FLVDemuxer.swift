import Foundation

public struct FLVDemuxer: MediaDemuxer {
    /// Encoders put sequence headers first.
    private static let probeTags = 2_000
    private static let encryptedBit: UInt8 = 0x20
    private static let enhancedVideoBit: UInt8 = 0x80
    private static let previousTagSizeLength = MemoryLayout<UInt32>.size

    public private(set) var tracks: [MediaTrack] = []
    public private(set) var skippedStreams: Set<SkippedMediaStream> = []
    public private(set) var duration: Int64?

    private let file: RandomAccessFile
    private let status: InspectedFile
    private let firstTag: Int64
    private var position: Int64

    package struct Inspection {
        fileprivate let status: InspectedFile
        fileprivate let firstTag: Int64
        fileprivate let tracks: [MediaTrack]
        fileprivate let skippedStreams: Set<SkippedMediaStream>
    }

    package var inspection: Inspection {
        Inspection(status: status, firstTag: firstTag, tracks: tracks, skippedStreams: skippedStreams)
    }

    private struct Tag {
        let type: UInt8
        let timestamp: Int64
        let body: [UInt8]
    }

    public init(url: URL) throws {
        try self.init(url: url, forPreview: false)
    }

    // Each cursor needs its own file window.
    package init(url: URL, inspection: Inspection, duration: Int64) throws {
        try Task.checkCancellation()
        file = try RandomAccessFile(url: url)
        status = try file.status()
        guard status == inspection.status, file.size == status.size else { throw FormatError.io("FLV source changed") }
        tracks = inspection.tracks
        skippedStreams = inspection.skippedStreams
        self.duration = duration
        firstTag = inspection.firstTag
        position = firstTag
    }

    package init(url: URL, forPreview: Bool) throws {
        file = try RandomAccessFile(url: url)
        status = try file.status()
        guard file.size == status.size, file.size >= Int64(FLV.fileHeaderSize + Self.previousTagSizeLength) else {
            throw FormatError.corrupt("not an FLV file")
        }
        let header = try file.bytes(at: 0, count: FLV.fileHeaderSize)
        guard header[0..<3].elementsEqual("FLV".utf8), header[3] == 1 else {
            throw FormatError.corrupt("not an FLV file")
        }
        firstTag = Int64(UInt32(bigEndian: header, at: 5)) + Int64(Self.previousTagSizeLength)
        position = firstTag
        try probe(previewFlags: forPreview ? header[4] : nil)
        position = firstTag
        guard !forPreview else { return }
        while let tag = try nextTag(scriptsOnly: true) {
            try Task.checkCancellation()
            switch tag.type {
            case FLV.scriptTag where try !FLV.canDiscardMetadata(tag.body, timestamp: tag.timestamp):
                skippedStreams.insert(.metadata)
            case FLV.audioTag, FLV.videoTag, FLV.scriptTag: break
            default: skippedStreams.insert(.unknown)
            }
        }
        position = firstTag
    }

    private mutating func probe(previewFlags: UInt8?) throws {
        var metadata: [String: Double] = [:]
        var video: MediaTrack?
        var audio: MediaTrack?
        for _ in 0..<Self.probeTags {
            try Task.checkCancellation()
            let videoReady = video != nil && (video?.codec != .h264 || video?.codecPrivate != nil)
            let audioReady = audio != nil && (audio?.codec != .aac || audio?.codecPrivate != nil)
            if let previewFlags, videoReady, audioReady || (previewFlags & 4 == 0 && audio == nil),
                (metadata["duration"] ?? 0) > 0
            {
                break
            }
            guard let tag = try nextTag(scriptsOnly: videoReady && audioReady) else { break }
            switch tag.type {
            case FLV.scriptTag:
                metadata.merge(try FLV.metadata(tag.body)) { first, _ in first }
            case FLV.videoTag where !videoReady:
                video = try videoTrack(tag.body)
            case FLV.audioTag where !audioReady:
                audio = try audioTrack(tag.body)
            default:
                break
            }
        }
        if let video {
            if video.codec == .h264, video.codecPrivate == nil { throw FormatError.corrupt("H.264 without avcC") }
            tracks.append(video)
        }
        if let audio {
            if audio.codec == .aac, audio.codecPrivate == nil {
                throw FormatError.corrupt("AAC without AudioSpecificConfig")
            }
            tracks.append(audio)
        }
        for index in tracks.indices { tracks[index].timestampQuantum = Nanoseconds.perMillisecond }
        guard !tracks.isEmpty else { throw FormatError.corrupt("FLV without audio or video") }
        if let seconds = metadata["duration"], seconds > 0 { duration = try Nanoseconds.from(seconds: seconds) }
    }

    private func videoTrack(_ body: [UInt8]) throws -> MediaTrack? {
        guard let flags = body.first else { return nil }
        guard flags & Self.enhancedVideoBit == 0 else {
            return MediaTrack(
                number: FLV.videoTrack, kind: .video(width: 0, height: 0), codec: .unsupported("Enhanced FLV video"))
        }
        let codec = FLV.videoCodec(flags & 0x0F)
        var track = MediaTrack(number: FLV.videoTrack, kind: .video(width: 0, height: 0), codec: codec)
        if codec == .h264, body.count > 5, body[1] == FLV.sequenceHeader {
            let record = Array(body[5...])
            let size = try FLV.avcDimensions(record)
            _ = try VideoDecoders.checkedFrameBytes(width: size.width, height: size.height)
            track.kind = .video(width: size.width, height: size.height)
            track.codecPrivate = Data(record)
        }
        return track
    }

    private func audioTrack(_ body: [UInt8]) throws -> MediaTrack? {
        guard let flags = body.first else { return nil }
        let codec = FLV.audioCodec(format: flags >> 4, sixteenBit: flags & 2 != 0)
        var track = MediaTrack(
            number: FLV.audioTrack, kind: .audio(sampleRate: FLV.audioRate(flags), channels: flags & 1 == 0 ? 1 : 2),
            codec: codec
        )
        if codec == .aac, body.count > 2, body[1] == FLV.sequenceHeader {
            let config = Array(body[2...])
            let format = try FLV.aacFormat(config)
            track.kind = .audio(sampleRate: format.sampleRate, channels: format.channels)
            track.codecPrivate = Data(config)
        }
        if case .audio(let sampleRate, let channels) = track.kind {
            try AudioMetadata.validate(sampleRate: sampleRate, channels: channels)
        }
        return track
    }

    private mutating func nextTag(scriptsOnly: Bool = false) throws -> Tag? {
        guard position < file.size else { return nil }
        guard position + Int64(FLV.tagHeaderSize) <= file.size else { throw FormatError.corrupt("truncated FLV tag") }
        let header = try file.bytes(at: position, count: FLV.tagHeaderSize)
        guard header[0] & Self.encryptedBit == 0 else { throw FormatError.unsupported("encrypted FLV") }
        let size = Int(header[1]) << 16 | Int(header[2]) << 8 | Int(header[3])
        let timestamp = Int64(header[7]) << 24 | Int64(header[4]) << 16 | Int64(header[5]) << 8 | Int64(header[6])
        let bodyStart = position + Int64(FLV.tagHeaderSize)
        let tagEnd = bodyStart + Int64(size) + Int64(Self.previousTagSizeLength)
        guard tagEnd <= file.size else { throw FormatError.corrupt("truncated FLV tag") }
        position = tagEnd
        let type = header[0] & 0x1F
        let body = try scriptsOnly && type != FLV.scriptTag ? [] : file.bytes(at: bodyStart, count: size)
        return Tag(type: type, timestamp: timestamp, body: body)
    }

    public mutating func nextPacket() throws -> MediaPacket? {
        while let tag = try nextTag() {
            let decodeTime = tag.timestamp * Nanoseconds.perMillisecond
            guard tag.type == FLV.videoTag || tag.type == FLV.audioTag, tag.body.count > 1 else { continue }
            let number = tag.type == FLV.videoTag ? FLV.videoTrack : FLV.audioTrack
            guard tracks.contains(where: { $0.number == number }) else {
                throw FormatError.unsupported("FLV stream starting after \(Self.probeTags) tags")
            }
            switch tag.type {
            case FLV.videoTag:
                let keyframe = tag.body[0] >> 4 == FLV.keyFrame
                guard tag.body[0] & 0x0F == FLV.avcCodecID else {
                    return MediaPacket(
                        track: FLV.videoTrack, timestamp: decodeTime, isKeyframe: keyframe,
                        payload: Data(tag.body[1...])
                    )
                }
                guard tag.body.count > 5, tag.body[1] == FLV.codedFrames else { continue }
                let offset =
                    Int32(bitPattern: UInt32(tag.body[2]) << 24 | UInt32(tag.body[3]) << 16 | UInt32(tag.body[4]) << 8)
                    >> 8
                return MediaPacket(
                    track: FLV.videoTrack, timestamp: decodeTime + Int64(offset) * Nanoseconds.perMillisecond,
                    decodeTimestamp: decodeTime, isKeyframe: keyframe, payload: Data(tag.body[5...])
                )
            default:
                let aac = tag.body[0] >> 4 == FLV.aacSoundFormat
                if aac, tag.body[1] != FLV.codedFrames { continue }
                let payload = Data(tag.body[(aac ? 2 : 1)...])
                return MediaPacket(track: FLV.audioTrack, timestamp: decodeTime, isKeyframe: true, payload: payload)
            }
        }
        return nil
    }
}
