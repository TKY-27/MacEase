import AVFoundation
import AudioToolbox
import CoreMedia
import Formats
import Foundation

private let silenceChunkFrames = 4_096
private let maximumSynthesizedSilence = 600 * Nanoseconds.perSecond
private let pcmFrameRoundingTolerance = 0.5

struct PCMFrameContinuity {
    let sampleRate: Double
    let timestampToleranceFrames: Double

    init(sampleRate: Double, timestampQuantum: Int64?) {
        self.sampleRate = sampleRate
        timestampToleranceFrames =
            Double(timestampQuantum ?? 0) * sampleRate / Double(Nanoseconds.perSecond)
            + pcmFrameRoundingTolerance
    }

    func framePosition(_ timestamp: Int64) throws -> Int64 {
        let time = CMTime(value: timestamp, timescale: SampleBuffers.nanosecondScale)
        let frames = CMTimeConvertScale(
            CMTimeMultiplyByFloat64(time, multiplier: sampleRate), timescale: 1, method: .roundHalfAwayFromZero)
        guard frames.isNumeric else { throw EngineError.decodeFailed("audio frame count out of range") }
        return frames.value
    }

    func gap(
        at timestamp: Int64, relativeTo origin: Int64 = 0, adjustment: Int64 = 0, after frames: Int64,
        continuesPrevious: Bool = false
    )
        throws -> Int64
    {
        if continuesPrevious { return 0 }
        let (relative, timestampOverflow) = timestamp.subtractingReportingOverflow(origin)
        guard !timestampOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
        let (due, adjustmentOverflow) = try framePosition(relative).addingReportingOverflow(adjustment)
        guard !adjustmentOverflow else { throw EngineError.decodeFailed("audio frame count out of range") }
        let (difference, gapOverflow) = due.subtractingReportingOverflow(frames)
        guard !gapOverflow else { throw EngineError.decodeFailed("audio frame count out of range") }
        if frames > 0, abs(Double(difference)) <= timestampToleranceFrames { return 0 }
        return difference
    }
}

final class VideoPCMSource {
    private static let maximumDecodedLaceSamples = 250_000_000 / MemoryLayout<Float>.stride

    struct Chunk {
        let samples: [Float]
        let timestamp: Int64
        var continuesPrevious = false
    }

    private enum Source {
        case asset(AssetTrackReader)
        case stretched(TimeStretchedAudio)
        case timeline(TimelinePCMSource)
        case container(any MediaDemuxer, track: Int)
    }

    private var source: Source
    private var presentationEnd: CMTime?
    private let decoder: AudioPacketDecoder?
    private let start: Int64
    private let end: Int64
    private let codecDelay: Int64
    private let timestampQuantum: Int64?
    private var originTimestamp: Int64 = 0
    private var framesSinceOrigin: Int64 = 0
    private var returnedLaceSamples = false
    let sampleRate: Double
    let channels: Int

    init(input: MediaInput, track: MediaTrack, start: Int64, end: Int64) throws {
        guard case .audio(let sampleRate, let channels) = track.kind else {
            throw EngineError.decodeFailed("not an audio track")
        }
        try AudioMetadata.validate(sampleRate: sampleRate, channels: channels)
        self.start = start
        self.end = end
        codecDelay = track.codecDelay
        timestampQuantum = track.timestampQuantum
        switch input.backend {
        case .asset(let asset, _, let audio):
            guard let audio else { throw EngineError.decodeFailed("missing audio track") }
            let range = Transcoder.readerRange(start: start, end: end, track: track)
            if let limit = input.heAudioEnd, let rate = CMTimeScale(exactly: sampleRate) {
                presentationEnd = min(limit, range.end).convertScale(rate, method: .roundHalfAwayFromZero)
            }
            source = .asset(
                try AssetTrackReader(asset: asset, track: audio, number: track.number, mode: .pcm, range: range))
            decoder = nil
            self.sampleRate = sampleRate
            self.channels = channels
        default:
            guard let demuxer = try input.demuxer else { throw EngineError.decodeFailed("no demuxer") }
            source = .container(demuxer, track: track.number)
            let decoder = try AudioPacketDecoder(track: track)
            self.decoder = decoder
            self.sampleRate = decoder.sampleRate
            self.channels = decoder.channels
        }
    }

    init(stretched: TimeStretchedAudio, start: Int64) {
        source = .stretched(stretched)
        decoder = nil
        self.start = start
        end = .max
        codecDelay = 0
        timestampQuantum = nil
        sampleRate = stretched.sampleRate
        channels = stretched.channels
    }

    init(timeline: TimelinePCMSource) {
        source = .timeline(timeline)
        decoder = nil
        start = 0
        end = .max
        codecDelay = 0
        timestampQuantum = nil
        sampleRate = timeline.sampleRate
        channels = timeline.channels
    }

    func next() async throws -> Chunk? {
        switch source {
        case .timeline(let timeline):
            return try await timeline.next()
        case .stretched(let stretched):
            let offset = try Nanoseconds.from(seconds: Double(stretched.position) / sampleRate)
            guard let samples = try stretched.next() else { return nil }
            let (timestamp, overflow) = start.addingReportingOverflow(offset)
            guard !overflow else { throw EngineError.decodeFailed("audio timestamp out of range") }
            return Chunk(samples: samples, timestamp: timestamp)
        case .asset(let reader):
            while let sample = try await reader.nextSample() {
                guard let block = CMSampleBufferGetDataBuffer(sample) else {
                    throw EngineError.decodeFailed("PCM sample has no data")
                }
                guard let format = sample.formatDescription?.audioStreamBasicDescription,
                    format.mSampleRate == sampleRate, Int(format.mChannelsPerFrame) == channels
                else { throw EngineError.decodeFailed("decoded audio format differs from the track") }
                let bytes = CMBlockBufferGetDataLength(block)
                guard bytes.isMultiple(of: MemoryLayout<Float>.size) else {
                    throw EngineError.decodeFailed("invalid PCM sample length")
                }
                var count = bytes / MemoryLayout<Float>.size
                // HE-AAC sometimes flushes beyond the edit.
                if let presentationEnd {
                    let first = sample.presentationTimeStamp.convertScale(
                        presentationEnd.timescale, method: .roundHalfAwayFromZero)
                    let remaining = presentationEnd - first
                    guard remaining.isNumeric else { throw EngineError.decodeFailed("invalid PCM timestamp") }
                    if remaining.value <= 0 { continue }
                    if remaining.value < Int64(count / channels) { count = Int(remaining.value) * channels }
                }
                var samples = [Float](repeating: 0, count: count)
                let status = samples.withUnsafeMutableBytes { bytes in
                    guard let destination = bytes.baseAddress else {
                        return OSStatus(kCMBlockBufferBadLengthParameterErr)
                    }
                    return CMBlockBufferCopyDataBytes(
                        block, atOffset: 0, dataLength: bytes.count, destination: destination)
                }
                guard status == noErr else { throw EngineError.decodeFailed("PCM block copy (\(status))") }
                guard samples.allSatisfy(\.isFinite) else { throw EngineError.nonFiniteAudioSample }
                if !samples.isEmpty {
                    return Chunk(samples: samples, timestamp: SampleBuffers.nanoseconds(sample.presentationTimeStamp))
                }
            }
            return nil
        case .container(var demuxer, let track):
            defer { source = .container(demuxer, track: track) }
            while let packet = try demuxer.nextPacket() {
                try Task.checkCancellation()
                guard packet.track == track else { continue }
                let continuity = PCMFrameContinuity(sampleRate: sampleRate, timestampQuantum: timestampQuantum)
                let (adjustedTimestamp, timestampOverflow) = packet.timestamp.subtractingReportingOverflow(codecDelay)
                guard !timestampOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
                if !packet.continuesPrevious {
                    // Quantized block times keep contiguous frame positions.
                    let gap = try continuity.gap(
                        at: adjustedTimestamp, relativeTo: originTimestamp, after: framesSinceOrigin)
                    if gap != 0 {
                        originTimestamp = adjustedTimestamp
                        framesSinceOrigin = 0
                    }
                    returnedLaceSamples = false
                }
                // Dropped delay only moves samples later.
                if try timestamp(afterOriginFrames: framesSinceOrigin) >= end { return nil }
                let droppedBefore = decoder?.droppedLeadingFrames ?? 0
                let decoded = try decodedSamples(from: packet, demuxer: &demuxer)
                let dropped = (decoder?.droppedLeadingFrames ?? 0) - droppedBefore
                let (audibleFrame, delayOverflow) = framesSinceOrigin.addingReportingOverflow(Int64(dropped))
                guard !delayOverflow else { throw EngineError.decodeFailed("audio frame count out of range") }
                let packetTimestamp = try timestamp(afterOriginFrames: audibleFrame)
                let decodedFrames = decoded.count / channels
                let (followingFrames, frameOverflow) = audibleFrame.addingReportingOverflow(Int64(decodedFrames))
                guard !frameOverflow else { throw EngineError.decodeFailed("audio frame count out of range") }
                framesSinceOrigin = followingFrames
                let padding = try continuity.framePosition(packet.discardPadding ?? 0)
                let leading = padding < 0 ? Int(min(UInt64(decodedFrames), padding.magnitude)) : 0
                let trailing = padding > 0 ? Int(min(Int64(decodedFrames), padding)) : 0
                let availableFrames = decodedFrames - leading - trailing
                let leadingTime = try Nanoseconds.from(seconds: Double(leading) / sampleRate)
                let (timestamp, trimOverflow) = packetTimestamp.addingReportingOverflow(leadingTime)
                guard !trimOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
                let discarded = Int(
                    min(
                        Double(availableFrames),
                        max(
                            0,
                            ((Double(start) - Double(timestamp)) * sampleRate / Double(Nanoseconds.perSecond)).rounded()
                        )))
                let kept = Int(
                    min(
                        Double(availableFrames),
                        max(
                            0,
                            ((Double(end) - Double(timestamp)) * sampleRate / Double(Nanoseconds.perSecond)).rounded()))
                )
                if kept > discarded {
                    let continuesPrevious = packet.continuesPrevious && returnedLaceSamples
                    returnedLaceSamples = true
                    return Chunk(
                        samples: Array(decoded[(leading + discarded) * channels..<(leading + kept) * channels]),
                        timestamp: max(timestamp, start),
                        continuesPrevious: continuesPrevious)
                }
            }
            return nil
        }
    }

    private func timestamp(afterOriginFrames frames: Int64) throws -> Int64 {
        let offset = try Nanoseconds.from(seconds: Double(frames) / sampleRate)
        let (timestamp, overflow) = originTimestamp.addingReportingOverflow(offset)
        guard !overflow else { throw EngineError.decodeFailed("media timestamp out of range") }
        return timestamp
    }

    private func decodedSamples(from first: MediaPacket, demuxer: inout any MediaDemuxer) throws -> [Float] {
        guard let decoder else { throw EngineError.decodeFailed("missing audio decoder") }
        var packet = first
        packet.discardPadding = nil
        var samples = try decoder.decode(packet)
        guard first.discardPadding != nil, first.remainingLaceFrames > 0 else { return samples }
        guard samples.count <= Self.maximumDecodedLaceSamples else {
            throw FormatError.corrupt(String(localized: "Matroska cluster too large"))
        }
        var remaining = first.remainingLaceFrames
        while remaining > 0 {
            try Task.checkCancellation()
            guard var continuation = try demuxer.nextPacket() else {
                throw FormatError.corrupt(String(localized: "Matroska lace cannot be represented"))
            }
            guard continuation.track == first.track else { continue }
            guard continuation.continuesPrevious, continuation.remainingLaceFrames == remaining - 1 else {
                throw FormatError.corrupt(String(localized: "Matroska lace cannot be represented"))
            }
            continuation.discardPadding = nil
            let decoded = try decoder.decode(continuation)
            guard samples.count <= Self.maximumDecodedLaceSamples - decoded.count else {
                throw FormatError.corrupt(String(localized: "Matroska cluster too large"))
            }
            samples += decoded
            remaining -= 1
        }
        return samples
    }
}

final class AudioEncodeStage: StreamStage {
    private let volume: Float
    private static let flvPCMSampleRate = 44_100
    private let source: VideoPCMSource
    private let encoder: AudioPacketEncoder?
    private let converter: PCMConverter?
    private let nativeAAC: Bool
    private let channels: Int
    private let sampleRate: Int
    private let start: Int64
    private let number: Int
    private let maximumSilenceFrames: Int64
    private let continuity: PCMFrameContinuity
    private var position: Int64
    private var clockOrigin: Int64?
    private var sourceFrames: Int64 = 0
    private var pendingChunk: VideoPCMSource.Chunk?
    private var pendingSilenceFrames: Int64 = 0
    private var inputFrames: Int64 = 0
    private var encodedFrames: Int64 = 0
    private var synthesizedSilenceFrames: Int64 = 0
    private var sourceEnded = false
    private(set) var output: OutputTrack?

    init(
        input: MediaInput, track: MediaTrack?, number: Int, codec: MediaCodec, kilobits: Int, start: Int64, end: Int64,
        sourceOverride: VideoPCMSource? = nil, destination: OutputContainer = .mov, volume: Double = 1
    )
        throws
    {
        guard volume.isFinite, (0...1).contains(volume) else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
        self.volume = Float(volume)
        if let sourceOverride {
            source = sourceOverride
        } else {
            guard let track else { throw EngineError.decodeFailed("missing audio track") }
            source = try VideoPCMSource(input: input, track: track, start: start, end: end)
        }
        // The writer must signal AAC encoder priming.
        nativeAAC = codec == .aac && destination.fileType != nil
        self.start = start
        self.number = number
        position = start
        let format: AudioFormat
        switch codec {
        case .aac: format = .m4aAAC
        case .opus: format = .opus
        case .vorbis: format = .ogg
        case .pcm(bits: 16, float: false, bigEndian: false): format = .wav
        default: throw EngineError.unsupportedCodec(codec.displayName)
        }
        sampleRate =
            destination == .flv && codec.isPCM ? Self.flvPCMSampleRate : Int(format.outputSampleRate(source.sampleRate))
        continuity = PCMFrameContinuity(sampleRate: source.sampleRate, timestampQuantum: track?.timestampQuantum)
        maximumSilenceFrames = Int64(
            (Double(maximumSynthesizedSilence) * source.sampleRate / Double(Nanoseconds.perSecond)).rounded(.down))
        channels = format.outputChannels(source.channels)
        if sourceOverride != nil || volume != 1, channels != source.channels || (destination == .flv && channels > 2) {
            throw EngineError.audioChannelLayoutUnsupported
        }
        converter =
            Double(sampleRate) == source.sampleRate && channels == source.channels
            ? nil
            : try PCMConverter(
                sampleRate: source.sampleRate, channels: source.channels, toSampleRate: Double(sampleRate),
                channels: channels)
        encoder =
            codec.isPCM || nativeAAC
            ? nil
            : try AudioPacketEncoder(
                codec: codec, sampleRate: sampleRate, channels: channels, kilobits: kilobits)
        var described = MediaTrack(
            number: number, kind: .audio(sampleRate: Double(sampleRate), channels: channels), codec: codec,
            codecPrivate: encoder?.codecPrivate)
        if codec == .opus, let encoder {
            described.codecDelay = Int64(encoder.delay) * Nanoseconds.perSecond / Int64(sampleRate)
            described.seekPreRoll = 80 * Nanoseconds.perMillisecond
        }
        output = OutputTrack(track: described, format: nil)
        if nativeAAC {
            output?.format = try PCMFormat.make(sampleRate: Double(sampleRate), channels: channels).formatDescription
            output?.aacBitrate =
                try format.nearestKilobits(kilobits, sampleRate: Double(sampleRate), channels: channels) * 1_000
        }
    }

    var nextTime: Int64? { sourceEnded ? nil : position }

    func pull() async throws -> [MediaPacket] {
        guard !sourceEnded else { return [] }
        while true {
            try Task.checkCancellation()
            let chunk: VideoPCMSource.Chunk
            if let pendingChunk {
                chunk = pendingChunk
            } else if let next = try await source.next() {
                chunk = next
            } else {
                break
            }
            pendingChunk = nil
            if clockOrigin == nil {
                clockOrigin = max(start, chunk.timestamp)
                position = clockOrigin ?? start
            }
            let gap = try continuity.gap(
                at: chunk.timestamp, relativeTo: clockOrigin ?? start, after: sourceFrames,
                continuesPrevious: chunk.continuesPrevious)
            if pendingSilenceFrames > 0 || gap > 0 {
                if pendingSilenceFrames == 0 {
                    let (projected, budgetOverflow) = synthesizedSilenceFrames.addingReportingOverflow(gap)
                    guard !budgetOverflow, projected <= maximumSilenceFrames else {
                        throw EngineError.decodeFailed("audio synthesized silence exceeds 10 minutes")
                    }
                    pendingSilenceFrames = gap
                }
                let frames = Int(min(pendingSilenceFrames, Int64(silenceChunkFrames)))
                pendingSilenceFrames -= Int64(frames)
                pendingChunk = chunk
                let (following, overflow) = sourceFrames.addingReportingOverflow(Int64(frames))
                guard !overflow else { throw EngineError.decodeFailed("audio frame count out of range") }
                sourceFrames = following
                let silence = [Float](repeating: 0, count: frames * source.channels)
                let converted = try converter?.convert(silence) ?? silence
                let packets = try encoded(converted)
                let (total, totalOverflow) = synthesizedSilenceFrames.addingReportingOverflow(Int64(frames))
                guard !totalOverflow else { throw EngineError.decodeFailed("audio frame count out of range") }
                synthesizedSilenceFrames = total
                if !packets.isEmpty { return packets }
                continue
            }
            let overlap = Int(min(UInt64(chunk.samples.count / source.channels), gap < 0 ? gap.magnitude : 0))
            let remaining = chunk.samples.count / source.channels - overlap
            let (following, overflow) = sourceFrames.addingReportingOverflow(Int64(remaining))
            guard !overflow else { throw EngineError.decodeFailed("audio frame count out of range") }
            sourceFrames = following
            let kept = overlap == 0 ? chunk.samples : Array(chunk.samples.dropFirst(overlap * source.channels))
            let converted = try converter?.convert(kept) ?? kept
            let packets = try encoded(converted)
            if !packets.isEmpty { return packets }
        }
        let tail = try converter?.finish() ?? []
        var packets = try encoded(tail)
        if let encoder { packets += try timed(try encoder.finish()) }
        if output?.track.codec == .opus, let encoder, !packets.isEmpty {
            let (excess, excessOverflow) = encodedFrames.subtractingReportingOverflow(inputFrames)
            let (unpadded, delayOverflow) = excess.subtractingReportingOverflow(Int64(encoder.delay))
            guard !excessOverflow, !delayOverflow else {
                throw EngineError.encodeFailed("audio frame count out of range")
            }
            packets[packets.count - 1].discardPadding = try Nanoseconds.scale(
                max(0, unpadded), by: Nanoseconds.perSecond, over: Int64(sampleRate))
        }
        sourceEnded = true
        return packets
    }

    private func encoded(_ samples: [Float]) throws -> [MediaPacket] {
        guard !samples.isEmpty else { return [] }
        guard samples.allSatisfy(\.isFinite) else { throw EngineError.nonFiniteAudioSample }
        let samples = volume == 1 ? samples : samples.map { $0 * volume }
        let (following, overflow) = inputFrames.addingReportingOverflow(Int64(samples.count / channels))
        guard !overflow else { throw EngineError.encodeFailed("audio frame count out of range") }
        inputFrames = following
        if let encoder { return try timed(try encoder.encode(samples)) }
        if nativeAAC {
            let bytes = samples.withUnsafeBytes { Data($0) }
            return try timed([EncodedAudioPacket(data: bytes, frames: samples.count / channels)])
        }
        var bytes = Data(capacity: samples.count * MemoryLayout<Int16>.size)
        for sample in samples {
            var word = Int16(
                clamping: Int((Double(min(max(sample, -1), 1)) * Double(Int16.max)).rounded())
            ).littleEndian
            withUnsafeBytes(of: &word) { bytes.append(contentsOf: $0) }
        }
        return try timed([EncodedAudioPacket(data: bytes, frames: samples.count / channels)])
    }

    private func timed(_ encoded: [EncodedAudioPacket]) throws -> [MediaPacket] {
        try encoded.map { packet in
            let origin = clockOrigin ?? start
            let offset = try Nanoseconds.scale(encodedFrames, by: Nanoseconds.perSecond, over: Int64(sampleRate))
            let (timestamp, timestampOverflow) = origin.addingReportingOverflow(offset)
            let (followingFrames, framesOverflow) = encodedFrames.addingReportingOverflow(Int64(packet.frames))
            guard !timestampOverflow, !framesOverflow else {
                throw EngineError.encodeFailed("audio timestamp out of range")
            }
            let followingOffset = try Nanoseconds.scale(
                followingFrames, by: Nanoseconds.perSecond, over: Int64(sampleRate))
            let (following, followingOverflow) = origin.addingReportingOverflow(followingOffset)
            let (duration, durationOverflow) = following.subtractingReportingOverflow(timestamp)
            guard !followingOverflow, !durationOverflow else {
                throw EngineError.encodeFailed("audio timestamp out of range")
            }
            encodedFrames = followingFrames
            position = following
            return MediaPacket(
                track: number, timestamp: timestamp, duration: duration, isKeyframe: true, payload: packet.data)
        }
    }
}

enum VideoAudio {
    private static let aacLowComplexity = 2
    private static let adtsHeaderLength = 7
    private static let adtsMaximumFrameLength = (1 << 13) - 1
    private static let flacStreamInfoLength = 34
    private static let flacMarkerLength = 4
    private static let flacBlockHeaderLength = 4
    private static let opusSampleRate = 48_000
    static func extractOriginal(url: URL, context: ItemContext) async throws -> ItemResult {
        let input = try await MediaInput.open(url)
        guard let track = input.audio else {
            throw EngineError.invalidInput(.malformed("no audio track"))
        }
        let candidates: [AudioFormat] = [.m4aAAC, .m4aALAC, .mp3, .flac, .ogg, .opus, .wav, .aiff]
        guard let format = candidates.first(where: { canCopy(track, to: $0) }) else {
            throw EngineError.audioCopyUnsupported
        }
        let metadata = try await VideoMetadata.load(from: input)
        let losses = metadata.losses(for: nil, includingVideo: false, includingAudio: true)
        if !losses.isEmpty { context.warn(.videoMetadataDropped(losses)) }
        let name = url.deletingPathExtension().lastPathComponent + "." + format.fileExtension
        let output = try context.stagingURL(for: url, name: name)
        try await copy(
            input, track: track, format: format, to: output, unchangedTiming: true, progress: context.progress)
        return .derived(nextTo: url, outputs: [StagedFile(url: output, name: name, check: .audio)])
    }

    static func extract(
        _ format: AudioFormat, kilobits: Int? = nil, url: URL, context: ItemContext
    ) async throws -> ItemResult {
        let input = try await MediaInput.openWithFallback(
            url, context: context, enforceStreamConsent: false, extractingAudio: (format, kilobits))
        guard let track = input.audio, case .audio(let sampleRate, let channels) = track.kind else {
            throw EngineError.invalidInput(.malformed("no audio track"))
        }
        if kilobits != nil {
            try format.validateExtraction(kilobits: kilobits, sampleRate: sampleRate, channels: channels)
        }
        let metadata = try await VideoMetadata.load(from: input)
        let losses = metadata.losses(for: nil, includingVideo: false, includingAudio: true)
        if !losses.isEmpty { context.warn(.videoMetadataDropped(losses)) }
        let name = url.deletingPathExtension().lastPathComponent + "." + format.fileExtension
        func result(_ output: URL) -> ItemResult {
            .derived(nextTo: url, outputs: [StagedFile(url: output, name: name, check: .audio)])
        }
        if !input.isFallback, kilobits == nil, canCopy(track, to: format) {
            let copyURL = try context.stagingURL(for: url, name: name)
            do {
                try await copy(input, track: track, format: format, to: copyURL, progress: context.progress)
                return result(copyURL)
            } catch EngineError.audioCopyTimingUnsupported where format == .aac {
                // ADTS cannot represent edits or gaps.
                try FileManager.default.removeItem(at: copyURL)
            }
        }
        let precision = try await encodingPrecision(input, track: track, format: format)
        var target = AudioTarget.defaults(for: format, settings: context.settings.audio)
        if let kilobits {
            target.kilobits = kilobits
            target.variableQuality = nil
        }
        let output = try context.stagingURL(for: url, name: name)
        try await encode(
            input, track: track, sampleRate: sampleRate, target: target, to: output, precision: precision,
            progress: context.progress)
        return result(output)
    }

    static func encode(
        _ input: MediaInput, track: MediaTrack, sampleRate: Double, target: AudioTarget, to output: URL,
        precision: (bits: Int?, float: Bool)? = nil, progress: (Double) -> Void
    ) async throws {
        let depth: (bits: Int?, float: Bool)
        if let precision {
            depth = precision
        } else {
            depth = try await encodingPrecision(input, track: track, format: target.format)
        }
        let source = try VideoPCMSource(input: input, track: track, start: 0, end: .max)
        let encoder = try AudioFileEncoder(
            url: output, target: target, sampleRate: source.sampleRate, channels: source.channels,
            bitDepth: depth.bits ?? 24, isFloat: depth.float)
        var frames: Int64 = 0
        var synthesizedSilenceFrames: Int64 = 0
        let continuity = PCMFrameContinuity(sampleRate: source.sampleRate, timestampQuantum: track.timestampQuantum)
        let expectedFrames = max(sampleRate * Double(input.duration) / Double(Nanoseconds.perSecond), 1)
        let maximumSilenceFrames = Int64(
            (Double(maximumSynthesizedSilence) * source.sampleRate / Double(Nanoseconds.perSecond)).rounded(.down))
        while let chunk = try await source.next() {
            try Task.checkCancellation()
            let gap = try continuity.gap(
                at: chunk.timestamp, after: frames, continuesPrevious: chunk.continuesPrevious)
            if gap > 0 {
                let (projected, budgetOverflow) = synthesizedSilenceFrames.addingReportingOverflow(gap)
                guard !budgetOverflow, projected <= maximumSilenceFrames else {
                    throw EngineError.decodeFailed("audio synthesized silence exceeds 10 minutes")
                }
                var missing = gap
                while missing > 0 {
                    try Task.checkCancellation()
                    let count = Int(min(missing, Int64(silenceChunkFrames)))
                    try await encoder.write([Float](repeating: 0, count: count * source.channels))
                    let (following, overflow) = frames.addingReportingOverflow(Int64(count))
                    guard !overflow else { throw EngineError.encodeFailed("audio frame count out of range") }
                    frames = following
                    missing -= Int64(count)
                    let (total, totalOverflow) = synthesizedSilenceFrames.addingReportingOverflow(Int64(count))
                    guard !totalOverflow else { throw EngineError.decodeFailed("audio frame count out of range") }
                    synthesizedSilenceFrames = total
                }
            }
            let overlap = Int(min(UInt64(chunk.samples.count / source.channels), gap < 0 ? gap.magnitude : 0))
            let kept = overlap == 0 ? chunk.samples : Array(chunk.samples.dropFirst(overlap * source.channels))
            try await encoder.write(kept)
            let (following, overflow) = frames.addingReportingOverflow(Int64(kept.count / source.channels))
            guard !overflow else { throw EngineError.encodeFailed("audio frame count out of range") }
            frames = following
            progress(min(1, Double(frames) / expectedFrames))
        }
        try await encoder.finish()
    }

    private static func encodingPrecision(_ input: MediaInput, track: MediaTrack, format: AudioFormat) async throws
        -> (bits: Int?, float: Bool)
    {
        var bits: Int?
        var float = false
        if let fallbackOrigin = input.fallbackOrigin {
            float = fallbackOrigin.isFloat
            bits = fallbackOrigin.isLosslessAudio ? fallbackOrigin.bitDepth : nil
        } else {
            switch track.codec {
            case .pcm(let depth, let floatingPoint, _):
                bits = depth
                float = floatingPoint
            case .alac, .flac:
                if case .asset(_, _, let audio) = input.backend, let audio {
                    let descriptions = try await audio.load(.formatDescriptions)
                    let depths = descriptions.map { description -> Int? in
                        guard let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else {
                            return nil
                        }
                        if basic.mBitsPerChannel > 0 { return Int(basic.mBitsPerChannel) }
                        switch basic.mFormatFlags {
                        case kAppleLosslessFormatFlag_16BitSourceData: return 16
                        case kAppleLosslessFormatFlag_20BitSourceData: return 20
                        case kAppleLosslessFormatFlag_24BitSourceData: return 24
                        case kAppleLosslessFormatFlag_32BitSourceData: return 32
                        default: return nil
                        }
                    }
                    if !depths.isEmpty, depths.allSatisfy({ $0 != nil }) { bits = depths.compactMap { $0 }.max() }
                } else if track.codec == .flac, validFLACHeader(track.codecPrivate), let header = track.codecPrivate {
                    let packedDepthOffset = flacMarkerLength + flacBlockHeaderLength + 12
                    let bytes = [UInt8](header)
                    bits = Int(bytes[packedDepthOffset] & 1) << 4 | Int(bytes[packedDepthOffset + 1] >> 4)
                    bits = bits.map { $0 + 1 }
                }
                if bits == nil, !format.isLossy {
                    throw EngineError.unsupportedCodec(
                        String(
                            localized: "Unknown audio bit depth",
                            comment: "Lossless extraction requires known precision"))
                }
            default: break
            }
        }
        let maximumIntegerDepth = 24
        let maximumFloatDepth = 32
        if !format.isLossy, let bits, bits > (float ? maximumFloatDepth : maximumIntegerDepth) {
            throw EngineError.unsupportedCodec(
                String(
                    localized: "Audio precision cannot be preserved", comment: "Extraction exceeds decoder precision"))
        }
        return (bits, float)
    }

    private static func canCopy(_ track: MediaTrack, to format: AudioFormat) -> Bool {
        switch format {
        case .m4aAAC: return track.codec == .aac
        case .aac: return track.codec == .aac && track.codecDelay == 0 && aacConfiguration(track.codecPrivate) != nil
        case .m4aALAC: return track.codec == .alac
        case .mp3: return track.codec == .mp3
        case .ogg: return track.codec == .vorbis
        case .opus: return track.codec == .opus
        case .flac: return track.codec == .flac && validFLACHeader(track.codecPrivate)
        case .wav:
            if case .pcm(let bits, let float, let bigEndian) = track.codec {
                return !bigEndian && [8, 16, 24, 32].contains(bits) && (!float || bits == 32)
            }
            return false
        case .aiff:
            if case .pcm(let bits, let float, let bigEndian) = track.codec {
                return bigEndian && !float && [16, 24, 32].contains(bits)
            }
            return false
        default: return false
        }
    }

    private static func aacConfiguration(_ codecPrivate: Data?) -> (frequency: Int, channels: Int)? {
        // FFmpeg also signals absent SBR explicitly.
        guard let codecPrivate,
            codecPrivate.count == 2
                || (codecPrivate.count == 5 && codecPrivate.suffix(3).elementsEqual([0x56, 0xE5, 0]))
        else { return nil }
        let bytes = [UInt8](codecPrivate)
        let profile = Int(bytes[0] >> 3)
        let frequency = Int(bytes[0] & 7) << 1 | Int(bytes[1] >> 7)
        let channels = Int(bytes[1] >> 3 & 15)
        guard profile == aacLowComplexity, frequency < 13, (1...7).contains(channels), bytes[1] & 7 == 0
        else { return nil }
        return (frequency, channels)
    }

    private static func validFLACHeader(_ codecPrivate: Data?) -> Bool {
        guard let codecPrivate, codecPrivate.starts(with: Data("fLaC".utf8)) else { return false }
        let bytes = [UInt8](codecPrivate)
        var cursor = flacMarkerLength
        var first = true
        while cursor + flacBlockHeaderLength <= bytes.count {
            let flags = bytes[cursor]
            let length = Int(bytes[cursor + 1]) << 16 | Int(bytes[cursor + 2]) << 8 | Int(bytes[cursor + 3])
            if first && (flags & 0x7F != 0 || length != flacStreamInfoLength) { return false }
            cursor += flacBlockHeaderLength + length
            if cursor > bytes.count { return false }
            if flags & 0x80 != 0 { return cursor == bytes.count }
            first = false
        }
        return false
    }

    private static func copy(
        _ input: MediaInput, track: MediaTrack, format: AudioFormat, to output: URL,
        unchangedTiming: Bool = false,
        progress: (Double) -> Void
    ) async throws {
        let stage = try await PacketCopyStage(input: input, track: track, number: 1, start: 0, end: .max)
        switch format {
        case .m4aAAC, .m4aALAC:
            if unchangedTiming, track.codecDelay != 0 { throw EngineError.audioCopyTimingUnsupported }
            guard let outputTrack = stage.output else { throw EngineError.decodeFailed("missing audio track") }
            let sink = try AssetWriterSink(url: output, fileType: .m4a, tracks: [outputTrack], transform: .identity)
            do {
                while stage.nextTime != nil {
                    try Task.checkCancellation()
                    for packet in try await stage.pull() {
                        guard !packet.continuesPrevious, packet.remainingLaceFrames == 0 else {
                            throw EngineError.unsupportedCodec(track.codec.displayName)
                        }
                        try await sink.write(packet)
                        progress(Double(packet.timestamp) / Double(max(input.duration, 1)))
                    }
                }
                try await sink.finish()
            } catch {
                sink.cancel()
                throw error
            }
        case .aac, .mp3, .flac:
            if unchangedTiming, track.codecDelay != 0 { throw EngineError.audioCopyTimingUnsupported }
            guard case .audio(let rate, _) = track.kind else { throw EngineError.decodeFailed("missing audio track") }
            let continuity = PCMFrameContinuity(sampleRate: rate, timestampQuantum: track.timestampQuantum)
            var aacFrames: Int64 = 0
            var nextTimestamp: Int64 = 0
            try Data().write(to: output, options: .withoutOverwriting)
            let file = try FileHandle(forWritingTo: output)
            defer { try? file.close() }
            if format == .flac, let codecPrivate = track.codecPrivate { try file.write(contentsOf: codecPrivate) }
            while stage.nextTime != nil {
                try Task.checkCancellation()
                for packet in try await stage.pull() {
                    if unchangedTiming {
                        guard let duration = packet.duration, !packet.continuesPrevious,
                            packet.trimDurationAtStart ?? 0 == 0,
                            packet.outputTimestamp == nil || packet.outputTimestamp == packet.timestamp,
                            abs(Double(packet.timestamp) - Double(nextTimestamp))
                                <= Double(max(track.timestampQuantum ?? 0, 1))
                        else {
                            throw EngineError.audioCopyTimingUnsupported
                        }
                        let (end, overflow) = packet.timestamp.addingReportingOverflow(duration)
                        guard !overflow else { throw EngineError.decodeFailed("media timestamp out of range") }
                        nextTimestamp = end
                    }
                    if format == .aac {
                        // Channel headers require multiple bytes.
                        guard packet.payload.count > 1 else {
                            throw EngineError.unsupportedCodec(track.codec.displayName)
                        }
                        guard packet.trimDurationAtStart ?? 0 == 0, packet.discardPadding ?? 0 == 0,
                            packet.outputTimestamp == nil || packet.outputTimestamp == packet.timestamp,
                            try continuity.gap(
                                at: packet.timestamp, after: aacFrames, continuesPrevious: packet.continuesPrevious)
                                == 0
                        else { throw EngineError.audioCopyTimingUnsupported }
                        let (next, overflow) = aacFrames.addingReportingOverflow(Int64(AACEncoder.framesPerPacket))
                        guard !overflow else { throw EngineError.decodeFailed("audio frame count out of range") }
                        aacFrames = next
                        try file.write(contentsOf: adtsHeader(track: track, payloadLength: packet.payload.count))
                    } else if packet.discardPadding ?? 0 != 0 {
                        throw EngineError.unsupportedCodec(track.codec.displayName)
                    }
                    try file.write(contentsOf: packet.payload)
                    progress(Double(packet.timestamp) / Double(max(input.duration, 1)))
                }
            }
            try file.close()
        case .ogg, .opus:
            try await copyOgg(stage, input: input, track: track, format: format, to: output, progress: progress)
        case .wav, .aiff:
            try await copyPCM(
                stage, input: input, track: track, format: format, to: output,
                unchangedTiming: unchangedTiming, progress: progress)
        default:
            throw EngineError.unsupportedCodec(track.codec.displayName)
        }
    }

    private static func adtsHeader(track: MediaTrack, payloadLength: Int) throws -> Data {
        guard let config = aacConfiguration(track.codecPrivate),
            payloadLength <= adtsMaximumFrameLength - adtsHeaderLength
        else {
            throw EngineError.decodeFailed("AAC cannot be copied to ADTS")
        }
        let length = payloadLength + adtsHeaderLength
        let frequency = config.frequency
        let channels = config.channels
        return Data([
            0xFF, 0xF1, UInt8(1 << 6 | frequency << 2 | channels >> 2),
            UInt8((channels & 3) << 6 | length >> 11), UInt8(length >> 3 & 0xFF),
            UInt8((length & 7) << 5 | 0x1F), 0xFC,
        ])
    }

    private static func copyOgg(
        _ stage: PacketCopyStage, input: MediaInput, track: MediaTrack, format: AudioFormat, to output: URL,
        progress: (Double) -> Void
    ) async throws {
        guard let codecPrivate = track.codecPrivate,
            case .audio(let sampleRate, _) = track.kind
        else { throw EngineError.decodeFailed("missing Ogg codec headers") }
        let continuity = PCMFrameContinuity(
            sampleRate: format == .opus ? Double(Self.opusSampleRate) : sampleRate,
            timestampQuantum: track.timestampQuantum)
        var decodedFrames: Int64 = 0
        var rawTrack = track
        rawTrack.codecDelay = 0
        let decoder = try AudioPacketDecoder(track: rawTrack)
        let writer = try OggPacketWriter(url: output)
        if format == .opus {
            try writer.writeHeader(codecPrivate)
            try writer.writeHeader(Data("OpusTags".utf8) + VorbisComment.encode(AudioTags()))
        } else {
            for header in try VorbisAudioDecoder.headers(codecPrivate: codecPrivate) {
                try writer.writeHeader(header)
            }
        }
        var held: MediaPacket?
        var heldEndFrames: Int64 = 0
        let rate = format == .opus ? Self.opusSampleRate : Int(sampleRate)
        while stage.nextTime != nil {
            try Task.checkCancellation()
            for packet in try await stage.pull() {
                guard !packet.continuesPrevious, packet.remainingLaceFrames == 0,
                    packet.discardPadding ?? 0 >= 0
                else {
                    throw EngineError.unsupportedCodec(track.codec.displayName)
                }
                guard packet.trimDurationAtStart ?? 0 == 0, packet.outputTimestamp == nil,
                    try continuity.gap(at: packet.timestamp, after: decodedFrames) == 0
                else { throw EngineError.audioCopyTimingUnsupported }
                var raw = packet
                raw.discardPadding = nil
                decodedFrames += Int64(try decoder.decode(raw).count / decoder.channels)
                if let held {
                    guard held.discardPadding ?? 0 == 0 else {
                        throw EngineError.unsupportedCodec(track.codec.displayName)
                    }
                    try writer.write(held.payload, granule: heldEndFrames, last: false)
                }
                held = packet
                heldEndFrames = decodedFrames
                progress(Double(packet.timestamp) / Double(max(input.duration, 1)))
            }
        }
        guard let held else { throw EngineError.decodeFailed("empty audio stream") }
        let delay = try continuity.framePosition(track.codecDelay)
        if format == .opus {
            guard try OpusHead(codecPrivate).preSkip == delay else {
                throw EngineError.audioCopyTimingUnsupported
            }
        } else if delay != 0 {
            throw EngineError.audioCopyTimingUnsupported
        }
        let padding = try Nanoseconds.scale(held.discardPadding ?? 0, by: Int64(rate), over: Nanoseconds.perSecond)
        let (adjustedGranule, granuleOverflow) = decodedFrames.subtractingReportingOverflow(padding)
        guard !granuleOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
        let granule = max(0, adjustedGranule)
        try writer.write(held.payload, granule: granule, last: true)
        try writer.close()
    }

    private static func copyPCM(
        _ stage: PacketCopyStage, input: MediaInput, track: MediaTrack, format: AudioFormat, to output: URL,
        unchangedTiming: Bool,
        progress: (Double) -> Void
    ) async throws {
        guard case .audio(let sampleRate, let channels) = track.kind,
            case .pcm(let bits, let float, let bigEndian) = track.codec
        else { throw EngineError.decodeFailed("not PCM audio") }
        let bytesPerFrame = bits / 8 * channels
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsPacked
                | (float ? kAudioFormatFlagIsFloat : bits == 8 ? 0 : kAudioFormatFlagIsSignedInteger)
                | (bigEndian ? kAudioFormatFlagIsBigEndian : 0),
            mBytesPerPacket: UInt32(bytesPerFrame), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerFrame), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: UInt32(bits), mReserved: 0)
        var audioFile: AudioFileID?
        let type = format == .wav ? kAudioFileWAVEType : kAudioFileAIFFType
        let created = AudioFileCreateWithURL(output as CFURL, type, &description, [], &audioFile)
        guard created == noErr, let audioFile else { throw EngineError.encodeFailed("AudioFileCreate \(created)") }
        do {
            var packetNumber: Int64 = 0
            var synthesizedSilenceFrames: Int64 = 0
            let continuity = PCMFrameContinuity(sampleRate: sampleRate, timestampQuantum: track.timestampQuantum)
            let maximumSilenceFrames = try continuity.framePosition(maximumSynthesizedSilence)
            let codecDelay = try continuity.framePosition(track.codecDelay)
            var pendingCodecDelay = codecDelay
            func write(_ payload: Data) throws {
                guard !payload.isEmpty else { return }
                let expectedPackets = UInt32(payload.count / bytesPerFrame)
                var packetCount = expectedPackets
                let status = payload.withUnsafeBytes { bytes in
                    guard let address = bytes.baseAddress else {
                        return OSStatus(kAudioFileInvalidPacketOffsetError)
                    }
                    return AudioFileWritePackets(
                        audioFile, false, UInt32(bytes.count), nil, packetNumber, &packetCount, address)
                }
                guard status == noErr, packetCount == expectedPackets else {
                    throw EngineError.encodeFailed("AudioFileWritePackets \(status)")
                }
                let (following, overflow) = packetNumber.addingReportingOverflow(Int64(packetCount))
                guard !overflow else { throw EngineError.encodeFailed("audio frame count out of range") }
                packetNumber = following
            }
            while stage.nextTime != nil {
                try Task.checkCancellation()
                for packet in try await stage.pull() {
                    guard packet.payload.count.isMultiple(of: bytesPerFrame) else {
                        throw EngineError.decodeFailed("unaligned PCM packet")
                    }
                    let count = Int64(packet.payload.count / bytesPerFrame)
                    let leading = try continuity.framePosition(packet.trimDurationAtStart ?? 0)
                    let padding = try continuity.framePosition(packet.discardPadding ?? 0)
                    if unchangedTiming, leading != 0 || padding != 0 || codecDelay != 0 {
                        throw EngineError.audioCopyTimingUnsupported
                    }
                    // Decoders drop the delay before padding.
                    let delayTrim = min(count, pendingCodecDelay)
                    pendingCodecDelay -= delayTrim
                    let initialTrim = min(count, delayTrim + max(0, leading))
                    let negativePadding = padding < 0 ? min(UInt64(count - initialTrim), padding.magnitude) : 0
                    let first = initialTrim + Int64(negativePadding)
                    let last = count - min(count - delayTrim, max(0, padding))
                    guard last > first else { continue }
                    let adjustment: Int64
                    if packet.outputTimestamp == nil {
                        let (trimmed, overflow) = first.subtractingReportingOverflow(codecDelay)
                        guard !overflow else { throw EngineError.decodeFailed("audio frame count out of range") }
                        adjustment = trimmed
                    } else {
                        adjustment = 0
                    }
                    let gap = try continuity.gap(
                        at: packet.outputTimestamp ?? packet.timestamp,
                        adjustment: adjustment,
                        after: packetNumber, continuesPrevious: packet.continuesPrevious)
                    if unchangedTiming, gap != 0 { throw EngineError.audioCopyTimingUnsupported }
                    if gap > 0 {
                        let (total, overflow) = synthesizedSilenceFrames.addingReportingOverflow(gap)
                        guard !overflow, total <= maximumSilenceFrames else {
                            throw EngineError.decodeFailed("audio synthesized silence exceeds 10 minutes")
                        }
                        var missing = gap
                        while missing > 0 {
                            try Task.checkCancellation()
                            let frames = Int(min(missing, Int64(silenceChunkFrames)))
                            try write(Data(repeating: bits == 8 ? 128 : 0, count: frames * bytesPerFrame))
                            missing -= Int64(frames)
                        }
                        synthesizedSilenceFrames = total
                    }
                    let overlap = Int64(min(UInt64(last - first), gap < 0 ? gap.magnitude : 0))
                    if first + overlap < last {
                        try write(
                            packet.payload.subdata(in: Int(first + overlap) * bytesPerFrame..<Int(last) * bytesPerFrame)
                        )
                    }
                    progress(Double(packet.timestamp) / Double(max(input.duration, 1)))
                }
            }
        } catch {
            AudioFileClose(audioFile)
            throw error
        }
        let closed = AudioFileClose(audioFile)
        guard closed == noErr else { throw EngineError.encodeFailed("AudioFileClose \(closed)") }
    }

}
