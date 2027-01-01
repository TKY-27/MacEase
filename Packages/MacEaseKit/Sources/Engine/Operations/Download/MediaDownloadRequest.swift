import Foundation
import os

public struct MediaSubtitle: Hashable, Sendable {
    public let language: String
    public let automatic: Bool

    public init(language: String, automatic: Bool) {
        self.language = language
        self.automatic = automatic
    }
}

public struct MediaSource: Identifiable, Hashable, Sendable {
    public let id: String
    public let webpageURL: URL
    public let title: String
    public let duration: Double?
    public let resolutions: [Int]
    public let videoDimensions: [MediaVideoDimensions]
    public let availableFormats: [String]
    public let subtitles: [MediaSubtitle]
    public let isPlaylistEntry: Bool
    public let playlistIndex: Int?
    var playlistParents: [Int] = []
    /// HTTPS only.
    public let thumbnailURL: URL?
    public let galleryCount: Int?
    /// The URL the user submitted; session only.
    public let requestedPage: URL

    /// Where a transfer resolves again.
    var resolverPage: URL {
        if playlistIndex != nil { return requestedPage }
        if isPlaylistEntry { return webpageURL }
        // Avoid repeating TikTok's short-link HEAD request.
        if let host = requestedPage.host(), ["vt.tiktok.com", "vm.tiktok.com"].contains(host),
            webpageURL.scheme == "https", webpageURL.host() == "www.tiktok.com", webpageURL.port == nil,
            let post = webpageURL.path(percentEncoded: true).wholeMatch(of: #//(?:@[\w.-]*|share)/video/([0-9]+)/?/#),
            id == webpageURL.absoluteString + "#" + post.1
        {
            return webpageURL
        }
        return requestedPage
    }

    public init(
        id: String, webpageURL: URL, title: String, duration: Double?, resolutions: [Int],
        subtitles: [MediaSubtitle], isPlaylistEntry: Bool, availableFormats: [String] = [], playlistIndex: Int? = nil,
        videoDimensions: [MediaVideoDimensions] = [], thumbnailURL: URL? = nil, galleryCount: Int? = nil,
        requestedPage: URL? = nil
    ) {
        self.requestedPage = requestedPage ?? webpageURL
        self.thumbnailURL = thumbnailURL
        self.galleryCount = galleryCount
        self.id = id
        self.webpageURL = webpageURL
        self.title = title
        self.duration = duration
        self.resolutions = resolutions
        self.videoDimensions = videoDimensions
        self.availableFormats = availableFormats
        self.subtitles = subtitles
        self.isPlaylistEntry = isPlaylistEntry
        self.playlistIndex = playlistIndex
    }
}

public struct MediaVideoDimensions: Hashable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public enum MediaDownloadFormat: String, CaseIterable, Codable, Sendable {
    case source, mp4, mov, mkv, webm, audio, m4a, mp3, opus, wav, aiff, flac

    public var requiresReencoding: Bool { self != .source && self != .mkv && self != .audio }
    public var acceptsAudioBitrate: Bool { !supportedAudioBitrates.isEmpty }
    public var supportedAudioBitrates: [Int] {
        switch self {
        case .m4a, .mp3: MediaDownloadSelection.audioBitrates
        // Mono Opus is limited to 256 kbps.
        case .opus: [128, 192, 256]
        default: []
        }
    }
    public var audioOnly: Bool { [.audio, .m4a, .mp3, .opus, .wav, .aiff, .flac].contains(self) }
}

public enum MediaSubtitleFormat: String, CaseIterable, Codable, Sendable {
    case srt, vtt
}

public struct MediaDownloadSelection: Hashable, Sendable {
    public static let audioBitrates = [128, 192, 256, 320]
    public static let maximumVideoRanges = 8

    public let source: MediaSource
    public let format: MediaDownloadFormat
    public let resolution: Int?
    public let subtitle: MediaSubtitle?
    public let subtitleFormat: MediaSubtitleFormat
    /// Kilobits per second; `nil` is default.
    public let audioBitrate: Int?
    public let customName: String?
    public let videoRanges: [Range<Double>]

    public static func duration(of ranges: [Range<Double>]) -> Double {
        ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) }
    }

    public static func validVideoRanges(_ ranges: [Range<Double>], duration: Double?) -> Bool {
        let limit = duration ?? Double(Int32.max)
        guard limit.isFinite, ranges.count <= maximumVideoRanges else { return false }
        var previousEnd = 0.0
        for range in ranges {
            guard range.lowerBound >= previousEnd, range.upperBound <= min(limit, Double(Int32.max)),
                (range.lowerBound + 0.1).nextDown <= range.upperBound
            else { return false }
            previousEnd = range.upperBound
        }
        return true
    }

    var subtitleSuffix: String? { subtitle.map { "." + $0.language + "." + subtitleFormat.rawValue } }

    public static func normalizedName(_ name: String?) -> String? {
        guard let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "."))),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    public init(
        source: MediaSource, format: MediaDownloadFormat = .source, resolution: Int? = nil,
        subtitle: MediaSubtitle? = nil, subtitleFormat: MediaSubtitleFormat = .vtt, audioBitrate: Int? = nil,
        customName: String? = nil, videoRanges: [Range<Double>] = []
    ) {
        self.source = source
        self.format = format
        self.resolution = format.audioOnly ? nil : resolution
        self.subtitle = subtitle
        self.subtitleFormat = subtitleFormat
        self.audioBitrate = audioBitrate
        self.customName = Self.normalizedName(customName)
        self.videoRanges = videoRanges
    }
}

public struct MediaDownloadReceipt: Sendable {
    public let dimensions: MediaVideoDimensions?
    public let videoCodec: String?
    public let audioCodec: String?
}

public struct MediaDownloadRequest: Sendable {
    public let destination: URL
    public let selections: [MediaDownloadSelection]
    let receipts = OSAllocatedUnfairLock(initialState: [Int: MediaDownloadReceipt]())

    public func receipt(at index: Int) -> MediaDownloadReceipt? {
        receipts.withLock { $0[index] }
    }

    public init(destination: URL, selections: [MediaDownloadSelection]) {
        self.destination = destination
        self.selections = selections
    }

    public func retryingFailed(_ outcome: BatchOutcome) -> MediaDownloadRequest? {
        guard outcome.outcomes.count == selections.count else { return nil }
        let failed = selections.indices.compactMap { index -> MediaDownloadSelection? in
            guard case .failed(let error) = outcome.outcomes[index], error != .cancelled,
                outcome.details.indices.contains(index), outcome.details[index].outputStamps.isEmpty
            else { return nil }
            if case .invalidInput(.unpreservedStreams) = error { return nil }
            return selections[index]
        }
        return failed.isEmpty ? nil : MediaDownloadRequest(destination: destination, selections: failed)
    }
}

public struct MediaAnalysisFailure: Sendable {
    public let url: URL
    public let message: String
}

public struct MediaAnalysis: Sendable {
    public let sources: [MediaSource]
    public let failures: [MediaAnalysisFailure]
}

public struct MediaDownloadTools: Sendable {
    public let directory: URL
    public var python: URL { directory.appending(path: "python3") }
    public var quickJS: URL { directory.appending(path: "qjs") }
    public var ffmpeg: URL { directory.appending(path: "ffmpeg") }
    public var ffprobe: URL { directory.appending(path: "ffprobe") }

    public init(directory: URL) throws {
        for executable in ["python3", "qjs", "ffmpeg", "ffprobe"] {
            guard FileManager.default.isExecutableFile(atPath: directory.appending(path: executable).path) else {
                throw EngineError.unsupportedCodec("Bundled media tools are unavailable")
            }
        }
        self.directory = directory
    }

    public static func bundled() throws -> MediaDownloadTools {
        guard let resources = Bundle.main.resourceURL else {
            throw EngineError.unsupportedCodec("Bundled media tools are unavailable")
        }
        return try MediaDownloadTools(directory: resources.appending(path: "media-tools/bin"))
    }
}
