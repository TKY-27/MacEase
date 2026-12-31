import AVFoundation
import CoreMedia
import Formats
import Foundation

struct MediaInput {
    enum Backend {
        case asset(AVURLAsset, video: AVAssetTrack?, audio: AVAssetTrack?)
        case matroska
        case avi
        case flv(FLVDemuxer.Inspection)
    }

    let url: URL
    let backend: Backend
    var video: MediaTrack?
    let audio: MediaTrack?
    let hasMultipleTracks: Bool
    let skippedStreams: Set<SkippedMediaStream>
    let duration: Int64
    var heAudioEnd: CMTime?
    var disabledTrackNumbers: Set<Int> = []
    var fallbackOrigin: FallbackSourceDescription?
    var isFallback: Bool { fallbackOrigin != nil }
    /// MP4 and MOV store rotation separately.
    let transform: CGAffineTransform

    static func open(_ url: URL, forPreview: Bool = false) async throws -> MediaInput {
        switch try ContainerSignature.detect(url) {
        case .isoMedia: return try await openAsset(url)
        case .matroska: return try openContainer(url, backend: .matroska, opened: MatroskaDemuxer(url: url))
        case .avi: return try openContainer(url, backend: .avi, opened: AVIDemuxer(url: url))
        case .flv:
            let opened = try FLVDemuxer(url: url, forPreview: forPreview)
            return try openContainer(url, backend: .flv(opened.inspection), opened: opened)
        }
    }

    static func openWithFallback(
        _ originalURL: URL, context: ItemContext, enforceStreamConsent: Bool = true,
        extractingAudio: (format: AudioFormat, kilobits: Int?)? = nil,
        consentedStreams: Set<UnpreservedStream>? = nil,
        tools: MediaDownloadTools? = nil,
        availableBytes: (@Sendable (URL) throws -> Int64)? = nil,
        noProgressTimeout: Duration = StagedMediaFallback.transcodeNoProgressTimeout,
        probeNoProgressTimeout: Duration = StagedMediaFallback.probeNoProgressTimeout
    ) async throws -> MediaInput {
        let nativeError: EngineError
        do {
            let opened = try await open(originalURL)
            if enforceStreamConsent, opened.hasMultipleTracks {
                throw EngineError.invalidInput(.multipleTracks)
            }
            try await opened.verifyDecodable()
            return opened
        } catch {
            let wrapped = EngineError.wrapping(error, path: originalURL.path)
            guard StagedMediaFallback.acceptsNativeFailure(wrapped) else { throw wrapped }
            nativeError = wrapped
        }
        let staged = try await StagedMediaFallback.prepareVideo(
            originalURL, context: context, enforceStreamConsent: enforceStreamConsent, extractingAudio: extractingAudio,
            consentedStreams: consentedStreams, tools: tools, availableBytes: availableBytes,
            noProgressTimeout: noProgressTimeout, probeNoProgressTimeout: probeNoProgressTimeout,
            nativeError: nativeError)
        var fallback = try await open(staged.stagedURL)
        fallback.fallbackOrigin = staged.origin
        if var video = fallback.video {
            video.hasAlpha = staged.origin.hasAlpha
            fallback.video = video
        }
        return fallback
    }

    private static let decodabilityProbePacketLimit = 32
    private static let audioProbePacketLimit = 8
    private static let totalPacketScanLimit = 256
    /// 300 s lead-in at 100 audio packets/s.
    static let frameRateProbePacketLimit = 30_000

    // Catches partial-open traps before transcoding starts.
    func verifyDecodable() async throws {
        if let video {
            switch backend {
            case .asset(let asset, let videoTrack?, _):
                let reader = try AssetTrackReader(asset: asset, track: videoTrack, number: video.number, mode: .frames)
                _ = try await reader.nextSample()
            default:
                try verifyContainerVideoDecodable(video)
            }
        }
        if let audio {
            switch backend {
            case .asset(let asset, _, let audioTrack?):
                let reader = try AssetTrackReader(asset: asset, track: audioTrack, number: audio.number, mode: .pcm)
                _ = try await reader.nextSample()
            default:
                try verifyContainerAudioDecodable(audio)
            }
        }
    }

    // Synthetic remux-only containers lack full decoder headers.
    private static func classifyProbeError(_ error: any Error, path: String) throws {
        if let format = error as? FormatError {
            switch format {
            case .unsupported(let name):
                throw EngineError.unsupportedCodec(name)
            case .corrupt, .decoderFailure:
                return
            case .nonFiniteAudioSample, .frameMemoryExceeded, .inputTooLarge, .unsupportedArchive, .encoderFailure, .io:
                throw EngineError(format)
            }
        }
        let wrapped = EngineError.wrapping(error, path: path)
        switch wrapped {
        case .unsupportedCodec:
            throw wrapped
        case .decodeFailed:
            return
        default:
            throw wrapped
        }
    }

    private func verifyContainerVideoDecodable(_ video: MediaTrack) throws {
        var decoder: any VideoFrameDecoder
        do {
            decoder = try VideoDecoders.make(for: video)
        } catch {
            try Self.classifyProbeError(error, path: url.path)
            return
        }
        guard var packetDemuxer = try demuxer else { return }
        var fed = 0
        var scanned = 0
        do {
            while fed < Self.decodabilityProbePacketLimit, scanned < Self.totalPacketScanLimit,
                let packet = try packetDemuxer.nextPacket()
            {
                scanned += 1
                guard packet.track == video.number else { continue }
                fed += 1
                if !(try decoder.decode(packet)).isEmpty { return }
            }
            if fed > 0 { _ = try decoder.finish() }
        } catch {
            try Self.classifyProbeError(error, path: url.path)
        }
    }

    private func verifyContainerAudioDecodable(_ audio: MediaTrack) throws {
        let decoder: AudioPacketDecoder
        do {
            decoder = try AudioPacketDecoder(track: audio)
        } catch {
            try Self.classifyProbeError(error, path: url.path)
            return
        }
        guard var packetDemuxer = try demuxer else { return }
        var fed = 0
        var scanned = 0
        do {
            while fed < Self.audioProbePacketLimit, scanned < Self.totalPacketScanLimit,
                let packet = try packetDemuxer.nextPacket()
            {
                scanned += 1
                guard packet.track == audio.number else { continue }
                fed += 1
                if !(try decoder.decode(packet)).isEmpty { return }
            }
        } catch {
            try Self.classifyProbeError(error, path: url.path)
        }
    }

    private static func openContainer(
        _ url: URL, backend: Backend, opened: any MediaDemuxer
    ) throws -> MediaInput {
        var video = opened.tracks.first(where: \.isVideo)
        if let track = video, track.defaultDuration == nil {
            video?.defaultDuration = try measuredFrameDuration(opened, track: track.number)
        }
        var audio = opened.tracks.first { !$0.isVideo }
        let hasMultipleTracks =
            opened.tracks.filter(\.isVideo).count > 1 || opened.tracks.filter { !$0.isVideo }.count > 1
        var skippedStreams = opened.skippedStreams
        if case .matroska = backend, audio?.codec == .vorbis, let codecPrivate = audio?.codecPrivate {
            let cleaned = try VorbisAudioEncoder.omittingComments(from: codecPrivate)
            audio?.codecPrivate = cleaned.codecPrivate
            skippedStreams.formUnion(cleaned.streams)
        }
        for track in opened.tracks where track.number != video?.number && track.number != audio?.number {
            skippedStreams.insert(.track(track.number, kind: track.isVideo ? .video : .audio))
        }
        let duration = try opened.duration ?? Self.scanDuration(opened)
        let matroska = opened as? MatroskaDemuxer
        return MediaInput(
            url: url, backend: backend, video: video, audio: audio, hasMultipleTracks: hasMultipleTracks,
            skippedStreams: skippedStreams, duration: duration,
            disabledTrackNumbers: matroska?.disabledTrackNumbers ?? [],
            transform: .identity)
    }

    /// Median spacing of the first frames.
    private static func measuredFrameDuration(_ demuxer: any MediaDemuxer, track: Int) throws -> Int64? {
        var demuxer = demuxer
        var times: [Int64] = []
        var scanned = 0
        var reachedEnd = false
        while times.count < frameRateProbe, scanned < frameRateProbePacketLimit {
            try Task.checkCancellation()
            guard let packet = try demuxer.nextPacket() else {
                reachedEnd = true
                break
            }
            scanned += 1
            if packet.track == track { times.append(packet.timestamp) }
        }
        if !reachedEnd, times.count < 2 {
            throw EngineError.decodeFailed("video frame rate could not be measured within packet limit")
        }
        times.sort()
        var gaps: [Int64] = []
        for (later, earlier) in zip(times.dropFirst(), times) {
            let (gap, overflow) = later.subtractingReportingOverflow(earlier)
            guard !overflow else { throw EngineError.decodeFailed("video frame spacing out of range") }
            if gap > 0 { gaps.append(gap) }
        }
        gaps.sort()
        return gaps.isEmpty ? nil : gaps[gaps.count / 2]
    }

    /// AVI and FLV may omit the duration.
    private static func scanDuration(_ demuxer: any MediaDemuxer) throws -> Int64 {
        var demuxer = demuxer
        var end: Int64 = 0
        while let packet = try demuxer.nextPacket() {
            try Task.checkCancellation()
            let (packetEnd, overflow) = packet.timestamp.addingReportingOverflow(
                packet.laceDuration ?? packet.duration ?? 0)
            guard !overflow else { throw EngineError.decodeFailed("media duration out of range") }
            end = max(end, packetEnd)
        }
        return end
    }

    private static func openAsset(_ url: URL) async throws -> MediaInput {
        let asset = UntrustedMediaAsset.make(url, preciseTiming: true)
        do {
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let keptTrackIDs = Set([videoTracks.first?.trackID, audioTracks.first?.trackID].compactMap { $0 })
            let skippedStreams = try await skippedStreams(in: asset, keeping: keptTrackIDs)
            let videoTrack = videoTracks.first
            let audioTrack = audioTracks.first
            let duration = SampleBuffers.nanoseconds(try await asset.load(.duration))
            var video: MediaTrack?
            var transform = CGAffineTransform.identity
            if let videoTrack {
                video = try await AssetTracks.describe(videoTrack, number: 1)
                transform = try await videoTrack.load(.preferredTransform)
                _ = try VideoDisplayOrientation(transform)
            }
            var audio: MediaTrack?
            if let audioTrack { audio = try await AssetTracks.describe(audioTrack, number: 2) }
            var audioEnd: CMTime?
            if let audioTrack, audio?.codec == .aac,
                let format = try await audioTrack.load(.formatDescriptions).first,
                let codec = CMAudioFormatDescriptionGetRichestDecodableFormat(format)?.pointee.mASBD.mFormatID,
                codec == kAudioFormatMPEG4AAC_HE || codec == kAudioFormatMPEG4AAC_HE_V2
            {
                let range = try await audioTrack.load(.timeRange)
                if range.end.isNumeric, range.duration > .zero { audioEnd = range.end }
            }
            return MediaInput(
                url: url, backend: .asset(asset, video: videoTrack, audio: audioTrack), video: video, audio: audio,
                hasMultipleTracks: videoTracks.count > 1 || audioTracks.count > 1, skippedStreams: skippedStreams,
                duration: duration, heAudioEnd: audioEnd, transform: transform)
        } catch {
            if UntrustedMediaAsset.isReferenceForbidden(error) {
                throw EngineError.invalidInput(.externalMediaReference)
            }
            throw error
        }
    }

    static func skippedStreams(
        in asset: AVURLAsset, keeping keptTrackIDs: Set<CMPersistentTrackID>
    ) async throws -> Set<SkippedMediaStream> {
        let allTracks = try await asset.load(.tracks)
        var chapterTrackIDs: Set<CMPersistentTrackID> = []
        for track in allTracks where keptTrackIDs.contains(track.trackID) {
            for chapter in try await track.loadAssociatedTracks(ofType: .chapterList) {
                chapterTrackIDs.insert(chapter.trackID)
            }
        }
        var skipped: Set<SkippedMediaStream> = []
        for track in allTracks where !keptTrackIDs.contains(track.trackID) {
            if chapterTrackIDs.contains(track.trackID) {
                skipped.insert(.chapter)
                continue
            }
            if track.mediaType == .metadata, try await isDescriptiveMetadata(track) { continue }
            skipped.insert(.track(Int(track.trackID), kind: skippedTrackKind(for: track.mediaType)))
        }
        if !(try await asset.load(.availableChapterLocales)).isEmpty { skipped.insert(.chapter) }
        return skipped
    }

    private static let descriptiveIdentifiers: Set<AVMetadataIdentifier> = [
        .quickTimeMetadataTitle, .quickTimeMetadataDescription, .quickTimeMetadataComment,
        .quickTimeMetadataAuthor, .quickTimeMetadataArtist, .quickTimeMetadataAlbum, .quickTimeMetadataArtwork,
        .quickTimeMetadataCopyright, .quickTimeMetadataKeywords, .quickTimeMetadataCreationDate,
        .quickTimeMetadataMake, .quickTimeMetadataModel, .quickTimeMetadataCameraLensModel,
        .quickTimeMetadataLocationISO6709, .quickTimeMetadataLocationName, .quickTimeMetadataLocationBody,
        .quickTimeMetadataLocationNote, .quickTimeMetadataLocationRole, .quickTimeMetadataLocationDate,
        .quickTimeMetadataLocationHorizontalAccuracyInMeters,
    ]

    // Mixed tracks can control orientation or rendering.
    private static func isDescriptiveMetadata(_ track: AVAssetTrack) async throws -> Bool {
        guard try await !track.load(.availableTrackAssociationTypes).contains(.renderMetadataSource) else {
            return false
        }
        let formats = try await track.load(.formatDescriptions)
        return !formats.isEmpty
            && formats.allSatisfy { format in
                guard let identifiers = CMMetadataFormatDescriptionGetIdentifiers(format) as? [String],
                    !identifiers.isEmpty
                else { return false }
                return identifiers.allSatisfy { descriptiveIdentifiers.contains(AVMetadataIdentifier(rawValue: $0)) }
            }
    }

    private static func skippedTrackKind(for mediaType: AVMediaType) -> SkippedTrackKind {
        switch mediaType {
        case .video: .video
        case .audio: .audio
        case .subtitle, .text: .subtitle
        case .closedCaption: .closedCaption
        case .timecode: .timecode
        case .metadata: .metadata
        default: .data
        }
    }

    static func unpreservedStreams(from skippedStreams: Set<SkippedMediaStream>) -> [UnpreservedStream] {
        var found: Set<UnpreservedStream> = []
        for stream in skippedStreams {
            switch stream {
            case .track(_, .video): found.insert(.video)
            case .track(_, .audio): found.insert(.audio)
            case .track(_, .subtitle): found.insert(.subtitle)
            case .track(_, .closedCaption): found.insert(.closedCaption)
            case .track(_, .timecode), .timecode: found.insert(.timecode)
            case .track(_, .metadata), .metadata: found.insert(.metadata)
            case .track(_, .data), .unknown: found.insert(.data)
            case .attachment: found.insert(.attachment)
            case .chapter: found.insert(.chapter)
            }
        }
        return UnpreservedStream.allCases.filter(found.contains)
    }

    func requirePreservableStreams(
        omitting consented: Set<UnpreservedStream> = [], context: ItemContext? = nil
    ) throws {
        if hasMultipleTracks { throw EngineError.invalidInput(.multipleTracks) }
        let found = Self.unpreservedStreams(from: skippedStreams)
        let unconsented = found.filter { !consented.contains($0) }
        if !unconsented.isEmpty { throw EngineError.invalidInput(.unpreservedStreams(unconsented)) }
        if !found.isEmpty { context?.warnStreamsOmitted(found) }
        _ = try VideoDisplayOrientation(transform)
    }

    private static let frameRateProbe = 32
    /// Single-frame clips have no spacing to measure.
    private static let fallbackFrameDuration = Nanoseconds.perSecond / 30

    var originalContainer: OutputContainer? {
        isFallback ? nil : container
    }

    var container: OutputContainer {
        if isFallback {
            return video?.hasAlpha == true ? .mov : .mp4
        }
        switch backend {
        case .asset:
            return OutputContainer(rawValue: url.pathExtension.lowercased()).flatMap { $0.fileType == nil ? nil : $0 }
                ?? .mp4
        case .matroska: return url.pathExtension.lowercased() == "webm" ? .webm : .mkv
        case .avi: return .avi
        case .flv: return .flv
        }
    }

    var codedSize: PixelSize {
        guard case .video(let width, let height)? = video?.kind else { return PixelSize(width: 0, height: 0) }
        return PixelSize(width: width, height: height)
    }

    var displaySize: PixelSize {
        let quarterTurns = Int((displayRotation / 90).rounded()) % 2
        var size = codedSize
        if let presentation = video?.displayGeometry?.presentationSize(width: size.width, height: size.height) {
            size = PixelSize(width: Int(presentation.width.rounded()), height: Int(presentation.height.rounded()))
        }
        return quarterTurns == 1 ? PixelSize(width: size.height, height: size.width) : size
    }

    var displayOrientation: VideoDisplayOrientation {
        get throws { try VideoDisplayOrientation(transform) }
    }

    var frameDuration: Int64 {
        video?.defaultDuration ?? Self.fallbackFrameDuration
    }

    /// Clockwise degrees that `transform` turns the picture.
    var displayRotation: Double {
        let degrees = atan2(Double(transform.b), Double(transform.a)) * 180 / .pi
        return (degrees + 360).truncatingRemainder(dividingBy: 360)
    }

    var demuxer: (any MediaDemuxer)? {
        get throws {
            switch backend {
            case .asset: nil
            case .matroska: try MatroskaDemuxer(url: url)
            case .avi: try AVIDemuxer(url: url)
            case .flv(let inspection): try FLVDemuxer(url: url, inspection: inspection, duration: duration)
            }
        }
    }
}

enum ContainerSignature {
    case isoMedia
    case matroska
    case avi
    case flv

    private static let ebmlMagic: [UInt8] = [0x1A, 0x45, 0xDF, 0xA3]
    /// QuickTime files may start with any.
    private static let quickTimeAtoms: Set<String> = ["ftyp", "moov", "wide", "mdat", "free", "skip", "pnot"]

    static func detect(_ url: URL) throws -> ContainerSignature {
        guard let signature = try signature(of: url) else {
            throw EngineError.decodeFailed("unrecognized video container")
        }
        return signature
    }

    private static func signature(of url: URL) throws -> ContainerSignature? {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let header = [UInt8](try reader.read(upToCount: 12) ?? Data())
        guard header.count == 12 else { return nil }
        if header.starts(with: ebmlMagic) { return .matroska }
        if header.starts(with: Array("FLV".utf8)) { return .flv }
        if header.starts(with: Array("RIFF".utf8)), Array(header[8..<12]) == Array("AVI ".utf8) { return .avi }
        if quickTimeAtoms.contains(String(decoding: header[4..<8], as: UTF8.self)) { return .isoMedia }
        return nil
    }

    /// `nil` for files AVFoundation reads.
    static func demuxer(for url: URL) throws -> (any MediaDemuxer)? {
        switch try signature(of: url) {
        case .isoMedia, nil: nil
        case .matroska: try MatroskaDemuxer(url: url)
        case .avi: try AVIDemuxer(url: url)
        case .flv: try FLVDemuxer(url: url)
        }
    }
}
