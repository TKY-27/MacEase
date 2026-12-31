import Foundation

/// RIFF AVI with OpenDML extensions.
public struct AVIDemuxer: MediaDemuxer {
    private static let maximumHeaderChunk = 1 << 20
    private static let maximumIndexChunk = 1 << 26
    private static let maximumIndexBytes: Int64 = 1 << 27
    private static let maximumIndexRecords: Int64 = 4_000_000
    private static let maximumIndexReferences = 65_536
    private static let cancellationInterval = 4_096
    private static let maximumMediaChunk: Int64 = 1 << 28

    public private(set) var tracks: [MediaTrack] = []
    public private(set) var skippedStreams: Set<SkippedMediaStream> = []
    public private(set) var duration: Int64?

    private struct StreamInfo {
        var scale: Int64
        var rate: Int64
        var sampleSize: Int64
        var bytesPerSecond: Int64
        var videoLength: Int64?
        var keyframes: [Bool] = []
        var frameStride: Int?
        var chunkIndex: Int64 = 0
        var bytesSeen: Int64 = 0

        mutating func appendIndex(keyframe: Bool, hasPayload: Bool) {
            let tick = keyframes.count
            keyframes.append(keyframe)
            guard videoLength != nil, frameStride != 1 else { return }
            // Only uniformly padded streams change cadence.
            if let frameStride {
                if tick.isMultiple(of: frameStride) != hasPayload { self.frameStride = 1 }
            } else if tick == 0 {
                if !hasPayload { frameStride = 1 }
            } else if hasPayload {
                frameStride = tick
            }
        }
    }

    private struct IndexReference {
        let offset: Int64
        let size: Int
        let stream: Int

        var end: Int64 { offset + Int64(size) }
    }

    private let file: RandomAccessFile
    private var streams: [StreamInfo] = []
    private(set) var segments: [Range<Int64>] = []
    private var segmentIndex = 0
    private var position: Int64 = 0
    private var listEnds: [Int64] = []
    private var indexReferences: [IndexReference] = []
    private var indexBytesRead: Int64 = 0
    private var indexRecordsRead: Int64 = 0

    public init(url: URL) throws {
        file = try RandomAccessFile(url: url)
        var offset: Int64 = 0
        while offset + 12 <= file.size {
            try Task.checkCancellation()
            let id = try fourCC(at: offset)
            let size = Int64(try uint32(at: offset + 4))
            if id == "RIFF", size != 0, size < 4 {
                throw FormatError.corrupt(String(localized: "AVI chunk size out of range"))
            }
            let form = try fourCC(at: offset + 8)
            guard id == "RIFF", form == "AVI " || form == "AVIX" else {
                if offset == 0 { throw FormatError.corrupt("not an AVI file") }
                break
            }
            // Interrupted recordings leave RIFF size zero.
            let end = size == 0 ? file.size : min(offset + 8 + size, file.size)
            var child = offset + 12
            while child + 8 <= end {
                try Task.checkCancellation()
                let childID = try fourCC(at: child)
                let childSize = Int64(try uint32(at: child + 4))
                let childEnd = childSize == 0 && childID == "LIST" ? end : min(child + 8 + childSize, end)
                if childID == "LIST" {
                    guard child + 12 <= childEnd else {
                        throw FormatError.corrupt(
                            String(localized: "Truncated AVI list type", comment: "Rejects incomplete LIST chunks"))
                    }
                    let listType = try fourCC(at: child + 8)
                    if listType == "hdrl" { try parseHeaderList(child + 12, childEnd) }
                    if listType == "movi" { segments.append((child + 12)..<childEnd) }
                } else if childID == "idx1" {
                    try parseLegacyIndex(child + 8, childEnd - child - 8)
                }
                child = childEnd + (childEnd - child) % 2
            }
            offset = end + (end - offset) % 2
        }
        try parseStandardIndexes()
        guard !tracks.isEmpty, !segments.isEmpty else { throw FormatError.corrupt("AVI without streams or movi") }
        for index in tracks.indices where tracks[index].isVideo {
            let stream = streams[tracks[index].number - 1]
            guard let stride = stream.frameStride, stride > 1, let length = stream.videoLength,
                stream.keyframes.count == length, stream.keyframes.count >= stride * 3,
                stream.keyframes.count.isMultiple(of: stride)
            else { continue }
            tracks[index].defaultDuration = try Nanoseconds.scale(
                Int64(stride), by: stream.scale * Nanoseconds.perSecond, over: stream.rate)
        }
        position = segments[0].lowerBound
    }

    private func fourCC(at offset: Int64) throws -> String {
        String(decoding: try file.bytes(at: offset, count: 4), as: UTF8.self)
    }

    private func uint32(at offset: Int64) throws -> UInt32 {
        UInt32(littleEndian: try file.bytes(at: offset, count: 4), at: 0)
    }

    private mutating func parseHeaderList(_ start: Int64, _ end: Int64) throws {
        var offset = start
        var microsecondsPerFrame: Int64 = 0
        var totalFrames: Int64 = 0
        var extendedFrames: Int64?
        while offset + 8 <= end {
            try Task.checkCancellation()
            let id = try fourCC(at: offset)
            let size = Int64(try uint32(at: offset + 4))
            guard size + size % 2 <= end - offset - 8 else {
                throw FormatError.corrupt("AVI header chunk overruns its list")
            }
            if id == "LIST", size < 4 { throw FormatError.corrupt("short AVI list") }
            if id == "avih", size >= AVI.mainHeaderSize {
                let header = try file.bytes(at: offset + 8, count: AVI.mainHeaderSize)
                microsecondsPerFrame = Int64(UInt32(littleEndian: header, at: 0))
                totalFrames = Int64(UInt32(littleEndian: header, at: 16))
            } else if id == "LIST", try fourCC(at: offset + 8) == "strl" {
                try parseStream(offset + 12, min(offset + 8 + size, end))
            } else if id == "LIST", try fourCC(at: offset + 8) == "odml" {
                let dmlh = offset + 12
                if size >= 12, try fourCC(at: dmlh) == "dmlh" {
                    let length = Int64(try uint32(at: dmlh + 4))
                    if length >= 4, length + length % 2 <= size - 12 {
                        let frames = Int64(try uint32(at: dmlh + 8))
                        if frames > 0 { extendedFrames = frames }
                    }
                }
            }
            offset += 8 + size + size % 2
        }
        // Match packet timestamps, not rounded microseconds.
        if let video = tracks.first(where: \.isVideo) {
            let stream = streams[video.number - 1]
            if let length = stream.videoLength {
                duration = try Nanoseconds.scale(
                    extendedFrames ?? length, by: stream.scale * Nanoseconds.perSecond, over: stream.rate)
                return
            }
        }
        let microsecond = Nanoseconds.perSecond / 1_000_000
        duration =
            microsecondsPerFrame > 0
            ? try Nanoseconds.scale(microsecondsPerFrame, by: (extendedFrames ?? totalFrames) * microsecond, over: 1)
            : nil
    }

    private mutating func parseStream(_ start: Int64, _ end: Int64) throws {
        var offset = start
        var header: [UInt8] = []
        var format: [UInt8] = []
        var superIndex: [UInt8] = []
        while offset + 8 <= end {
            try Task.checkCancellation()
            let id = try fourCC(at: offset)
            let size = Int(try uint32(at: offset + 4))
            guard size <= Self.maximumHeaderChunk else { throw FormatError.corrupt("oversized stream header") }
            guard Int64(size + size % 2) <= end - offset - 8 else {
                throw FormatError.corrupt("AVI stream chunk overruns its list")
            }
            if id == "indx" {
                guard superIndex.isEmpty else { throw FormatError.corrupt("duplicate AVI stream index") }
                guard Int64(size) <= min(file.size, Self.maximumIndexBytes) - indexBytesRead else {
                    throw FormatError.corrupt("AVI index budget exceeded")
                }
                indexBytesRead += Int64(size)
            }
            let payload = try file.bytes(at: offset + 8, count: size)
            switch id {
            case "strh": header = payload
            case "strf": format = payload
            case "indx": superIndex = payload
            default: break
            }
            offset += 8 + Int64(size) + Int64(size % 2)
        }
        guard header.count >= AVI.minimumStreamHeaderSize else { throw FormatError.corrupt("short strh") }
        let type = String(decoding: header[0..<4], as: UTF8.self)
        let handler = String(decoding: header[4..<8], as: UTF8.self)
        let scale = Int64(UInt32(littleEndian: header, at: 20))
        let rate = Int64(UInt32(littleEndian: header, at: 24))
        let sampleSize = Int64(UInt32(littleEndian: header, at: 44))
        let index = streams.count
        let number = index + 1
        var info = StreamInfo(scale: max(scale, 1), rate: max(rate, 1), sampleSize: sampleSize, bytesPerSecond: 0)
        if type == "vids", format.count >= AVI.bitmapInfoSize {
            let width = Int(Int32(bitPattern: UInt32(littleEndian: format, at: 4)))
            let height = abs(Int(Int32(bitPattern: UInt32(littleEndian: format, at: 8))))
            _ = try VideoDecoders.checkedFrameBytes(width: width, height: height)
            let compression = String(decoding: format[16..<20], as: UTF8.self)
            var track = MediaTrack(
                number: number, kind: .video(width: width, height: height), codec: Self.videoCodec(compression, handler)
            )
            track.defaultDuration = try Nanoseconds.scale(info.scale, by: Nanoseconds.perSecond, over: info.rate)
            let length = Int64(UInt32(littleEndian: header, at: 32))
            if scale > 0, rate > 0, length > 0, length <= file.size / 8 {
                info.videoLength = length
            }
            if format.count > AVI.bitmapInfoSize { track.codecPrivate = Data(format[AVI.bitmapInfoSize...]) }
            tracks.append(track)
        } else if type == "auds", format.count >= AVI.waveFormatSize {
            let tag = UInt16(littleEndian: format, at: 0)
            let channels = Int(UInt16(littleEndian: format, at: 2))
            let sampleRate = Double(UInt32(littleEndian: format, at: 4))
            info.bytesPerSecond = Int64(UInt32(littleEndian: format, at: 8))
            let bits = Int(UInt16(littleEndian: format, at: 14))
            let isPCM = tag == 0x0001 || tag == 0x0003
            try AudioMetadata.validate(
                sampleRate: sampleRate, channels: channels, bitDepth: bits == 0 && !isPCM ? nil : bits)
            var track = MediaTrack(
                number: number, kind: .audio(sampleRate: sampleRate, channels: channels),
                codec: Self.audioCodec(tag, bits: bits)
            )
            if format.count > AVI.waveFormatExSize { track.codecPrivate = Data(format[AVI.waveFormatExSize...]) }
            tracks.append(track)
        } else {
            let kind: SkippedTrackKind = type == "txts" ? .subtitle : .data
            skippedStreams.insert(.track(number, kind: kind))
        }
        streams.append(info)
        if superIndex.count >= AVI.indexHeaderSize { try parseSuperIndex(superIndex, stream: index) }
    }

    static func videoCodec(_ compression: String, _ handler: String) -> MediaCodec {
        switch compression.uppercased() {
        case "MJPG", "AVRN", "LJPG", "JPGL": .mjpeg
        case "H264", "X264", "AVC1", "DAVC": .h264
        case "HEVC", "H265", "HVC1": .hevc
        case "XVID", "DIVX", "DX50", "FMP4", "MP4V", "M4S2": .mpeg4Part2
        case "VP80": .vp8
        case "VP90": .vp9
        case "AV01": .av1
        case "WMV1", "WMV2", "WMV3", "WVC1": .unsupported("WMV")
        case "DIV3", "MP43", "MP42": .unsupported("MS-MPEG4")
        default: .unsupported(compression.trimmingCharacters(in: .whitespaces).isEmpty ? handler : compression)
        }
    }

    static func audioCodec(_ tag: UInt16, bits: Int) -> MediaCodec {
        switch tag {
        case 0x0001: .pcm(bits: bits, float: false, bigEndian: false)
        case 0x0003: .pcm(bits: bits, float: true, bigEndian: false)
        case 0x0055: .mp3
        case 0x2000: .ac3
        case 0x00FF, 0x1610, 0x706D: .aac
        case 0x2001: .unsupported("DTS")
        case 0x0160, 0x0161, 0x0162, 0x0163: .unsupported("WMA")
        default: .unsupported(String(format: "audio format 0x%04X", tag))
        }
    }

    /// Keyframe flags in each stream's chunk order.
    private mutating func parseLegacyIndex(_ start: Int64, _ size: Int64) throws {
        guard indexReferences.isEmpty, streams.allSatisfy({ $0.keyframes.isEmpty }) else { return }
        let count = Int(size) / AVI.legacyIndexEntrySize
        let bytes = Int64(count * AVI.legacyIndexEntrySize)
        guard bytes <= min(file.size, Self.maximumIndexBytes) - indexBytesRead,
            Int64(count) <= min(file.size / Int64(AVI.legacyIndexEntrySize), Self.maximumIndexRecords)
                - indexRecordsRead
        else { throw FormatError.corrupt("AVI index budget exceeded") }
        indexBytesRead += bytes
        indexRecordsRead += Int64(count)
        let entries = try file.bytes(at: start, count: count * AVI.legacyIndexEntrySize)
        for entry in 0..<count {
            if entry.isMultiple(of: Self.cancellationInterval) { try Task.checkCancellation() }
            let base = entry * AVI.legacyIndexEntrySize
            let id = String(decoding: entries[base..<(base + 4)], as: UTF8.self)
            guard let stream = Self.streamNumber(id) else { continue }
            guard streams.indices.contains(stream) else { throw FormatError.corrupt("idx1 names a missing stream") }
            let flags = UInt32(littleEndian: entries, at: base + 4)
            streams[stream].appendIndex(
                keyframe: flags & AVI.keyframeFlag != 0, hasPayload: UInt32(littleEndian: entries, at: base + 12) != 0)
        }
    }

    private mutating func parseSuperIndex(_ index: [UInt8], stream: Int) throws {
        guard index[3] == AVI.indexOfIndexes else { throw FormatError.corrupt("indx is not an index of indexes") }
        let entries = Int(UInt32(littleEndian: index, at: 4))
        guard entries <= (index.count - AVI.indexHeaderSize) / AVI.superIndexEntrySize else {
            throw FormatError.corrupt("indx entry count exceeds its chunk")
        }
        for entry in 0..<entries {
            if entry.isMultiple(of: Self.cancellationInterval) { try Task.checkCancellation() }
            let base = AVI.indexHeaderSize + entry * AVI.superIndexEntrySize
            let low = UInt64(UInt32(littleEndian: index, at: base))
            let offset = UInt64(UInt32(littleEndian: index, at: base + 4)) << 32 | low
            let size = Int(UInt32(littleEndian: index, at: base + 8))
            guard offset < UInt64(file.size), size > 8 + AVI.indexHeaderSize,
                size <= Self.maximumIndexChunk, Int64(offset) <= file.size - Int64(size)
            else {
                throw FormatError.corrupt("indx entry out of range")
            }
            guard indexReferences.count < Self.maximumIndexReferences,
                Int64(size - 8) <= min(file.size, Self.maximumIndexBytes) - indexBytesRead
            else { throw FormatError.corrupt("AVI index budget exceeded") }
            indexBytesRead += Int64(size - 8)
            indexReferences.append(IndexReference(offset: Int64(offset), size: size, stream: stream))
        }
    }

    private mutating func parseStandardIndexes() throws {
        try Task.checkCancellation()
        let sorted = indexReferences.sorted { $0.offset < $1.offset }
        for index in sorted.indices.dropFirst() {
            guard sorted[index - 1].end <= sorted[index].offset else {
                throw FormatError.corrupt("overlapping AVI index references")
            }
        }
        if !indexReferences.isEmpty {
            for stream in streams.indices {
                streams[stream].keyframes = []
                streams[stream].frameStride = nil
            }
        }
        for (referenceNumber, reference) in indexReferences.enumerated() {
            if referenceNumber.isMultiple(of: Self.cancellationInterval) { try Task.checkCancellation() }
            let length = Int(try uint32(at: reference.offset + 4))
            guard length >= AVI.indexHeaderSize, length <= reference.size - 8 else {
                throw FormatError.corrupt(String(localized: "AVI chunk size out of range"))
            }
            let chunk = try file.bytes(at: reference.offset + 8, count: length)
            let count = Int(UInt32(littleEndian: chunk, at: 4))
            guard count <= (chunk.count - AVI.indexHeaderSize) / AVI.standardIndexEntrySize else {
                throw FormatError.corrupt("ix entry count exceeds its chunk")
            }
            guard
                Int64(count) <= min(file.size / Int64(AVI.standardIndexEntrySize), Self.maximumIndexRecords)
                    - indexRecordsRead
            else { throw FormatError.corrupt("AVI index budget exceeded") }
            indexRecordsRead += Int64(count)
            for record in 0..<count {
                if record.isMultiple(of: Self.cancellationInterval) { try Task.checkCancellation() }
                let sizeField = AVI.indexHeaderSize + record * AVI.standardIndexEntrySize + 4
                let size = UInt32(littleEndian: chunk, at: sizeField)
                streams[reference.stream].appendIndex(
                    keyframe: size & AVI.deltaFrameBit == 0, hasPayload: size & ~AVI.deltaFrameBit != 0)
            }
        }
    }

    static func streamNumber(_ id: String) -> Int? {
        let digits = id.utf8.prefix(2)
        let kind = id.suffix(2)
        let decimalDigits = UInt8(ascii: "0")...UInt8(ascii: "9")
        guard id.utf8.count == 4, digits.allSatisfy({ decimalDigits.contains($0) }),
            ["dc", "db", "wb", "pc"].contains(kind)
        else { return nil }
        return Int(String(decoding: digits, as: UTF8.self))
    }

    public mutating func nextPacket() throws -> MediaPacket? {
        while segmentIndex < segments.count {
            let end = listEnds.last ?? segments[segmentIndex].upperBound
            guard position + 8 <= end else {
                if listEnds.isEmpty {
                    segmentIndex += 1
                    if segmentIndex < segments.count { position = segments[segmentIndex].lowerBound }
                } else {
                    let listEnd = listEnds.removeLast()
                    position = listEnd + listEnd % 2
                }
                continue
            }
            let id = try fourCC(at: position)
            let size = Int64(try uint32(at: position + 4))
            let dataStart = position + 8
            guard size + size % 2 <= end - dataStart else {
                throw FormatError.corrupt("AVI chunk overruns its list")
            }
            if id == "LIST" {
                guard size >= 4 else { throw FormatError.corrupt("short AVI list") }
                listEnds.append(dataStart + size)
                position = dataStart + 4
                continue
            }
            position = dataStart + size + size % 2
            guard let stream = Self.streamNumber(id), streams.indices.contains(stream) else { continue }
            guard size <= Self.maximumMediaChunk else { throw FormatError.corrupt("oversized AVI chunk") }
            guard let track = tracks.first(where: { $0.number == stream + 1 }) else { continue }
            if size == 0 {
                try Task.checkCancellation()
                streams[stream].chunkIndex += 1
                continue
            }
            let payload = Data(try file.bytes(at: dataStart, count: Int(size)))
            return try packet(track: track, stream: stream, payload: payload)
        }
        return nil
    }

    private mutating func packet(track: MediaTrack, stream: Int, payload: Data) throws -> MediaPacket {
        var info = streams[stream]
        let timestamp: Int64
        if case .audio = track.kind, info.sampleSize > 0, info.bytesPerSecond > 0 {
            timestamp = try Nanoseconds.scale(info.bytesSeen, by: Nanoseconds.perSecond, over: info.bytesPerSecond)
        } else {
            let ticks = try Nanoseconds.scale(info.chunkIndex, by: info.scale, over: 1)
            timestamp = try Nanoseconds.scale(ticks, by: Nanoseconds.perSecond, over: info.rate)
        }
        let keyframe =
            info.chunkIndex < info.keyframes.count
            ? info.keyframes[Int(info.chunkIndex)] : !track.isVideo || track.codec == .mjpeg || info.chunkIndex == 0
        info.chunkIndex += 1
        info.bytesSeen += Int64(payload.count)
        streams[stream] = info
        return MediaPacket(track: track.number, timestamp: timestamp, isKeyframe: keyframe, payload: payload)
    }
}
