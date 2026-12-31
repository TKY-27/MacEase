import AVFoundation
import Formats
import Foundation

public enum VideoMetadataProperty: String, CaseIterable, Sendable {
    case descriptiveMetadata
    case trackMetadata
    case language
    case volume
    case enabledState
    case alternateGroups
}

struct VideoMetadata {
    private struct TrackAttributes {
        var identifier: CMPersistentTrackID
        var isVideo: Bool
        var languageCode: String?
        var extendedLanguageTag: String?
        var preferredVolume: Float
        var isEnabled: Bool
    }

    private let fallbackLosses: Set<VideoMetadataProperty>
    private let video: TrackAttributes?
    private let audio: TrackAttributes?
    private let groups: [[CMPersistentTrackID]]
    let fullFrameRatePlaybackIntent: UInt8?

    static func load(from input: MediaInput, masked: Bool = false) async throws -> VideoMetadata {
        guard case .asset(let asset, let videoTrack, let audioTrack) = input.backend else {
            return VideoMetadata(
                fallbackLosses: [],
                video: input.video.map { attributes(of: $0, disabledTrackNumbers: input.disabledTrackNumbers) },
                audio: input.audio.map { attributes(of: $0, disabledTrackNumbers: input.disabledTrackNumbers) },
                groups: [], fullFrameRatePlaybackIntent: nil)
        }
        var video: TrackAttributes?
        if let videoTrack { video = try await attributes(of: videoTrack, isVideo: true) } else { video = nil }
        var audio: TrackAttributes?
        if let audioTrack { audio = try await attributes(of: audioTrack, isVideo: false) } else { audio = nil }
        let groups = try await asset.load(.trackGroups).map { $0.trackIDs.map(\.int32Value) }
            .filter { $0.count > 1 }
        // Private-use subtags hold free text.
        if masked {
            video?.extendedLanguageTag = nil
            audio?.extendedLanguageTag = nil
        }
        var fallbackLosses: Set<VideoMetadataProperty> = []
        let fullFrameRatePlaybackIntent: UInt8?
        if let origin = input.fallbackOrigin {
            fullFrameRatePlaybackIntent = origin.fullFrameRatePlaybackIntent
            if let enabled = origin.videoEnabled { video?.isEnabled = enabled }
            if let enabled = origin.audioEnabled { audio?.isEnabled = enabled }
            if let volume = origin.videoVolume { video?.preferredVolume = volume }
            if let volume = origin.audioVolume { audio?.preferredVolume = volume }
            if (video != nil && origin.isInterlacedFieldOrderChanged) || origin.trackAttributesUnknown {
                fallbackLosses.insert(.trackMetadata)
            }
            if origin.hasAlternateGroups, groups.isEmpty {
                fallbackLosses.insert(.alternateGroups)
            }
            for (tags, track) in [(origin.videoTags, video), (origin.audioTags, audio)] {
                guard let track else { continue }
                for value in tags.values {
                    let language = value.lowercased()
                    if language != "und", track.languageCode?.lowercased() != language,
                        track.extendedLanguageTag?.lowercased() != language
                    {
                        fallbackLosses.insert(.language)
                    }
                }
            }
        } else {
            fullFrameRatePlaybackIntent = try await playbackIntent(in: asset)
        }
        return VideoMetadata(
            fallbackLosses: fallbackLosses, video: video, audio: audio, groups: groups,
            fullFrameRatePlaybackIntent: fullFrameRatePlaybackIntent)
    }

    // High frame rates otherwise trigger slow motion.
    static func playbackIntent(in asset: AVURLAsset) async throws -> UInt8? {
        let fields = try await asset.loadMetadata(for: .quickTimeMetadata)
        guard let intent = fields.first(where: { $0.identifier == .quickTimeMetadataFullFrameRatePlaybackIntent }),
            let value = try await intent.load(.numberValue), value == 0 || value == 1
        else { return nil }
        return value.uint8Value
    }

    func losses(
        for container: OutputContainer?, includingVideo: Bool = true, includingAudio: Bool
    ) -> [VideoMetadataProperty] {
        let selected = [includingVideo ? video : nil, includingAudio ? audio : nil].compactMap { $0 }
        let selectedIDs = Set(selected.map(\.identifier))
        let relevantGroups = groups.filter { !$0.isEmpty && !$0.allSatisfy { !selectedIDs.contains($0) } }
        var losses = fallbackLosses
        if container?.fileType == nil {
            if includingVideo, fullFrameRatePlaybackIntent != nil { losses.insert(.trackMetadata) }
            if selected.contains(where: { $0.preferredVolume != ($0.isVideo ? 0 : 1) }) {
                losses.insert(.volume)
            }
            if container != .mkv, container != .webm, selected.contains(where: { !$0.isEnabled }) {
                losses.insert(.enabledState)
            }
        }
        if selected.contains(where: { source in
            let language = source.languageCode
            let hasLanguage = language != nil && language != "und"
            switch container {
            case .mov, .mp4, .m4v:
                return hasLanguage && !Self.isISO639Code(language)
            case .mkv, .webm:
                return source.extendedLanguageTag != nil || (hasLanguage && !Self.isISO639Code(language))
            case .avi, .flv, nil:
                return hasLanguage || source.extendedLanguageTag != nil
            }
        }) {
            losses.insert(.language)
        }
        if relevantGroups.contains(where: { group in
            container?.fileType == nil || group.contains(where: { !selectedIDs.contains($0) })
                || Set(group).count != group.count
                || (group.contains(video?.identifier ?? 0) && group.contains(audio?.identifier ?? 0))
        }) {
            losses.insert(.alternateGroups)
        }
        return VideoMetadataProperty.allCases.filter(losses.contains)
    }

    func losses(
        in output: URL, container: OutputContainer, includingAudio: Bool
    ) async throws -> [VideoMetadataProperty] {
        var unsupported = Set(losses(for: container, includingAudio: includingAudio))
        guard container.fileType != nil else {
            if container == .mkv || container == .webm {
                let written = try await MediaInput.open(output)
                for (source, target) in [(video, written.video), (includingAudio ? audio : nil, written.audio)] {
                    guard let source else { continue }
                    if Self.isISO639Code(source.languageCode), source.languageCode != "und",
                        source.languageCode != target?.language
                    {
                        unsupported.insert(.language)
                    }
                    if let target {
                        if source.isEnabled == written.disabledTrackNumbers.contains(target.number) {
                            unsupported.insert(.enabledState)
                        }
                    } else if !source.isEnabled {
                        unsupported.insert(.enabledState)
                    }
                }
            }
            return VideoMetadataProperty.allCases.filter { unsupported.contains($0) }
        }

        let asset = UntrustedMediaAsset.make(output)
        if let fullFrameRatePlaybackIntent, try await Self.playbackIntent(in: asset) != fullFrameRatePlaybackIntent {
            unsupported.insert(.trackMetadata)
        }
        let writtenVideo = try await asset.loadTracks(withMediaType: .video).first
        let writtenAudio = includingAudio ? try await asset.loadTracks(withMediaType: .audio).first : nil
        if let video {
            unsupported.formUnion(try await trackLosses(video, output: writtenVideo))
        }
        if includingAudio, let audio {
            unsupported.formUnion(try await trackLosses(audio, output: writtenAudio))
        }
        let sourceIDs = Set([video?.identifier, includingAudio ? audio?.identifier : nil].compactMap { $0 })
        var identifiers: [CMPersistentTrackID: CMPersistentTrackID] = [:]
        if let video, let writtenVideo { identifiers[video.identifier] = writtenVideo.trackID }
        if includingAudio, let audio, let writtenAudio { identifiers[audio.identifier] = writtenAudio.trackID }
        let writtenGroups = try await asset.load(.trackGroups).map { Set($0.trackIDs.map(\.int32Value)) }
        for group in groups where group.contains(where: sourceIDs.contains) {
            let mapped = Set(group.compactMap { identifiers[$0] })
            if mapped.count != group.count || !writtenGroups.contains(mapped) {
                unsupported.insert(.alternateGroups)
            }
        }
        return VideoMetadataProperty.allCases.filter { unsupported.contains($0) }
    }

    private func trackLosses(
        _ source: TrackAttributes, output: AVAssetTrack?
    ) async throws -> Set<VideoMetadataProperty> {
        guard let output else {
            var unsupported: Set<VideoMetadataProperty> = []
            if source.languageCode != nil || source.extendedLanguageTag != nil { unsupported.insert(.language) }
            if source.preferredVolume != (source.isVideo ? 0 : 1) { unsupported.insert(.volume) }
            if !source.isEnabled { unsupported.insert(.enabledState) }
            return unsupported
        }
        let written = try await Self.attributes(of: output, isVideo: source.isVideo)
        var unsupported: Set<VideoMetadataProperty> = []
        if source.languageCode != nil && source.languageCode != "und"
            && source.languageCode != written.languageCode
            || source.extendedLanguageTag != nil && source.extendedLanguageTag != written.extendedLanguageTag
        {
            unsupported.insert(.language)
        }
        if source.preferredVolume != written.preferredVolume { unsupported.insert(.volume) }
        if source.isEnabled != written.isEnabled { unsupported.insert(.enabledState) }
        return unsupported
    }

    func apply(to tracks: inout [OutputTrack], container: OutputContainer) {
        let selectedIDs = Set(tracks.compactMap { $0.track.isVideo ? video?.identifier : audio?.identifier })
        for index in tracks.indices {
            guard let source = tracks[index].track.isVideo ? video : audio else { continue }
            if Self.isISO639Code(source.languageCode), source.languageCode != "und" {
                tracks[index].track.language = source.languageCode
            }
            tracks[index].isEnabled = source.isEnabled
            guard container.fileType != nil else { continue }
            tracks[index].languageCode = Self.isISO639Code(source.languageCode) ? source.languageCode : nil
            tracks[index].extendedLanguageTag = source.extendedLanguageTag
            tracks[index].preferredVolume = source.preferredVolume
            if let group = groups.firstIndex(where: { $0.contains(source.identifier) }),
                groups[group].allSatisfy(selectedIDs.contains),
                !groups[group].contains(video?.identifier ?? 0) || !groups[group].contains(audio?.identifier ?? 0)
            {
                tracks[index].alternateGroup = group
            }
        }
    }

    private static func attributes(of track: AVAssetTrack, isVideo: Bool) async throws -> TrackAttributes {
        try await TrackAttributes(
            identifier: track.trackID,
            isVideo: isVideo,
            languageCode: track.load(.languageCode),
            extendedLanguageTag: track.load(.extendedLanguageTag),
            preferredVolume: track.load(.preferredVolume),
            isEnabled: track.load(.isEnabled))
    }

    private static func attributes(of track: MediaTrack, disabledTrackNumbers: Set<Int>) -> TrackAttributes {
        TrackAttributes(
            identifier: kCMPersistentTrackID_Invalid, isVideo: track.isVideo,
            languageCode: track.language, extendedLanguageTag: nil, preferredVolume: track.isVideo ? 0 : 1,
            isEnabled: !disabledTrackNumbers.contains(track.number))
    }

    private static func isISO639Code(_ code: String?) -> Bool {
        guard let code else { return false }
        return code.range(of: #"^[a-z]{3}$"#, options: .regularExpression) != nil
    }
}
