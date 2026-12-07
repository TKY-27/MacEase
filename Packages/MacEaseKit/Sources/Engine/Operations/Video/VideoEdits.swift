import CoreGraphics
import Formats
import Foundation

/// Operations that rewrite the clip in place.
enum VideoEdits {
    private static let defaultQuality = 0.75

    static func run(
        _ operation: VideoOperation, url: URL, context: ItemContext, omissions: [URL: StreamOmission] = [:]
    ) async throws -> ItemResult {
        if case .edit(let edit) = operation {
            try edit.sourceStamp?.validate(url)
            try edit.music?.validateSource()
        }
        if case .edit(let edit) = operation, let sources = edit.sources, sources.count > 1 {
            return try await joined(edit, sources: sources, url: url, context: context, omissions: omissions)
        }
        context.phase(.decoding)
        let input = try await MediaInput.openWithFallback(url, context: context)
        if input.hasMultipleTracks { throw EngineError.invalidInput(.multipleTracks) }
        _ = try VideoDisplayOrientation(input.transform)
        guard let source = input.video else { throw EngineError.invalidInput(.malformed("no video track")) }
        var plan: TranscodePlan
        do {
            plan = try self.plan(
                operation, input: input, source: source, settings: context.settings.video,
                audioSettings: context.settings.audio)
        } catch let skip as SkipError {
            return .skipped(skip.reason)
        }
        let carryPlan = try await NativeTimecodePlan.make(
            for: input, destination: plan.container, preservesTiming: preservesTiming(operation: operation),
            omitting: context.omittedStreams)
        try carryPlan.requireConsent(omitting: context.omittedStreams, context: context)
        plan = try await VideoProperties.prepare(
            plan, input: input, context: context, warnsVariableFrameRate: !requestsFrameRateChange(operation))
        let name = url.deletingPathExtension().lastPathComponent + "." + plan.container.fileExtension
        if plan.masksContent { context.requirePrivateStaging() }
        let output = try context.stagingURL(for: url, name: name)
        context.phase(.encoding)
        plan.carriesTimecode = carryPlan.carriesTimecode
        try await carryPlan.write(input, plan: plan, to: output) { context.progress($0) }
        context.phase(.verifying)
        try await carryPlan.verify(original: url, output: output)
        try await VideoProperties.verify(plan, output: output, context: context)
        if case .edit(let edit) = operation {
            try edit.sourceStamp?.validate(url)
            try edit.music?.validateSource()
        }
        let saved: ItemResult
        if plan.derived {
            let outputName = url.deletingPathExtension().lastPathComponent + "_edited." + plan.container.fileExtension
            saved = .derived(
                nextTo: url,
                outputs: [
                    StagedFile(
                        url: output, name: outputName,
                        check: plan.toneMapToSDR ? .sdrVideo : .media)
                ])
        } else {
            saved = .replace(original: url, output: StagedFile(url: output, name: name, check: .media))
        }
        return plan.masksContent ? saved.hidingSourceContent : saved
    }

    static func plan(
        _ operation: VideoOperation, input: MediaInput, source: MediaTrack, settings: VideoSettings,
        audioSettings: AudioSettings = AudioSettings()
    ) throws -> TranscodePlan {
        _ = try input.displayOrientation
        let container = input.container
        switch operation {
        case .speed(let speed):
            return try edited(
                VideoEdit(speed: speed), input: input, source: source, settings: settings, audioSettings: audioSettings)
        case .edit(let edit):
            return try edited(edit, input: input, source: source, settings: settings, audioSettings: audioSettings)
        case .removeAudio:
            guard input.audio != nil else { throw SkipError(.nothingToRemove) }
            if input.isFallback {
                var plan = try reencoded(
                    input, source: source, edit: baked(input), settings: settings, audioSettings: audioSettings)
                plan.audio = nil
                return plan
            }
            return TranscodePlan(container: container, video: .copy, audio: nil)
        case .convert(let target):
            guard target != input.originalContainer else { throw SkipError(.alreadyDone) }
            return try conversion(
                to: target, input: input, source: source, settings: settings, audioSettings: audioSettings)
        case .trim(let start, let end, let mode):
            let range = try Nanoseconds.from(seconds: start)..<(try Nanoseconds.from(seconds: end))
            guard !range.isEmpty, range.lowerBound < input.duration else {
                throw EngineError.invalidInput(.malformed("empty trim range"))
            }
            let video: TranscodePlan.Video =
                !input.isFallback && mode == .keyframe
                ? .copy : .encode(try alphaEncoding(input, source: source, settings: settings), try baked(input))
            let audio: TranscodePlan.Audio? =
                input.audio == nil
                ? nil : (input.isFallback ? encodedAudio(for: container, settings: audioSettings) : .copy)
            var plan = TranscodePlan(container: container, video: video, audio: audio)
            plan.range = range
            plan.startsAtKeyframe = !input.isFallback && mode == .keyframe
            return plan
        case .rotate(let degrees, let fill):
            guard degrees.isFinite else { throw EngineError.invalidInput(.invalidNumericParameter) }
            if !input.isFallback, degrees.truncatingRemainder(dividingBy: 90) == 0,
                container == .mp4 || container == .mov
            {
                var plan = TranscodePlan(container: container, video: .copy, audio: .copy)
                plan.transform = rotated(input.transform, by: degrees, source: source)
                return plan
            }
            var edit = try baked(input)
            edit.rotation += degrees
            edit.fill = fill
            return try reencoded(input, source: source, edit: edit, settings: settings, audioSettings: audioSettings)
        case .flip(let horizontally):
            var edit = try baked(input)
            edit.flipsHorizontally = horizontally
            edit.flipsVertically = !horizontally
            return try reencoded(input, source: source, edit: edit, settings: settings, audioSettings: audioSettings)
        case .frameRate(let framesPerSecond):
            guard framesPerSecond > 0, framesPerSecond <= Int(Nanoseconds.perSecond) else {
                throw EngineError.invalidInput(.invalidNumericParameter)
            }
            var plan = try reencoded(
                input, source: source, edit: baked(input), settings: settings, audioSettings: audioSettings)
            if case .encode(var encoding, let edit) = plan.video {
                encoding.frameDuration = Nanoseconds.perSecond / Int64(framesPerSecond)
                plan.video = .encode(encoding, edit)
            }
            return plan
        case .resize(let resize):
            var edit = try baked(input)
            edit.size = try resized(input.displaySize, resize)
            return try reencoded(input, source: source, edit: edit, settings: settings, audioSettings: audioSettings)
        case .still, .frames, .gif, .apng, .webP, .gifX, .extractAudio, .extractOriginalAudio, .compress, .subtitles,
            .background, .hdrToSDR:
            throw EngineError.unexpected("not an in-place edit")
        }
    }

    private static func joined(
        _ edit: VideoEdit, sources: [VideoEditSource], url: URL, context: ItemContext, omissions: [URL: StreamOmission]
    ) async throws -> ItemResult {
        try edit.geometry.validate()
        context.phase(.decoding)
        let resolved = try await edit.openedSources(
            primaryURL: url, omittedStreams: context.omittedStreams, omissions: omissions, context: context)
        let inputs = resolved.inputs
        guard let first = inputs.first, let video = first.video else {
            throw EngineError.invalidInput(.emptyInput)
        }
        let timeline = try VideoTimeline(edit: resolved.edit, sourceDuration: sources[0].duration)
        var frame = FrameEdit(displayOrientation: try first.displayOrientation)
        frame.fitCanvas = first.displaySize
        frame.editorGeometry = edit.geometry
        frame.hasOverlays = !timeline.overlays.isEmpty
        let natural = edit.geometry.outputSize(CGSize(width: first.displaySize.width, height: first.displaySize.height))
        let size =
            try edit.resize?.outputSize(PixelSize(width: Int(natural.width), height: Int(natural.height)))
            ?? PixelSize(width: Int(natural.width), height: Int(natural.height)).evened()
        frame.size = size
        frame.flattensAlpha = true
        frame.fill = context.settings.video.rotationFill
        var encoding = encoding(first, source: video, settings: context.settings.video)
        encoding.codec = .h264
        encoding.width = size.width
        encoding.height = size.height
        var plan = TranscodePlan(container: .mp4, video: .encode(encoding, frame), audio: nil)
        plan.derived = true
        plan.timeline = timeline
        plan.sourceInputs = inputs
        let hasVideoAudio =
            inputs.contains(where: { $0.audio != nil }) && timeline.segments.contains(where: { $0.volume > 0 })
        if hasVideoAudio || timeline.music != nil {
            plan.audio = .encode(.aac, kilobits: context.settings.audio.aacBitrate)
        }
        var metadataPlans: [TranscodePlan] = []
        for input in inputs {
            if try await VideoProperties.toneMapsExport(input, context: context) { plan.toneMapToSDR = true }
            if input.video?.hasAlpha == true, !context.warnings.contains(.videoTransparencyFlattened) {
                context.warn(.videoTransparencyFlattened)
            }
            if input.fallbackOrigin?.hasVariableFrameTiming == true,
                !context.warnings.contains(.videoVariableFrameRateConverted)
            {
                context.warn(.videoVariableFrameRateConverted)
            }
            metadataPlans.append(try await VideoProperties.prepareMetadata(plan, input: input, context: context))
        }
        let name = url.deletingPathExtension().lastPathComponent + "_edited.mp4"
        if plan.masksContent { context.requirePrivateStaging() }
        let output = try context.stagingURL(for: url, name: name)
        context.phase(.encoding)
        try await Transcoder.run(first, plan: plan, to: output) { context.progress($0) }
        context.phase(.verifying)
        for metadataPlan in metadataPlans {
            try await VideoProperties.verify(metadataPlan, output: output, context: context)
        }
        var stamps: [URL: FileStamp] = [:]
        for source in sources {
            try source.stamp.validate(source.url)
            stamps[source.url] = source.stamp.fileStamp
        }
        try edit.music?.validateSource()
        let saved = ItemResult.groupedDerived(
            destination: url.deletingLastPathComponent().appending(path: name), sources: stamps,
            output: StagedFile(url: output, name: name, check: plan.toneMapToSDR ? .sdrVideo : .media))
        return plan.masksContent ? saved.hidingSourceContent : saved
    }

    private static func requestsFrameRateChange(_ operation: VideoOperation) -> Bool {
        if case .frameRate = operation { true } else { false }
    }

    private static func preservesTiming(operation: VideoOperation) -> Bool {
        switch operation {
        case .removeAudio, .convert, .rotate, .flip, .resize:
            true
        case .trim, .speed, .frameRate, .edit:
            false
        default:
            false
        }
    }

    private static func baked(_ input: MediaInput) throws -> FrameEdit {
        FrameEdit(displayOrientation: try input.displayOrientation)
    }

    private static func reencoded(
        _ input: MediaInput, source: MediaTrack, edit: FrameEdit, settings: VideoSettings,
        audioSettings: AudioSettings = AudioSettings()
    ) throws -> TranscodePlan {
        var edit = edit
        var encoding = try alphaEncoding(input, source: source, settings: settings)
        applyOddDimensionPolicy(for: input.container, input: input, encoding: &encoding, edit: &edit)
        let size = try FrameProcessor.outputSize(source: input.codedSize, edit: edit, display: source.displayGeometry)
        encoding.width = size.width
        encoding.height = size.height
        let audio: TranscodePlan.Audio? =
            input.audio == nil
            ? nil : (input.isFallback ? encodedAudio(for: input.container, settings: audioSettings) : .copy)
        return TranscodePlan(container: input.container, video: .encode(encoding, edit), audio: audio)
    }

    private static func applyOddDimensionPolicy(
        for container: OutputContainer, input: MediaInput, encoding: inout VideoEncoding, edit: inout FrameEdit
    ) {
        guard edit.size == nil, edit.editorGeometry == nil, input.displaySize != input.displaySize.evened() else {
            return
        }
        switch container {
        case .mov:
            encoding.codec = .prores4444
            edit.preservesOddDimensions = true
        case .webm, .avi:
            edit.preservesOddDimensions = true
        case .mp4, .m4v, .mkv, .flv:
            break
        }
    }

    private static func encodedAudio(for container: OutputContainer, settings: AudioSettings) -> TranscodePlan.Audio {
        switch container {
        case .webm: .encode(.opus, kilobits: settings.opusBitrate)
        case .avi: .encode(.pcm(bits: 16, float: false, bigEndian: false), kilobits: 0)
        default: .encode(.aac, kilobits: settings.aacBitrate)
        }
    }

    static func encoding(_ input: MediaInput, source: MediaTrack, settings: VideoSettings) -> VideoEncoding {
        let sourceCodec = input.isFallback ? MediaCodec.unsupported("fallback") : source.codec
        let codec = codec(for: input.container, source: sourceCodec, settings: settings)
        let size = input.displaySize.evened()
        var encoding = VideoEncoding(
            codec: codec, width: size.width, height: size.height, frameDuration: input.frameDuration, bitrate: nil)
        encoding.quality = defaultQuality
        return encoding
    }

    private static func alphaEncoding(
        _ input: MediaInput, source: MediaTrack, settings: VideoSettings, container: OutputContainer? = nil
    )
        throws -> VideoEncoding
    {
        var selected = encoding(input, source: source, settings: settings)
        guard source.hasAlpha else { return selected }
        if source.codec != .vp9 {
            guard case .asset = input.backend else { throw EngineError.videoAlphaUnsupported }
        }
        switch container ?? input.container {
        case .mov: selected.codec = source.codec == .prores ? .prores4444 : .hevc
        case .webm: selected.codec = .vp9
        case .mp4, .m4v, .mkv, .avi, .flv: return selected
        }
        selected.alpha = true
        return selected
    }

    static func codec(for container: OutputContainer, source: MediaCodec, settings: VideoSettings)
        -> VideoEncoding.Codec
    {
        switch container {
        case .webm: .vp9
        case .avi: .mjpeg
        case .flv: .h264
        case .mp4, .mov, .m4v, .mkv:
            switch source {
            case .h264: .h264
            case .hevc: .hevc
            default: settings.codec == .hevc ? .hevc : .h264
            }
        }
    }

    private static func conversion(
        to target: OutputContainer, input: MediaInput, source: MediaTrack, settings: VideoSettings,
        audioSettings: AudioSettings
    ) throws -> TranscodePlan {
        let audioFits =
            !input.isFallback
            && (input.audio.map { track in
                target.holds(track.codec)
                    && (target != .avi || track.codec == .pcm(bits: 16, float: false, bigEndian: false))
            } ?? true)
        let videoFits =
            !input.isFallback && target.holds(source.codec) && (input.transform == .identity || target.fileType != nil)
        let hasAssetFormat = if case .asset = input.backend { true } else { false }
        let alphaCopyFits =
            !source.hasAlpha
            || (target == .mov && hasAssetFormat && (source.codec == .hevc || source.codec == .prores))
            || ((target == .webm || target == .mkv) && source.codec == .vp9)
        let audio: TranscodePlan.Audio? = input.audio.map { _ in
            // AVI requires sample-accurate PCM timing.
            if audioFits, target != .avi { return .copy }
            return encodedAudio(for: target, settings: audioSettings)
        }
        if videoFits && alphaCopyFits {
            return TranscodePlan(container: target, video: .copy, audio: audio)
        }
        var encoding = try alphaEncoding(input, source: source, settings: settings, container: target)
        if !encoding.alpha {
            let sourceCodec = input.isFallback ? MediaCodec.unsupported("fallback") : source.codec
            encoding.codec = target == .mkv ? .h264 : codec(for: target, source: sourceCodec, settings: settings)
        }
        var edit = try baked(input)
        applyOddDimensionPolicy(for: target, input: input, encoding: &encoding, edit: &edit)
        let size = try FrameProcessor.outputSize(source: input.codedSize, edit: edit, display: source.displayGeometry)
        encoding.width = size.width
        encoding.height = size.height
        return TranscodePlan(container: target, video: .encode(encoding, edit), audio: audio)
    }

    private static func resized(_ display: PixelSize, _ resize: VideoResize) throws -> PixelSize {
        let result = try resize.outputSize(display)
        guard result != display else { throw SkipError(.noUpscale) }
        return result
    }

    private static func edited(
        _ edit: VideoEdit, input: MediaInput, source: MediaTrack, settings: VideoSettings,
        audioSettings: AudioSettings
    ) throws -> TranscodePlan {
        try edit.geometry.validate()
        if edit.segments != nil || edit.music != nil {
            return try segmented(edit, input: input, source: source, settings: settings, audioSettings: audioSettings)
        }
        guard edit.overlays.isEmpty else { throw EngineError.invalidInput(.invalidNumericParameter) }
        try edit.adjustments.validate()
        guard edit.volume.isFinite, (0...1).contains(edit.volume) else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
        guard edit.start.isFinite, edit.start >= 0,
            edit.end.map({ $0.isFinite && $0 > edit.start }) ?? true
        else { throw EngineError.invalidInput(.invalidNumericParameter) }
        let start = try Nanoseconds.from(seconds: edit.start)
        let end = try edit.end.map(Nanoseconds.from(seconds:)) ?? input.duration
        guard start < end, end <= input.duration else {
            throw EngineError.invalidInput(.malformed("empty or out-of-bounds edit range"))
        }
        _ = try VideoTiming(start: start, speed: edit.speed)
        let cropped = edit.geometry.outputSize(CGSize(width: input.displaySize.width, height: input.displaySize.height))
        let natural = PixelSize(width: Int(cropped.width), height: Int(cropped.height))
        let size = try edit.resize?.outputSize(natural)
        let changesSize = size.map { $0 != natural } ?? false
        let changesAudio = edit.volume != 1 && input.audio != nil
        let changesRange = start != 0 || end != input.duration
        guard edit.speed != 1 || changesSize || changesRange || edit.changesAppearance || changesAudio else {
            throw SkipError(.alreadyDone)
        }
        if edit.speed == 1, !changesSize, !edit.changesAppearance, !changesAudio {
            return try plan(
                .trim(start: edit.start, end: Double(end) / Double(Nanoseconds.perSecond), mode: edit.trimMode),
                input: input, source: source, settings: settings, audioSettings: audioSettings)
        }
        var frameEdit = try baked(input)
        if !edit.geometry.isIdentity { frameEdit.editorGeometry = edit.geometry }
        if !edit.adjustments.isIdentity { frameEdit.adjustments = edit.adjustments }
        if changesSize { frameEdit.size = size }
        var plan = try reencoded(
            input, source: source, edit: frameEdit, settings: settings, audioSettings: audioSettings)
        plan.range = start..<end
        plan.startsAtKeyframe = false
        plan.playbackSpeed = edit.speed
        plan.volume = edit.volume
        if edit.volume == 0 {
            plan.audio = nil
        } else if edit.speed != 1 || changesAudio, input.audio != nil {
            switch input.container {
            case .webm, .mkv: plan.audio = .encode(.opus, kilobits: audioSettings.opusBitrate)
            case .avi, .flv: plan.audio = .encode(.pcm(bits: 16, float: false, bigEndian: false), kilobits: 0)
            default: plan.audio = .encode(.aac, kilobits: audioSettings.aacBitrate)
            }
        }
        return plan
    }

    private static func segmented(
        _ edit: VideoEdit, input: MediaInput, source: MediaTrack, settings: VideoSettings,
        audioSettings: AudioSettings
    ) throws -> TranscodePlan {
        let timeline = try VideoTimeline(
            edit: edit, sourceDuration: Double(input.duration) / Double(Nanoseconds.perSecond))
        let cropped = edit.geometry.outputSize(CGSize(width: input.displaySize.width, height: input.displaySize.height))
        let natural = PixelSize(width: Int(cropped.width), height: Int(cropped.height))
        let size = try edit.resize?.outputSize(natural)
        let changesSize = size.map { $0 != natural } ?? false
        var frameEdit = try baked(input)
        if !edit.geometry.isIdentity { frameEdit.editorGeometry = edit.geometry }
        if changesSize { frameEdit.size = size }
        frameEdit.hasOverlays = !timeline.overlays.isEmpty
        var plan = try reencoded(
            input, source: source, edit: frameEdit, settings: settings, audioSettings: audioSettings)
        plan.timeline = timeline
        plan.startsAtKeyframe = false
        let hasVideoAudio = input.audio != nil && timeline.segments.contains { $0.volume > 0 }
        if !hasVideoAudio && timeline.music == nil {
            plan.audio = nil
        } else {
            switch input.container {
            case .webm, .mkv: plan.audio = .encode(.opus, kilobits: audioSettings.opusBitrate)
            case .avi, .flv: plan.audio = .encode(.pcm(bits: 16, float: false, bigEndian: false), kilobits: 0)
            default: plan.audio = .encode(.aac, kilobits: audioSettings.aacBitrate)
            }
        }
        return plan
    }

    /// Maps coded pixels to the display.
    private static func rotated(_ transform: CGAffineTransform, by degrees: Double, source: MediaTrack)
        -> CGAffineTransform
    {
        guard case .video(let width, let height) = source.kind else { return transform }
        let rotation = transform.concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
        let bounds = CGRect(x: 0, y: 0, width: width, height: height).applying(rotation)
        return rotation.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
    }
}

/// Ends an item as skipped.
struct SkipError: Error {
    let reason: SkipReason

    init(_ reason: SkipReason) {
        self.reason = reason
    }
}
