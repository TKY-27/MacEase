import AVFoundation
import Formats
import Foundation

enum VideoCompressor {
    private static let audioKilobits = [128, 96, 64]
    private static let maximumAudioShare = 0.2
    private static let resolutionSteps = [2160, 1440, 1080, 720, 480]
    private static let containerShare = 0.02
    /// Encoders miss proportionally; aim mid-band.
    private static let correctionAim = 0.96
    private static let minimumBitsPerPixelFrame = 0.04
    private static let reducedFrameRate = 30
    private static let defaultQuality = 0.75
    private static let minimumTargetShare = 0.92
    private static let h264HighProfile: UInt8 = 100

    private struct Destination {
        let container: OutputContainer
        let mediaCodec: MediaCodec
        let audioCodec: MediaCodec
        let limits: MediaLimits
        let target: Int64?
        let edit: FrameEdit
        let encoding: VideoEncoding
        let audio: TranscodePlan.Audio?
        let audioBitrate: Double
    }

    static func trial(_ compression: VideoCompression, input: MediaInput, context: ItemContext) async throws
        -> (url: URL, bytes: Int64, duration: Int64)
    {
        guard input.video != nil, input.duration > 0 else {
            throw EngineError.invalidInput(.malformed("video must have a positive duration"))
        }
        let destination = try await destination(compression, input: input)
        let carryPlan = try await NativeTimecodePlan.make(
            for: input, destination: destination.container, preservesTiming: false)
        var edit = destination.edit
        var encoding = destination.encoding
        while belowPixelBudget(encoding), reduce(&encoding, edit: &edit, compression: compression) {}
        let duration = min(input.duration, 3 * Nanoseconds.perSecond)
        var plan = TranscodePlan(
            container: destination.container, video: .encode(encoding, edit),
            audio: destination.audio,
            range: 0..<duration)
        // Avoid splitting a compressed audio packet.
        var copiedBytes = 0.0
        if case .copy = plan.audio, destination.audioBitrate > 0 {
            copiedBytes = destination.audioBitrate * Double(duration) / Double(Nanoseconds.perSecond) / 8
            plan.audio = nil
        }
        let sample = try await attemptWithAudioFallback(
            input, originalURL: input.url, plan: plan, carryPlan: carryPlan,
            name: "sample." + destination.container.fileExtension, context: context)
        guard let bytes = Int64(exactly: (Double(sample.bytes) + copiedBytes).rounded()) else {
            throw EngineError.encodeFailed("video size out of range")
        }
        return (sample.url, bytes, duration)
    }

    static func run(_ compression: VideoCompression, url: URL, context: ItemContext) async throws -> ItemResult {
        try Task.checkCancellation()
        if case .bytes(let target) = compression.goal, target > 0 {
            guard let originalBytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                throw EngineError.decodeFailed("video size unavailable")
            }
            if originalBytes > 0, Int64(originalBytes) <= target {
                try await StagedMediaFallback.rejectExternalReferencesIfApplicable(url)
                return .skipped(.alreadyDone)
            }
        }
        let input = try await MediaInput.openWithFallback(url, context: context)
        if input.hasMultipleTracks { throw EngineError.invalidInput(.multipleTracks) }
        _ = try VideoDisplayOrientation(input.transform)
        guard input.video != nil, input.duration > 0 else {
            throw EngineError.invalidInput(.malformed("video must have a positive duration"))
        }
        let destination = try await destination(compression, input: input)
        let carryPlan = try await NativeTimecodePlan.make(
            for: input, destination: destination.container, preservesTiming: preservesTiming(compression),
            omitting: context.omittedStreams)
        try carryPlan.requireConsent(omitting: context.omittedStreams, context: context)
        if let maximum = destination.limits.maxDurationSeconds,
            Double(input.duration) / Double(Nanoseconds.perSecond) > maximum
        {
            throw EngineError.invalidInput(.tooLong(limitSeconds: maximum))
        }
        let name = url.deletingPathExtension().lastPathComponent + "." + destination.container.fileExtension
        guard let target = destination.target else {
            let plan = TranscodePlan(
                container: destination.container, video: .encode(destination.encoding, destination.edit),
                audio: destination.audio)
            let output = try await attemptWithAudioFallback(
                input, originalURL: url, plan: plan, carryPlan: carryPlan, name: name, context: context)
            if case .quality = compression.goal {
                guard let originalBytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                    throw EngineError.decodeFailed("video size unavailable")
                }
                guard output.bytes < Int64(originalBytes) else { return .skipped(.outputNotSmaller) }
            }
            return try await finish(output.url, originalURL: url, carryPlan: carryPlan, context: context, name: name)
        }
        guard target > 0 else { throw EngineError.invalidInput(.malformed("target bytes must be positive")) }
        var search = TargetSearch(
            input: input, originalURL: url, destination: destination, carryPlan: carryPlan,
            context: context, name: name, target: target)
        if let copied = try await search.copyIfPossible(compression) {
            return try await finish(copied, originalURL: url, carryPlan: carryPlan, context: context, name: name)
        }
        let output = try await search.encode(compression)
        return try await finish(output, originalURL: url, carryPlan: carryPlan, context: context, name: name)
    }

    private struct TargetSearch {
        let input: MediaInput
        let originalURL: URL
        var destination: Destination
        let carryPlan: NativeTimecodePlan
        let context: ItemContext
        let name: String
        let target: Int64
        private var smallest = Int64.max
        private var oversizedVideo = false

        init(
            input: MediaInput, originalURL: URL, destination: Destination, carryPlan: NativeTimecodePlan,
            context: ItemContext, name: String, target: Int64
        ) {
            self.input = input
            self.originalURL = originalURL
            self.destination = destination
            self.carryPlan = carryPlan
            self.context = context
            self.name = name
            self.target = target
        }

        mutating func copyIfPossible(_ compression: VideoCompression) async throws -> URL? {
            let edit = destination.edit
            guard !input.isFallback, input.video?.codec == destination.mediaCodec, edit.size == input.displaySize,
                edit.aspect == nil,
                input.transform == .identity || destination.container.fileType != nil
            else { return nil }
            if input.video?.hasAlpha == true {
                let preservesAlpha =
                    (destination.container == .mov && destination.encoding.codec == .hevc)
                    || (destination.container == .webm && destination.encoding.codec == .vp9)
                guard preservesAlpha else { return nil }
            }
            guard try await preservesProfile() else { return nil }
            if destination.container.fileType != nil, case .asset(_, let track?, _) = input.backend,
                try await copiedVideoFillsTarget(track, target: target)
            {
                return nil
            }
            if input.audio == nil || input.audio?.codec == destination.audioCodec {
                let plan = TranscodePlan(
                    container: destination.container, video: .copy, audio: input.audio == nil ? nil : .copy)
                do {
                    if let output = try await accepted(plan) { return output }
                } catch let error as EngineError where cannotCopyAudio(error, audio: plan.audio, input: input) {
                    try await replanAudio(compression)
                }
            }
            if input.audio != nil {
                for kilobits in audioKilobits {
                    if oversizedVideo { break }
                    let plan = TranscodePlan(
                        container: destination.container, video: .copy,
                        audio: .encode(destination.audioCodec, kilobits: kilobits))
                    if let output = try await accepted(plan) { return output }
                }
            }
            return nil
        }

        private func preservesProfile() async throws -> Bool {
            if destination.mediaCodec == .h264 {
                return input.video?.codecPrivate?.dropFirst().first == h264HighProfile
            }
            if destination.mediaCodec != .hevc { return true }
            if case .asset(_, let video?, _) = input.backend {
                let format = try await video.load(.formatDescriptions).first
                return format.map(CMFormatDescriptionGetMediaSubType) == kCMVideoCodecType_HEVC
            }
            return true
        }

        private mutating func replanAudio(_ compression: VideoCompression) async throws {
            try Task.checkCancellation()
            destination = try await VideoCompressor.destination(compression, input: input, allowAudioCopy: false)
        }

        mutating func encode(_ compression: VideoCompression) async throws -> URL {
            var encoding = destination.encoding
            var edit = destination.edit
            while true {
                while belowPixelBudget(encoding), reduce(&encoding, edit: &edit, compression: compression) {}
                do {
                    if let output = try await encodeAndCorrect(encoding, edit: edit) {
                        return output
                    }
                } catch let error as EngineError where cannotCopyAudio(error, audio: destination.audio, input: input) {
                    try await replanAudio(compression)
                    encoding = destination.encoding
                    edit = destination.edit
                    continue
                }
                // Grain floors encoders; misses step down too.
                guard reduce(&encoding, edit: &edit, compression: compression) else {
                    throw EngineError.targetUnreachable(smallestBytes: smallest)
                }
            }
        }

        private mutating func encodeAndCorrect(_ encoding: VideoEncoding, edit: FrameEdit)
            async throws -> URL?
        {
            let result = try await bestFit(
                target: target, bitrate: encoding.bitrate ?? 1, audioBitrate: destination.audioBitrate
            ) { rate in
                var candidate = encoding
                candidate.bitrate = rate
                let plan = TranscodePlan(
                    container: destination.container, video: .encode(candidate, edit), audio: destination.audio)
                return try await attempt(
                    input, originalURL: originalURL, plan: plan, carryPlan: carryPlan, name: name, context: context)
            }
            smallest = min(smallest, result.smallest)
            return result.url
        }

        private mutating func accepted(_ plan: TranscodePlan) async throws -> URL? {
            let output = try await attempt(
                input, originalURL: originalURL, plan: plan, carryPlan: carryPlan, name: name, context: context)
            smallest = min(smallest, output.bytes)
            if output.bytes <= target { return output.url }
            if case .copy = plan.video, input.audio != nil, destination.container.fileType != nil,
                let video = try? await UntrustedMediaAsset.make(output.url).loadTracks(withMediaType: .video).first,
                let bytes = try? await video.load(.totalSampleDataLength)
            {
                // Audio changes cannot shrink copied video.
                oversizedVideo = bytes >= target
            }
            try FileManager.default.removeItem(at: output.url)
            return nil
        }
    }

    static func bestFit(
        target: Int64, bitrate: Int, audioBitrate: Double, encode: (Int) async throws -> (url: URL, bytes: Int64)
    ) async throws -> (url: URL?, smallest: Int64) {
        let aim = Double(target) * correctionAim
        var rate = bitrate
        var firstBytes: Int64 = 0
        var smallest = Int64.max
        var best: (url: URL, bytes: Int64)?
        for pass in 0..<3 {
            try Task.checkCancellation()
            let output: (url: URL, bytes: Int64)
            do {
                output = try await encode(rate)
            } catch  where best != nil && EngineError.isOutOfSpace(error) {
                break
            }
            smallest = min(smallest, output.bytes)
            if output.bytes <= target, output.bytes > (best?.bytes ?? 0) {
                if let best { try FileManager.default.removeItem(at: best.url) }
                best = output
                if Double(output.bytes) >= Double(target) * minimumTargetShare { break }
            } else {
                try FileManager.default.removeItem(at: output.url)
            }
            if pass == 0 {
                firstBytes = output.bytes
                let corrected = (Double(rate) + audioBitrate) * (aim / Double(firstBytes)) - audioBitrate
                rate = max(1, Int(min(Double(Int.max / 2), max(0, corrected))))
                if rate == bitrate { break }
            } else {
                // Extrapolate at most one measured step.
                guard pass == 1, best != nil, (rate > bitrate) == (output.bytes > firstBytes),
                    output.bytes != firstBytes
                else { break }
                let fraction = (aim - Double(firstBytes)) / Double(output.bytes - firstBytes)
                guard (0...2).contains(fraction),
                    let next = Int(exactly: (Double(bitrate) + fraction * Double(rate - bitrate)).rounded()),
                    next > 0, next != rate, next != bitrate
                else { break }
                rate = next
            }
        }
        try Task.checkCancellation()
        return (best?.url, smallest)
    }

    static func copiedVideoFillsTarget(_ track: AVAssetTrack, target: Int64) async throws -> Bool {
        guard let bytes = try? await track.load(.totalSampleDataLength), bytes >= target,
            let segments = try? await track.load(.segments), segments.count == 1,
            let mapping = segments.first?.timeMapping, mapping.source.start == .zero,
            mapping.source == mapping.target, mapping.source.duration.isNumeric,
            let formats = try? await track.load(.formatDescriptions), formats.count == 1, let format = formats.first,
            (try? DolbyVisionConfiguration.isProfile84(format)) == false,
            let configuration = VideoFormat.decoderConfiguration(of: format)
        else { return false }
        let lengthField: Int
        switch CMFormatDescriptionGetMediaSubType(format) {
        case kCMVideoCodecType_H264: lengthField = 4
        case kCMVideoCodecType_HEVC: lengthField = 21
        default: return false
        }
        guard configuration.count > lengthField, configuration[lengthField] & 3 == 3,
            let cursor = track.makeSampleCursorAtFirstSampleInDecodeOrder(),
            cursor.currentSampleSyncInfo.sampleIsFullSync.boolValue, cursor.presentationTimeStamp == .zero
        else { return false }
        // Track totals can include hidden samples.
        var remaining = target
        repeat {
            try Task.checkCancellation()
            let time = cursor.presentationTimeStamp
            let duration = cursor.currentSampleDuration
            let storage = cursor.currentSampleStorageRange
            guard time.isNumeric, time >= .zero, duration.isNumeric, duration > .zero,
                time + duration <= mapping.source.end, storage.offset >= 0, storage.length > 0
            else { return false }
            if storage.length >= remaining { return true }
            remaining -= storage.length
        } while cursor.stepInDecodeOrder(byCount: 1) == 1
        return false
    }

    private static func cannotCopyAudio(_ error: EngineError, audio: TranscodePlan.Audio?, input: MediaInput) -> Bool {
        guard case .copy = audio, let codec = input.audio?.codec else { return false }
        return error == .audioCopyTimingUnsupported || error == .unsupportedCodec(codec.displayName)
    }

    private static func soundtrack(
        _ input: MediaInput, codec: MediaCodec, limit: Double?, allowCopy: Bool
    ) async throws -> (TranscodePlan.Audio?, Double) {
        guard let track = input.audio else { return (nil, 0) }
        let seconds = Double(input.duration) / Double(Nanoseconds.perSecond)
        if allowCopy, !input.isFallback, track.codec == codec {
            guard let limit else { return (.copy, 0) }
            if case .asset(_, _, let audio?) = input.backend,
                let bytes = try? await audio.load(.totalSampleDataLength), bytes > 0
            {
                let measured = Double(bytes) * 8 / seconds
                if measured <= limit { return (.copy, measured) }
            }
        }
        return encodedSoundtrack(codec: codec, limit: limit)
    }

    private static func encodedSoundtrack(codec: MediaCodec, limit: Double?) -> (TranscodePlan.Audio, Double) {
        let rates = [256, 192, 160, 128, 96, 64]
        let maximum = min(codec == .opus ? 192_000 : 256_000, limit ?? .infinity)
        let rate = rates.first { Double($0 * 1_000) <= maximum } ?? 64
        return (.encode(codec, kilobits: rate), Double(rate * 1_000))
    }

    private static func destination(
        _ compression: VideoCompression, input: MediaInput, allowAudioCopy: Bool = true
    ) async throws -> Destination {
        var limits = MediaLimits()
        var platformOutput:
            (
                container: OutputContainer, video: VideoEncoding.Codec, mediaCodec: MediaCodec, audio: MediaCodec
            )? = nil
        let target: Int64?
        let quality: Double
        switch compression.goal {
        case .bytes(let bytes):
            target = bytes
            quality = defaultQuality
        case .quality(let requested):
            guard requested.isFinite, (0...1).contains(requested) else {
                throw EngineError.invalidInput(.malformed("quality must be between zero and one"))
            }
            target = nil
            quality = requested
        case .platform(let preset):
            guard let video = preset.video else {
                throw EngineError.invalidInput(.malformed("preset has no video limits"))
            }
            limits = video
            platformOutput = video.videoOutput(source: input.originalContainer)
            guard platformOutput != nil else { throw EngineError.invalidInput(.unsupportedVideoPreset) }
            target = video.targetBytes
            quality = video.quality.map { Double($0) / 100 } ?? defaultQuality
        }
        let alpha = input.video?.hasAlpha == true
        let usesVP9Alpha = alpha && input.video?.codec == .vp9 && input.container.fileType == nil
        let genericContainer: OutputContainer =
            alpha ? (usesVP9Alpha ? .webm : .mov) : (input.container.holds(.hevc) ? input.container : .mp4)
        let container = platformOutput?.container ?? genericContainer
        let codec = platformOutput?.video ?? (usesVP9Alpha ? .vp9 : .hevc)
        let audioCodec = platformOutput?.audio ?? (usesVP9Alpha ? .opus : .aac)
        let edit = try geometry(input, limits: limits)
        let size = edit.size ?? input.displaySize.evened()
        var encoding = VideoEncoding(
            codec: codec, width: size.width, height: size.height, frameDuration: input.frameDuration, bitrate: nil)
        encoding.quality = quality
        let seconds = Double(input.duration) / Double(Nanoseconds.perSecond)
        let budget = target.map { Double($0) * 8 / seconds * (1 - containerShare) }
        let limit = budget.map { audioBudget($0, encoding: encoding, compression: compression) }
        let (audio, audioBitrate) = try await soundtrack(
            input, codec: audioCodec, limit: limit, allowCopy: allowAudioCopy)
        if let budget {
            encoding.bitrate = max(1, Int(min(Double(Int.max / 2), max(0, budget - audioBitrate))))
        }
        return Destination(
            container: container, mediaCodec: platformOutput?.mediaCodec ?? (usesVP9Alpha ? .vp9 : .hevc),
            audioCodec: audioCodec, limits: limits, target: target, edit: edit, encoding: encoding,
            audio: audio, audioBitrate: audioBitrate)
    }

    private static func geometry(_ input: MediaInput, limits: MediaLimits) throws -> FrameEdit {
        guard limits.maxWidth.map({ $0 > 0 }) ?? true,
            limits.maxHeight.map({ $0 > 0 }) ?? true,
            limits.aspect.map(\.isValid) ?? true
        else { throw EngineError.invalidInput(.invalidNumericParameter) }
        var edit = FrameEdit(displayOrientation: try input.displayOrientation, aspect: limits.aspect)
        let natural = try FrameProcessor.outputSize(
            source: input.codedSize, edit: edit, display: input.video?.displayGeometry)
        let scale = min(
            1, Double(limits.maxWidth ?? natural.width) / Double(natural.width),
            Double(limits.maxHeight ?? natural.height) / Double(natural.height))
        guard let width = Int(exactly: (Double(natural.width) * scale).rounded(.towardZero)),
            let height = Int(exactly: (Double(natural.height) * scale).rounded(.towardZero))
        else { throw EngineError.invalidInput(.invalidNumericParameter) }
        edit.size = PixelSize(width: width, height: height).evened()
        if let aspect = edit.aspect {
            let sourceRatio = Double(input.displaySize.width) / Double(input.displaySize.height)
            if (aspect.min.value...aspect.max.value).contains(sourceRatio) { edit.aspect = nil }
        }
        return edit
    }

    private static func minimumVideoRate(_ encoding: VideoEncoding) -> Double {
        let framesPerSecond = Double(Nanoseconds.perSecond) / Double(encoding.frameDuration)
        let pixelsPerSecond = Double(encoding.width) * Double(encoding.height) * framesPerSecond
        return ceil(pixelsPerSecond * minimumBitsPerPixelFrame)
    }

    private static func belowPixelBudget(_ encoding: VideoEncoding) -> Bool {
        Double(encoding.bitrate ?? 0) < minimumVideoRate(encoding)
    }

    static func audioBudget(_ total: Double, encoding: VideoEncoding, compression: VideoCompression) -> Double {
        // Better audio must not force downscaling.
        var candidate = encoding
        var edit = FrameEdit()
        let minimum = 64_000.0
        while total - minimumVideoRate(candidate) < minimum,
            reduce(&candidate, edit: &edit, compression: compression)
        {}
        return max(minimum, min(total * maximumAudioShare, total - minimumVideoRate(candidate)))
    }

    private static func reduce(_ encoding: inout VideoEncoding, edit: inout FrameEdit, compression: VideoCompression)
        -> Bool
    {
        var changed = false
        let cappedDuration = Nanoseconds.perSecond / Int64(reducedFrameRate)
        if compression.allowsFrameRateReduction, encoding.frameDuration < cappedDuration {
            encoding.frameDuration = cappedDuration
            changed = true
        }
        if compression.allowsDownscale,
            let lines = resolutionSteps.first(where: { $0 < min(encoding.width, encoding.height) })
        {
            let scale = Double(lines) / Double(min(encoding.width, encoding.height))
            let size = PixelSize(
                width: Int(Double(encoding.width) * scale), height: Int(Double(encoding.height) * scale)
            ).evened()
            encoding.width = size.width
            encoding.height = size.height
            edit.size = size
            changed = true
        }
        return changed
    }

    private static func attemptWithAudioFallback(
        _ input: MediaInput, originalURL: URL, plan: TranscodePlan, carryPlan: NativeTimecodePlan, name: String,
        context: ItemContext
    ) async throws -> (url: URL, bytes: Int64) {
        do {
            return try await attempt(
                input, originalURL: originalURL, plan: plan, carryPlan: carryPlan, name: name, context: context)
        } catch let error as EngineError where cannotCopyAudio(error, audio: plan.audio, input: input) {
            guard let codec = input.audio?.codec else { throw error }
            var retry = plan
            retry.audio = encodedSoundtrack(codec: codec, limit: nil).0
            return try await attempt(
                input, originalURL: originalURL, plan: retry, carryPlan: carryPlan, name: name, context: context)
        }
    }

    private static func attempt(
        _ input: MediaInput, originalURL: URL, plan: TranscodePlan, carryPlan: NativeTimecodePlan, name: String,
        context: ItemContext
    )
        async throws -> (url: URL, bytes: Int64)
    {
        try Task.checkCancellation()
        var plan = try await VideoProperties.prepare(plan, input: input, context: context, allowsCodecChange: false)
        plan.carriesTimecode = carryPlan.carriesTimecode
        let output = try context.stagingURL(for: originalURL, name: name)
        do {
            context.phase(.encoding)
            try await carryPlan.write(input, plan: plan, to: output) { context.progress($0) }
            context.phase(.verifying)
            try await VideoProperties.verify(plan, output: output, context: context)
            let attributes = try output.resourceValues(forKeys: [.fileSizeKey])
            guard let bytes = attributes.fileSize, bytes > 0 else {
                throw EngineError.encodeFailed("empty compression output")
            }
            return (output, Int64(bytes))
        } catch {
            context.staging.remove(output.deletingLastPathComponent())
            throw error
        }
    }

    static func preservesTiming(_ compression: VideoCompression) -> Bool {
        guard compression.allowsFrameRateReduction else { return true }
        switch compression.goal {
        case .quality: return true
        case .bytes: return false
        case .platform(let preset): return preset.video?.targetBytes == nil
        }
    }

    private static func finish(
        _ output: URL, originalURL: URL, carryPlan: NativeTimecodePlan,
        context: ItemContext, name: String
    ) async throws -> ItemResult {
        context.phase(.verifying)
        try await carryPlan.verify(original: originalURL, output: output)
        return .replace(original: originalURL, output: StagedFile(url: output, name: name, check: .media))
    }
}
