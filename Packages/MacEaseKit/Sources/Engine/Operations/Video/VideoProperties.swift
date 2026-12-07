import AVFoundation
import Formats
import Foundation

enum VideoProperties {
    private static let aspectRatioTolerance = 1e-6

    struct HDRSource {
        let configuration: VideoHDRConfiguration
        let dolbyVision: Bool
    }

    static func prepare(
        _ plan: TranscodePlan, input: MediaInput, context: ItemContext, allowsCodecChange: Bool = true,
        warnsVariableFrameRate: Bool = true
    ) async throws -> TranscodePlan {
        guard input.video?.hasContainerHDR != true else { throw EngineError.hdrConversionUnsupported }
        var prepared = plan
        let hdr = plan.video == nil ? nil : try await hdrConfiguration(input)
        let adjustsHDR: Bool
        if case .encode(_, let edit) = plan.video {
            adjustsHDR =
                hdr != nil
                && (edit.adjustments?.isIdentity == false
                    || plan.timeline?.segments.contains { !$0.adjustments.isIdentity } == true
                    || plan.timeline?.overlays.isEmpty == false)
        } else {
            adjustsHDR = false
        }
        if adjustsHDR { prepared.derived = true }
        let keepsOriginal = prepared.derived || context.savesNewFile
        if hdr?.dolbyVision == true {
            guard keepsOriginal else { throw EngineError.videoDolbyVisionUnsupported }
            warn(.dolbyVisionRemoved, context: context)
            if case .copy = prepared.video {
                prepared = try await reencoded(prepared, input: input, settings: context.settings.video)
            }
        }
        if case .encode(var encoding, var edit) = prepared.video {
            if input.video?.hasAlpha == true {
                if input.video?.codec != .vp9 {
                    guard case .asset = input.backend else { throw EngineError.videoAlphaUnsupported }
                }
                if prepared.container == .mov, encoding.codec == .hevc || encoding.codec == .prores4444 {
                    encoding.alpha = true
                } else if prepared.container == .webm, encoding.codec == .vp9 {
                    encoding.alpha = true
                } else {
                    guard keepsOriginal else { throw EngineError.videoAlphaUnsupported }
                    edit.flattensAlpha = true
                    edit.fill = context.settings.video.rotationFill
                    warn(.videoTransparencyFlattened, context: context)
                }
            }
            if let hdr {
                if adjustsHDR {
                    try await validateToneMapping(input)
                    prepared.toneMapToSDR = true
                    encoding.hdr = nil
                    warn(.videoToneMappedToSDR, context: context)
                } else if allowsCodecChange, prepared.container.holds(.hevc), !encoding.alpha {
                    encoding.codec = .hevc
                }
                if adjustsHDR {
                    encoding.hdr = nil
                } else if encoding.codec == .hevc, !encoding.alpha, !edit.flattensAlpha, prepared.matte == nil {
                    encoding.hdr = hdr.configuration
                } else {
                    guard keepsOriginal else { throw EngineError.videoHDRUnsupported }
                    try await validateToneMapping(input)
                    prepared.toneMapToSDR = true
                    warn(.videoToneMappedToSDR, context: context)
                }
            }
            edit.preservesAlpha = encoding.alpha
            prepared.video = .encode(encoding, edit)
            if warnsVariableFrameRate, input.fallbackOrigin?.hasVariableFrameTiming == true {
                warn(.videoVariableFrameRateConverted, context: context)
            }
        }
        return try await prepareMetadata(prepared, input: input, context: context)
    }

    static func prepareMetadata(
        _ plan: TranscodePlan, input: MediaInput, context: ItemContext
    ) async throws -> TranscodePlan {
        var prepared = plan
        let metadata = try await VideoMetadata.load(from: input, masked: plan.masksContent)
        if metadata.withheld { warn(.maskedContentDropped, context: context) }
        var losses = metadata.losses(for: prepared.container, includingAudio: prepared.audio != nil)
        let losesDisplay = try await losesDisplayGeometry(plan, input: input)
        let losesOddDimensions: Bool
        if case .encode(let encoding, let edit) = plan.video, edit.size == nil, edit.editorGeometry == nil,
            input.displaySize != input.displaySize.evened(), !edit.preservesOddDimensions,
            encoding.width != input.displaySize.width || encoding.height != input.displaySize.height
        {
            losesOddDimensions = true
        } else {
            losesOddDimensions = false
        }
        if (losesDisplay || losesOddDimensions), !losses.contains(.trackMetadata) {
            losses.append(.trackMetadata)
        }
        if case .copy = plan.video,
            input.video?.displayGeometry != nil || input.video?.hasUnrepresentableDisplayGeometry == true,
            !losesDisplay
        {
            prepared.copiedDisplayTrack = input.video
            if input.video?.hasUnrepresentableDisplayGeometry == true,
                case .asset(_, let track?, _) = input.backend
            {
                prepared.copiedDisplayFormat = try await track.load(.formatDescriptions).first
            }
        }
        if !losses.isEmpty {
            guard prepared.derived || context.savesNewFile else {
                throw EngineError.videoMetadataUnsupported(losses)
            }
            warn(.videoMetadataDropped(losses), context: context)
        }
        prepared.metadata = metadata
        return prepared
    }

    static func verify(_ plan: TranscodePlan, output: URL, context: ItemContext) async throws {
        if case .encode(let encoding, _) = plan.video, let expected = encoding.hdr {
            let written = try await MediaInput.open(output)
            let hdr = try await hdrConfiguration(written)
            guard hdr?.configuration == expected, hdr?.dolbyVision == false else {
                throw EngineError.encodeFailed("HDR output format differs from source")
            }
        }
        guard let metadata = plan.metadata else { return }
        var losses = try await metadata.losses(
            in: output, container: plan.container, includingAudio: plan.audio != nil)
        if let source = plan.copiedDisplayTrack,
            try await !preservesDisplayGeometry(
                source, sourceFormat: plan.copiedDisplayFormat, in: output, container: plan.container),
            !losses.contains(.trackMetadata)
        {
            losses.append(.trackMetadata)
        }
        guard !losses.isEmpty else { return }
        guard plan.derived || context.savesNewFile else {
            throw EngineError.videoMetadataUnsupported(losses)
        }
        warn(.videoMetadataDropped(losses), context: context)
    }

    private static func losesDisplayGeometry(_ plan: TranscodePlan, input: MediaInput) async throws -> Bool {
        guard let source = input.video, let video = plan.video else { return false }
        if source.hasUnrepresentableDisplayGeometry {
            if case .copy = video, plan.container.fileType != nil,
                case .asset(_, let track?, _) = input.backend
            {
                let formats = try await track.load(.formatDescriptions)
                guard let first = formats.first else { return true }
                let dimensions = CMVideoFormatDescriptionGetDimensions(first)
                let aperture = CMVideoFormatDescriptionGetCleanAperture(first, originIsAtTopLeft: true)
                let presentation = CMVideoFormatDescriptionGetPresentationDimensions(
                    first, usePixelAspectRatio: true, useCleanAperture: true)
                return !formats.allSatisfy {
                    CMVideoFormatDescriptionGetDimensions($0).width == dimensions.width
                        && CMVideoFormatDescriptionGetDimensions($0).height == dimensions.height
                        && CMVideoFormatDescriptionGetCleanAperture($0, originIsAtTopLeft: true) == aperture
                        && CMVideoFormatDescriptionGetPresentationDimensions(
                            $0, usePixelAspectRatio: true, useCleanAperture: true) == presentation
                }
            }
            return true
        }
        guard let display = source.displayGeometry else { return false }
        let size = input.codedSize
        switch video {
        case .copy:
            if plan.container == .mkv || plan.container == .webm { return false }
            return plan.container.fileType == nil
                || display.pixelAspectRatio(width: size.width, height: size.height) == nil
        case .encode:
            return display.presentationSize(width: size.width, height: size.height) == nil
        case .toneMapToSDR:
            return true
        }
    }

    private static func preservesDisplayGeometry(
        _ source: MediaTrack, sourceFormat: CMFormatDescription?, in output: URL, container: OutputContainer
    ) async throws -> Bool {
        if container == .mkv || container == .webm {
            let written = try MatroskaDemuxer(url: output).tracks.first(where: \.isVideo)
            return written?.displayGeometry == source.displayGeometry && written?.kind == source.kind
        }
        let expected = try sourceFormat ?? VideoFormat.description(for: source)
        let aperture = CMVideoFormatDescriptionGetCleanAperture(expected, originIsAtTopLeft: true)
        let presentation = CMVideoFormatDescriptionGetPresentationDimensions(
            expected, usePixelAspectRatio: true, useCleanAperture: true)
        guard let track = try await UntrustedMediaAsset.make(output).loadTracks(withMediaType: .video).first else {
            return false
        }
        let formats = try await track.load(.formatDescriptions)
        return !formats.isEmpty
            && formats.allSatisfy { format in
                let written = CMVideoFormatDescriptionGetPresentationDimensions(
                    format, usePixelAspectRatio: true, useCleanAperture: true)
                return CMVideoFormatDescriptionGetCleanAperture(format, originIsAtTopLeft: true) == aperture
                    && abs(written.width / written.height - presentation.width / presentation.height)
                        <= aspectRatioTolerance
            }
    }

    static func hdrConfiguration(_ input: MediaInput) async throws -> HDRSource? {
        guard input.video?.hasContainerHDR != true else { throw EngineError.hdrConversionUnsupported }
        let formats: [CMFormatDescription]
        if case .asset(_, let track?, _) = input.backend {
            formats = try await track.load(.formatDescriptions)
        } else if let track = input.video, [.h264, .hevc, .prores, .av1].contains(track.codec) {
            formats = [try VideoFormat.description(for: track)]
        } else {
            return nil
        }
        let hdr = try hdrConfiguration(formats)
        if hdr == nil, case .asset(_, let track?, _) = input.backend,
            try await track.load(.mediaCharacteristics).contains(.containsHDRVideo)
        {
            throw EngineError.hdrConversionUnsupported
        }
        if input.fallbackOrigin?.hasDolbyVision == true {
            guard let hdr else { throw EngineError.hdrConversionUnsupported }
            return HDRSource(configuration: hdr.configuration, dolbyVision: true)
        }
        return hdr
    }

    static func hdrConfiguration(_ formats: [CMFormatDescription]) throws -> HDRSource? {
        var source: HDRSource?
        var foundSDR = false
        for format in formats {
            guard try VideoSDR.classification(format) != .sdr else {
                foundSDR = true
                continue
            }
            try VideoSDR.validateSourceFormat(format)
            let dolbyVision = try DolbyVisionConfiguration.isProfile84(format)
            guard let hdr = VideoHDRConfiguration(format: format),
                source.map({ $0.configuration == hdr && $0.dolbyVision == dolbyVision }) ?? true,
                !foundSDR
            else { throw EngineError.hdrConversionUnsupported }
            source = HDRSource(configuration: hdr, dolbyVision: dolbyVision)
        }
        guard source == nil || !foundSDR else { throw EngineError.hdrConversionUnsupported }
        return source
    }

    static func toneMapsExport(_ input: MediaInput, context: ItemContext) async throws -> Bool {
        let size = input.codedSize
        if input.video?.hasUnrepresentableDisplayGeometry == true
            || (input.video?.displayGeometry.map {
                $0.presentationSize(width: size.width, height: size.height) == nil
            } ?? false)
        {
            warn(.videoMetadataDropped([.trackMetadata]), context: context)
        }
        guard let hdr = try await hdrConfiguration(input) else { return false }
        try await validateToneMapping(input)
        if hdr.dolbyVision { warn(.dolbyVisionRemoved, context: context) }
        warn(.videoToneMappedToSDR, context: context)
        return true
    }

    private static func validateToneMapping(_ input: MediaInput) async throws {
        guard case .asset(_, let track?, _) = input.backend, input.video?.hasAlpha != true else {
            throw EngineError.hdrConversionUnsupported
        }
        for format in try await track.load(.formatDescriptions) { try VideoSDR.validateSourceFormat(format) }
    }

    private static func reencoded(_ plan: TranscodePlan, input: MediaInput, settings: VideoSettings) async throws
        -> TranscodePlan
    {
        guard let source = input.video else { throw EngineError.hdrConversionUnsupported }
        var prepared = plan
        let edit = FrameEdit(displayOrientation: try VideoDisplayOrientation(plan.transform ?? input.transform))
        let size = try FrameProcessor.outputSize(source: input.codedSize, edit: edit, display: source.displayGeometry)
        var encoding = VideoEdits.encoding(input, source: source, settings: settings)
        encoding.codec = VideoEdits.codec(for: plan.container, source: source.codec, settings: settings)
        encoding.width = size.width
        encoding.height = size.height
        if plan.startsAtKeyframe, let range = plan.range {
            prepared.range = try await Transcoder.keyframe(atOrBefore: range.lowerBound, in: input)..<range.upperBound
        }
        prepared.transform = nil
        prepared.video = .encode(encoding, edit)
        return prepared
    }

    private static func warn(_ warning: ItemWarning, context: ItemContext) {
        if !context.warnings.contains(warning) { context.warn(warning) }
    }
}
