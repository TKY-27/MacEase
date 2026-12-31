import AVFoundation
import CoreMedia
import Formats
import Foundation

struct TranscodePlan {
    enum Video {
        case copy
        case encode(VideoEncoding, FrameEdit)
        case toneMapToSDR(VideoEncoding)
    }

    enum Audio {
        case copy
        case encode(MediaCodec, kilobits: Int)
    }

    var container: OutputContainer
    var video: Video?
    var audio: Audio?
    /// Source nanoseconds.
    var range: Range<Int64>?
    /// Copies start at the preceding keyframe.
    var startsAtKeyframe = true
    /// Display matrix for copied MP4 and MOV.
    var transform: CGAffineTransform?
    /// Replaces backgrounds before encoding.
    var matte: BackgroundMatte?
    var toneMapToSDR = false
    var playbackSpeed = 1.0
    var volume = 1.0
    var timeline: VideoTimeline?
    var sourceInputs: [MediaInput]?
    var metadata: VideoMetadata?
    var copiedDisplayTrack: MediaTrack?
    var copiedDisplayFormat: CMFormatDescription?
    var derived = false
    var carriesTimecode = false

    var masksContent: Bool { timeline?.masksContent ?? false }
}

/// Pulls one output stream in time order.
protocol StreamStage: AnyObject {
    var output: OutputTrack? { get }
    /// Next packet's source time; `nil` when drained.
    var nextTime: Int64? { get }
    func pull() async throws -> [MediaPacket]
}

enum Transcoder {
    /// Open ranges read to the end.
    static func readerTime(_ nanoseconds: Int64) -> CMTime {
        nanoseconds == .max ? .positiveInfinity : CMTime(value: nanoseconds, timescale: SampleBuffers.nanosecondScale)
    }

    static func readerRange(start: Int64, end: Int64, track: MediaTrack) -> CMTimeRange {
        func boundary(_ nanoseconds: Int64) -> CMTime {
            let time = readerTime(nanoseconds)
            guard time.isNumeric, track.codec.isPCM, case .audio(let rate, _) = track.kind,
                let scale = CMTimeScale(exactly: rate), scale > 0
            else { return time }
            let sample = time.convertScale(scale, method: .roundHalfAwayFromZero)
            // Preserve intentional cuts between samples.
            return SampleBuffers.nanoseconds(sample) == nanoseconds ? sample : time
        }
        return CMTimeRange(start: boundary(start), end: boundary(end))
    }

    static func run(
        _ input: MediaInput, plan: TranscodePlan, to url: URL, progress: (Double) -> Void
    ) async throws {
        if case .copy = plan.video, plan.container.fileType == nil,
            (plan.transform ?? input.transform) != .identity
        {
            throw EngineError.videoDisplayTransformUnsupported
        }
        let start = try await startTime(input, plan: plan)
        // Streams may outlast the container's stated duration.
        let end = plan.range?.upperBound ?? .max
        let timing = try VideoTiming(start: start, speed: plan.playbackSpeed)
        let progressEnd =
            try plan.timeline.map { try Nanoseconds.from(seconds: $0.duration) }
            ?? timing.outputTime(plan.range?.upperBound ?? input.duration)
        var stages: [any StreamStage] = []
        if let video = plan.video, let track = input.video {
            stages.append(
                try await videoStage(
                    video, track: track, input: input, matte: plan.matte, start: start, end: end,
                    toneMapToSDR: plan.toneMapToSDR, destination: plan.container, speed: plan.playbackSpeed,
                    timeline: plan.timeline, sourceInputs: plan.sourceInputs,
                    preservesVideoPresentation: plan.carriesTimecode && plan.container == .mov))
        }
        let audioInput = plan.sourceInputs?.first(where: { $0.audio != nil }) ?? input
        if let audio = plan.audio {
            let number = stages.count + 1
            if let timeline = plan.timeline, case .encode(let codec, let kilobits) = audio {
                if audioInput.audio != nil || timeline.music != nil {
                    let source = try await TimelinePCMSource(
                        input: audioInput, track: audioInput.audio, timeline: timeline, inputs: plan.sourceInputs,
                        stagingDirectory: url.deletingLastPathComponent())
                    stages.append(
                        try AudioEncodeStage(
                            input: input, track: audioInput.audio, number: number, codec: codec, kilobits: kilobits,
                            start: 0, end: progressEnd, sourceOverride: VideoPCMSource(timeline: source),
                            destination: plan.container))
                }
            } else if let track = audioInput.audio {
                switch audio {
                case .copy:
                    stages.append(
                        try await PacketCopyStage(
                            input: input, track: track, number: number, start: start, end: end,
                            destination: plan.container, stagingDirectory: url.deletingLastPathComponent()))
                case .encode(let codec, let kilobits):
                    if plan.playbackSpeed == 1 {
                        stages.append(
                            try AudioEncodeStage(
                                input: input, track: track, number: number, codec: codec, kilobits: kilobits,
                                start: start, end: end, destination: plan.container, volume: plan.volume))
                    } else {
                        let stretched = try await TimeStretchedAudio(
                            input: input, track: track, start: start, end: end, speed: plan.playbackSpeed,
                            stagingDirectory: url.deletingLastPathComponent())
                        stages.append(
                            try AudioEncodeStage(
                                input: input, track: track, number: number, codec: codec, kilobits: kilobits,
                                start: start, end: end,
                                sourceOverride: VideoPCMSource(stretched: stretched, start: start),
                                destination: plan.container, volume: plan.volume))
                    }
                }
            }
        }
        guard !stages.isEmpty else { throw EngineError.invalidInput(.emptyInput) }
        var primed: [[MediaPacket]] = []
        for stage in stages { primed.append(try await prime(stage)) }
        var tracks = try stages.map { stage in
            guard let output = stage.output else { throw EngineError.encodeFailed("stream produced nothing") }
            return output
        }
        let properties: VideoMetadata
        if let cached = plan.metadata {
            properties = cached
        } else {
            properties = try await VideoMetadata.load(from: input, masked: plan.masksContent)
        }
        properties.apply(to: &tracks, container: plan.container)
        // FLV alone cannot store negative decode times.
        let firstDecode = primed.flatMap { $0 }.compactMap(\.decodeTimestamp).min() ?? start
        let origin = plan.container == .flv ? min(start, firstDecode) : start
        let transform: CGAffineTransform
        switch plan.video {
        case .copy, .toneMapToSDR: transform = plan.transform ?? input.transform
        default: transform = .identity
        }
        let timecode: NativeTimecode?
        if plan.carriesTimecode, case .asset(let asset, _, _) = input.backend {
            timecode = try await NativeTimecode(asset: asset)
        } else {
            timecode = nil
        }
        var sink = try Sinks.make(
            plan.container, url: url, tracks: tracks, transform: transform,
            fullFrameRatePlaybackIntent: properties.fullFrameRatePlaybackIntent, timecode: timecode)
        var queues = primed.map { $0[...] }
        do {
            while let index = try await earliest(stages, queues, sink: sink) {
                try Task.checkCancellation()
                guard !queues[index].isEmpty else {
                    queues[index] = try await stages[index].pull()[...]
                    continue
                }
                // A blocked input must not starve others.
                let packet = queues[index].removeFirst()
                try await sink.write(rebased(packet, origin: origin))
                progress((Double(packet.timestamp) - Double(start)) / max(Double(progressEnd) - Double(start), 1))
            }
            try await sink.finish()
        } catch {
            sink.cancel()
            throw error
        }
    }

    private static let readinessPoll = Duration.milliseconds(2)

    /// Earliest stream the sink accepts now.
    private static func earliest(
        _ stages: [any StreamStage], _ queues: [ArraySlice<MediaPacket>], sink: any PacketSink
    ) async throws -> Int? {
        while true {
            try await sink.checkHealth()
            try Task.checkCancellation()
            var ready: Int?
            var earliestTime = Int64.max
            var pending = false
            for index in stages.indices {
                guard let time = queues[index].first?.timestamp ?? stages[index].nextTime else {
                    stages[index].output.map { sink.endTrack($0.track.number) }
                    continue
                }
                pending = true
                if (ready == nil || time < earliestTime), sink.accepts(track: stages[index].output?.track.number ?? 0) {
                    ready = index
                    earliestTime = time
                }
            }
            if let ready { return ready }
            if !pending { return nil }
            try await Task.sleep(for: readinessPoll)
        }
    }

    private static func prime(_ stage: any StreamStage) async throws -> [MediaPacket] {
        var packets: [MediaPacket] = []
        while packets.isEmpty, stage.nextTime != nil { packets = try await stage.pull() }
        return packets
    }

    private static func rebased(_ packet: MediaPacket, origin: Int64) throws -> MediaPacket {
        var shifted = packet
        let (timestamp, timestampOverflow) = packet.timestamp.subtractingReportingOverflow(origin)
        guard !timestampOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
        shifted.timestamp = timestamp
        if let outputTimestamp = packet.outputTimestamp {
            let (rebasedOutput, outputOverflow) = outputTimestamp.subtractingReportingOverflow(origin)
            guard !outputOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
            shifted.outputTimestamp = rebasedOutput
        }
        if let decodeTimestamp = packet.decodeTimestamp {
            let (rebasedDecode, decodeOverflow) = decodeTimestamp.subtractingReportingOverflow(origin)
            guard !decodeOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
            shifted.decodeTimestamp = rebasedDecode
        }
        return shifted
    }

    private static func videoStage(
        _ video: TranscodePlan.Video, track: MediaTrack, input: MediaInput, matte: BackgroundMatte?, start: Int64,
        end: Int64, toneMapToSDR: Bool, destination: OutputContainer, speed: Double, timeline: VideoTimeline?,
        sourceInputs: [MediaInput]?, preservesVideoPresentation: Bool
    ) async throws -> any StreamStage {
        switch video {
        case .copy:
            return try await PacketCopyStage(
                input: input, track: track, number: 1, start: start, end: end, destination: destination,
                preservesVideoPresentation: preservesVideoPresentation)
        case .encode(let encoding, let edit):
            if let timeline {
                return try TimelineFrameEncodeStage(
                    input: input, encoding: encoding, edit: edit, timeline: timeline, toneMapToSDR: toneMapToSDR,
                    inputs: sourceInputs)
            }
            return try await FrameEncodeStage(
                input: input, encoding: encoding, edit: edit, matte: matte, start: start, end: end,
                toneMapToSDR: toneMapToSDR, speed: speed,
                preservesLeadingEdit: preservesVideoPresentation || input.isFallback)
        case .toneMapToSDR(let encoding):
            return try await SDRFrameEncodeStage(input: input, encoding: encoding)
        }
    }

    /// Copied video must begin on a keyframe.
    private static func startTime(_ input: MediaInput, plan: TranscodePlan) async throws -> Int64 {
        guard let requested = plan.range?.lowerBound, requested > 0 else { return 0 }
        guard plan.startsAtKeyframe, case .copy = plan.video else { return requested }
        return try await keyframe(atOrBefore: requested, in: input)
    }

    static func keyframe(atOrBefore time: Int64, in input: MediaInput) async throws -> Int64 {
        guard let video = input.video else { return time }
        if case .asset(_, let track?, _) = input.backend {
            return try AssetKeyframes.time(atOrBefore: time, in: track)
        }
        guard var demuxer = try input.demuxer else { return time }
        var keyframe: Int64 = 0
        while let packet = try demuxer.nextPacket() {
            try Task.checkCancellation()
            if packet.track == video.number, packet.isKeyframe, packet.timestamp <= time {
                keyframe = max(keyframe, packet.timestamp)
            }
        }
        return keyframe
    }
}

enum AssetKeyframes {
    static func time(atOrBefore time: Int64, in track: AVAssetTrack) throws -> Int64 {
        let target = CMTime(value: time, timescale: SampleBuffers.nanosecondScale)
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: target) else {
            throw EngineError.decodeFailed("track has no sample index")
        }
        while !cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue {
            guard cursor.stepInDecodeOrder(byCount: -1) == -1 else { return 0 }
        }
        return SampleBuffers.nanoseconds(cursor.presentationTimeStamp)
    }
}

/// Compressed packets of one track, unchanged.
final class PacketCopyStage: StreamStage {
    private enum Source {
        case asset(AssetTrackReader)
        case container(any MediaDemuxer, sourceTrack: Int)
    }

    /// Deeper than any B-frame pyramid in practice.
    private static let reorderWindow = 16
    private static let maximumPrimingPackets = 64
    private static let reorderingCodecs: Set<MediaCodec> = [.h264, .hevc, .mpeg4Part2]
    /// Below one sample at supported rates.
    private static let timestampRounding: Int64 = 1_000

    private var source: Source
    private let number: Int
    private let start: Int64
    private let end: Int64
    private let isVideo: Bool
    private let codec: MediaCodec
    private let preservesLacing: Bool
    private let usesPresentedAudioTime: Bool
    private let usesCodecDelay: Bool
    private let synthesizesDecodeTimes: Bool
    private var window: [MediaPacket] = []
    private var sourceEnded = false
    private var seenKeyframe = false
    private var lastDecodeTime: Int64?
    private var reorderShift: Int64?
    private var pendingAsset: [MediaPacket] = []
    private var unresolvedLaceStart: Int64?
    private var primingStart: Int64?
    private var codecDelay: Int64?
    private var containerDelay: Int64 = 0
    private var pendingPriming: Int64?
    private var audibleStart: Int64?
    private var containerShift: Int64?
    private var aacPacketDuration: Int64?
    private var prerollDirectory: URL?
    private var nativePreroll: (start: Int64, delay: Int64)?
    private let preservesVideoPresentation: Bool
    private(set) var output: OutputTrack?

    init(
        input: MediaInput, track: MediaTrack, number: Int, start: Int64, end: Int64,
        destination: OutputContainer? = nil, preservesVideoPresentation: Bool = false, stagingDirectory: URL? = nil
    ) async throws {
        self.number = number
        self.start = start
        self.end = end
        isVideo = track.isVideo
        self.preservesVideoPresentation = preservesVideoPresentation && track.isVideo
        codec = track.codec
        let matroska = destination == .mkv || destination == .webm
        preservesLacing = destination == nil || matroska
        usesPresentedAudioTime = !track.isVideo && (destination == .avi || destination == .flv) && track.codec != .opus
        usesCodecDelay = !track.isVideo && matroska && track.codec != .opus
        var described = track
        described.number = number
        switch input.backend {
        case .asset(let asset, let video, let audio):
            guard let assetTrack = track.isVideo ? video : audio else {
                throw EngineError.decodeFailed("missing track")
            }
            let formats = try await assetTrack.load(.formatDescriptions)
            if !track.isVideo, track.codec == .aac, formats.count != 1 {
                throw EngineError.unsupportedCodec(track.codec.displayName)
            }
            let range = Transcoder.readerRange(start: start, end: end, track: track)
            source = .asset(
                try AssetTrackReader(asset: asset, track: assetTrack, number: number, mode: .packets, range: range))
            output = OutputTrack(track: described, format: formats.first)
            synthesizesDecodeTimes = false
        default:
            guard let demuxer = try input.demuxer else { throw EngineError.decodeFailed("no demuxer") }
            if matroska {
                described.defaultDuration = demuxer.tracks.first { $0.number == track.number }?.defaultDuration
            }
            // Opus, PCM and native copies keep packets.
            let trimless = !matroska && destination?.fileType == nil
            if trimless, !track.isVideo, track.codec != .opus, !track.codec.isPCM, track.codecDelay > 0 {
                containerDelay = track.codecDelay
                aacPacketDuration = try track.aacFrameDuration()
                if start == 0 { pendingPriming = track.codecDelay }
            }
            source = .container(demuxer, sourceTrack: track.number)
            if destination?.fileType != nil, start == 0, end == .max, track.codec == .aac, track.codecDelay > 0 {
                prerollDirectory = stagingDirectory
            }
            output = OutputTrack(track: described, format: nil)
            synthesizesDecodeTimes = Self.reorderingCodecs.contains(track.codec)
        }
    }

    var nextTime: Int64? {
        if let first = window.first { return first.timestamp }
        return sourceEnded ? nil : start
    }

    func pull() async throws -> [MediaPacket] {
        // Track headers need the whole priming run.
        while !sourceEnded, window.count < Self.reorderWindow || (primingStart != nil && codecDelay == nil) {
            if primingStart != nil, codecDelay == nil, window.count >= Self.maximumPrimingPackets {
                throw EngineError.audioCopyTimingUnsupported
            }
            guard var packet = try await nextRaw() else {
                sourceEnded = true
                break
            }
            if usesPresentedAudioTime, let presented = packet.outputTimestamp {
                if let duration = packet.duration, let trimmed = packet.trimDurationAtStart, trimmed >= duration {
                    continue
                }
                let (packetStart, overflow) = presented.subtractingReportingOverflow(packet.trimDurationAtStart ?? 0)
                guard !overflow else { throw EngineError.decodeFailed("media timestamp out of range") }
                guard packetStart >= start else { continue }
                packet.timestamp = packetStart
                packet.outputTimestamp = nil
                packet.decodeTimestamp = nil
                packet.trimDurationAtStart = nil
                packet.discardPadding = nil
            } else if usesCodecDelay, let presented = packet.outputTimestamp {
                guard try delayPriming(&packet, presented: presented) else { continue }
            } else if containerDelay > 0 {
                guard try placesDelayedPacket(&packet) else { continue }
            } else if !isVideo {
                guard packet.timestamp >= start || packet.trimDurationAtStart != nil else { continue }
            }
            if isVideo, !seenKeyframe {
                guard packet.isKeyframe, packet.timestamp >= start else { continue }
                seenKeyframe = true
            }
            window.append(packet)
        }
        if primingStart != nil, codecDelay == nil { window = [] }
        guard !window.isEmpty else { return [] }
        if reorderShift == nil { reorderShift = synthesizesDecodeTimes ? try shift(for: window) : 0 }
        if let prerollDirectory {
            self.prerollDirectory = nil
            if let track = output?.track, window.count >= 2,
                let packet = try await NativeAACPreroll.recover(
                    track: track, first: window[0], next: window[1], directory: prerollDirectory)
            {
                window[0] = packet
                nativePreroll = (packet.timestamp, track.codecDelay)
            }
        }
        // Keep late frames that earlier frames reference.
        guard window.contains(where: { ($0.outputTimestamp ?? $0.timestamp) < end }) else {
            window = []
            sourceEnded = true
            return []
        }
        var packet = window.removeFirst()
        if let nativePreroll {
            packet.outputTimestamp = max(
                nativePreroll.start, try Self.delayed(packet.timestamp, by: -nativePreroll.delay))
        }
        if synthesizesDecodeTimes, packet.decodeTimestamp == nil {
            packet.decodeTimestamp = try decodeTime(for: packet)
        }
        packet.track = number
        return [packet]
    }

    private func nextRaw() async throws -> MediaPacket? {
        switch source {
        case .asset(let reader):
            do {
                while pendingAsset.isEmpty,
                    let packets = try await reader.nextPackets(preservingVideoPresentation: preservesVideoPresentation)
                { pendingAsset = packets }
            } catch let error as FormatError where !isVideo && error == SampleBuffers.scaledAudioTiming {
                throw EngineError.audioCopyTimingUnsupported
            }
            return pendingAsset.isEmpty ? nil : pendingAsset.removeFirst()
        case .container(var demuxer, let sourceTrack):
            defer { source = .container(demuxer, sourceTrack: sourceTrack) }
            while let packet = try demuxer.nextPacket() {
                try Task.checkCancellation()
                guard packet.track == sourceTrack else { continue }
                if !packet.continuesPrevious {
                    if let unresolvedLaceStart {
                        try validateLace(
                            from: unresolvedLaceStart,
                            to: packet.timestamp > unresolvedLaceStart ? packet.timestamp : .max)
                        self.unresolvedLaceStart = nil
                    }
                    if packet.remainingLaceFrames > 0, packet.timestamp < end {
                        if !preservesLacing, packet.timestamp >= start {
                            throw EngineError.unsupportedCodec(codec.displayName)
                        }
                        if let duration = packet.laceDuration {
                            let (following, overflow) = packet.timestamp.addingReportingOverflow(duration)
                            guard !overflow else { throw EngineError.decodeFailed("media timestamp out of range") }
                            try validateLace(from: packet.timestamp, to: following)
                        } else {
                            unresolvedLaceStart = packet.timestamp
                        }
                    }
                }
                return packet
            }
            if let unresolvedLaceStart {
                try validateLace(from: unresolvedLaceStart, to: .max)
                self.unresolvedLaceStart = nil
            }
            return nil
        }
    }

    private func validateLace(from timestamp: Int64, to following: Int64) throws {
        if timestamp >= end || following <= start { return }
        guard preservesLacing, timestamp >= start, following <= end else {
            throw EngineError.unsupportedCodec(codec.displayName)
        }
    }

    /// Matroska has CodecDelay instead of edit lists.
    private func delayPriming(_ packet: inout MediaPacket, presented: Int64) throws -> Bool {
        let leading = packet.trimDurationAtStart ?? 0
        let (packetStart, overflow) = presented.subtractingReportingOverflow(leading)
        guard !overflow else { throw EngineError.decodeFailed("media timestamp out of range") }
        packet.timestamp = packetStart
        packet.trimDurationAtStart = nil
        if let codecDelay {
            // Later edits keep ADR 0024's whole packets.
            if let duration = packet.duration, leading >= duration { return false }
            packet.timestamp = try Self.delayed(packetStart, by: codecDelay)
            return true
        }
        if primingStart == nil { output?.track.defaultDuration = packet.duration }
        let first = primingStart ?? packetStart
        primingStart = first
        guard leading < packet.duration ?? .max else { return true }
        let (delay, delayOverflow) = presented.subtractingReportingOverflow(first)
        guard !delayOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
        codecDelay = delay
        output?.track.codecDelay = delay
        for index in window.indices { window[index].timestamp = try Self.delayed(window[index].timestamp, by: delay) }
        packet.timestamp = try Self.delayed(packetStart, by: delay)
        return true
    }

    /// Whole packets on the presented timeline.
    private func placesDelayedPacket(_ packet: inout MediaPacket) throws -> Bool {
        let blockTime = packet.timestamp
        packet.timestamp = try Self.delayed(blockTime, by: containerShift ?? -containerDelay)
        if packet.discardPadding ?? 0 > 0 { packet.discardPadding = nil }
        guard let remaining = pendingPriming else { return packet.timestamp >= start }
        // First block bounds the audible start.
        let audible = audibleStart ?? blockTime
        audibleStart = audible
        guard let duration = packet.duration ?? aacPacketDuration, duration > 0 else {
            throw EngineError.audioCopyTimingUnsupported
        }
        let (roundedRemaining, overflow) = remaining.addingReportingOverflow(Self.timestampRounding)
        guard !overflow else { throw EngineError.audioCopyTimingUnsupported }
        pendingPriming = roundedRemaining >= duration ? max(0, remaining - duration) : nil
        guard pendingPriming == nil else { return false }
        let firstAudibleTime = max(audible, packet.timestamp)
        let (shift, shiftOverflow) = firstAudibleTime.subtractingReportingOverflow(blockTime)
        guard !shiftOverflow else { throw EngineError.audioCopyTimingUnsupported }
        containerShift = shift
        packet.timestamp = firstAudibleTime
        return true
    }

    private static func delayed(_ timestamp: Int64, by delay: Int64) throws -> Int64 {
        let (result, overflow) = timestamp.addingReportingOverflow(delay)
        guard !overflow else { throw EngineError.decodeFailed("media timestamp out of range") }
        return result
    }

    /// Keeps decode times at or before presentation.
    private func shift(for packets: [MediaPacket]) throws -> Int64 {
        let sorted = packets.map(\.timestamp).sorted()
        var shift: Int64 = 0
        for (presentation, packet) in zip(sorted, packets) {
            let (difference, overflow) = presentation.subtractingReportingOverflow(packet.timestamp)
            guard !overflow else { throw EngineError.decodeFailed("media timestamp out of range") }
            shift = max(shift, difference)
        }
        return shift
    }

    private func decodeTime(for packet: MediaPacket) throws -> Int64 {
        let next = ([packet] + window).map(\.timestamp).min() ?? packet.timestamp
        let (candidate, overflow) = next.subtractingReportingOverflow(reorderShift ?? 0)
        guard !overflow else { throw EngineError.decodeFailed("media timestamp out of range") }
        var time = min(candidate, packet.timestamp)
        if let last = lastDecodeTime, time <= last {
            let (following, incrementOverflow) = last.addingReportingOverflow(1)
            guard !incrementOverflow else { throw EngineError.decodeFailed("media timestamp out of range") }
            time = following
        }
        lastDecodeTime = time
        return time
    }
}

/// Re-encoded at a constant frame rate.
final class FrameEncodeStage: StreamStage {
    private let sampler: FrameSampler
    private var encoder: any VideoFrameEncoder
    private var upcoming: Int64?

    private let matte: BackgroundMatte?

    init(
        input: MediaInput, encoding: VideoEncoding, edit: FrameEdit, matte: BackgroundMatte?, start: Int64,
        end: Int64, toneMapToSDR: Bool = false, speed: Double = 1, preservesLeadingEdit: Bool = false
    ) async throws {
        var firstFrame = start
        if preservesLeadingEdit, start == 0, end == .max, speed == 1, case .asset(_, let video?, _) = input.backend,
            let segment = try await video.load(.segments).first(where: { !$0.isEmpty })
        {
            firstFrame = max(start, SampleBuffers.nanoseconds(segment.timeMapping.target.start))
        }
        sampler = try await FrameSampler(
            input: input, frameDuration: encoding.frameDuration, edit: edit, start: firstFrame, end: end,
            hdr: encoding.hdr, toneMapToSDR: toneMapToSDR, speed: speed)
        encoder = try VideoEncoders.make(encoding, track: 1)
        self.matte = matte
        upcoming = firstFrame
    }

    var output: OutputTrack? {
        let track = encoder.track
        let fromToolbox: Set<MediaCodec> = [.h264, .hevc, .prores]
        if fromToolbox.contains(track.codec), encoder.formatDescription == nil { return nil }
        return OutputTrack(track: track, format: encoder.formatDescription)
    }

    var nextTime: Int64? { upcoming }

    func pull() async throws -> [MediaPacket] {
        guard upcoming != nil else { return [] }
        guard let frame = try await sampler.next() else {
            upcoming = nil
            return try encoder.finish()
        }
        upcoming = frame.timestamp
        let image = try await matte?.apply(frame.image) ?? frame.image
        return try encoder.encode(image, timestamp: frame.timestamp)
    }
}
