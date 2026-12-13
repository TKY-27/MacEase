import Foundation
import ImageIO
import MenuCatalog
import Synchronization

public struct MediaDownloader: Sendable {
    enum Limits {
        static let urlBytes = 8_192
        static let selections = MediaDownloader.selectionLimit
        static let nameBytes = 170
        static let languageCharacters = 64
        static let playlistDepth = 8
        static let sourceIDBytes = 1_024
        static let titleBytes = 16_384
        static let maximumResolution = 16_384.0
        static let thumbnailURLBytes = 2_048
        static let receiptBytes = 256 * 1_024
        static let fragmentWorkers = 4
    }
    private enum ConversionQuality {
        static let h264 = "65"
        static let vp9 = "24"
        static let audioBitrate = "192k"
        static let mp3 = "2"
        static let microsecondsPerSecond = 1_000_000.0
    }
    private final class RetainedDownload: Sendable {
        let directory: URL
        let staging: StagingArea

        init(directory: URL, staging: StagingArea) {
            self.directory = directory
            self.staging = staging
            staging.retain(directory)
        }

        deinit { staging.release(directory) }
    }
    private let tools: MediaDownloadTools
    public static let inputLimit = 100
    public static let analysisConcurrency = 2
    private static let analysisGate = LaneGate(width: analysisConcurrency)
    public static let selectionLimit = 512
    public static let selectionLimitMessage = "Select at most 512 items to download"
    static let mkvSubtitleMessage = "MKV cannot hold one of this media’s subtitle tracks; choose Original Format"
    /// FFmpeg's Matroska subtitle tags; MP4 text converts.
    private static let matroskaSubtitles: Set = [
        "arib_caption", "ass", "dvb_subtitle", "dvd_subtitle", "hdmv_pgs_subtitle", "hdmv_text_subtitle", "mov_text",
        "ssa", "subrip", "text", "webvtt",
    ]

    public init(tools: MediaDownloadTools? = nil) throws {
        self.tools = try tools ?? .bundled()
    }

    /// Lowercases scheme and host only.
    public static func validateURL(_ text: String) throws -> URL {
        let invalid = EngineError.invalidInput(.malformed("Enter a public HTTP or HTTPS URL without credentials"))
        guard text.utf8.count <= Limits.urlBytes,
            !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
            text.wholeMatch(of: #/(?:[^%]|%[0-9A-Fa-f]{2})*/#) != nil,
            var components = URLComponents(string: text),
            ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
            let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
            !PublicNetwork.isLiteralNonPublic(host)
        else { throw invalid }
        // Extractors match lowercase hosts only.
        components.scheme = components.scheme?.lowercased()
        components.percentEncodedHost = components.percentEncodedHost?.lowercased()
        guard let url = components.url, url.absoluteString.utf8.count <= Limits.urlBytes else { throw invalid }
        return url
    }

    public func analyze(urls: [URL], images: Bool = false) async throws -> MediaAnalysis {
        guard !urls.isEmpty, urls.count <= Self.inputLimit else { throw EngineError.invalidInput(.emptyInput) }
        var requested = Set<URL>()
        let pages = urls.filter { requested.insert($0).inserted }
        if let first = pages.first, pages.count == 1 { return try await analyze(first, images: images) }
        return try await withThrowingTaskGroup(of: (Int, MediaAnalysis).self) { group in
            var results = [MediaAnalysis?](repeating: nil, count: pages.count)
            var next = 0
            func enqueue() {
                guard next < pages.count else { return }
                let index = next
                next += 1
                group.addTask { (index, try await analyze(pages[index], images: images)) }
            }
            for _ in 0..<Self.analysisConcurrency { enqueue() }
            for try await (index, result) in group {
                results[index] = result
                enqueue()
            }
            try Task.checkCancellation()
            var seen = Set<String>()
            let finished = results.compactMap { $0 }
            return MediaAnalysis(
                sources: finished.flatMap { $0.sources.filter { seen.insert($0.id).inserted } },
                failures: finished.flatMap(\.failures))
        }
    }

    private func analyze(_ url: URL, images: Bool) async throws -> MediaAnalysis {
        try await Self.analysisGate.acquire()
        let result: MediaAnalysis
        do {
            try Task.checkCancellation()
            let sources = try await images ? [GalleryDownloader(tools: tools).analyze(url)] : metadata(url)
            var seen = Set<String>()
            result = MediaAnalysis(sources: sources.filter { seen.insert($0.id).inserted }, failures: [])
        } catch is CancellationError {
            await Self.analysisGate.release()
            throw CancellationError()
        } catch {
            result = MediaAnalysis(
                sources: [], failures: [MediaAnalysisFailure(url: url, message: Self.failureMessage(error))])
        }
        await Self.analysisGate.release()
        try Task.checkCancellation()
        return result
    }

    public func makeBatch(
        _ request: MediaDownloadRequest, pendingDecision: (@Sendable (Int, WorkItem) -> Void)? = nil
    ) throws -> Batch {
        guard request.destination.isFileURL, !request.selections.isEmpty else {
            throw EngineError.invalidInput(.emptyInput)
        }
        guard request.selections.count <= Limits.selections else {
            throw EngineError.invalidInput(.malformed(Self.selectionLimitMessage))
        }
        let values = try request.destination.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw EngineError.invalidInput(.unsupportedFileType)
        }
        let selections = try request.selections.enumerated().map { index, selection in
            _ = try Self.validateURL(selection.source.webpageURL.absoluteString)
            _ = try Self.validateURL(selection.source.requestedPage.absoluteString)
            if selection.source.galleryCount != nil {
                guard selection.format == .source, selection.resolution == nil, selection.subtitle == nil else {
                    throw EngineError.invalidInput(.malformed("Image galleries keep their original formats"))
                }
            }
            if let height = selection.resolution {
                guard height > 0, selection.source.resolutions.contains(height) else {
                    throw EngineError.invalidInput(.invalidNumericParameter)
                }
            }
            if let bitrate = selection.audioBitrate {
                guard selection.format.acceptsAudioBitrate, MediaDownloadSelection.audioBitrates.contains(bitrate)
                else { throw EngineError.invalidInput(.invalidNumericParameter) }
            }
            if let subtitle = selection.subtitle {
                guard selection.source.subtitles.contains(subtitle), Self.safeLanguage(subtitle.language) else {
                    throw EngineError.invalidInput(.malformed("Subtitle language is unavailable"))
                }
            }
            return WorkItem(inputs: [], lane: .download) { context in
                try await download(
                    selection, destination: request.destination, context: context, index: index,
                    pendingDecision: pendingDecision)
            }
        }
        return Batch(operation: .folderDownloadMedia, items: selections)
    }

    static let analysisOptions = [
        // One extra entry reveals an unreported total.
        "--quiet", "--simulate", "--skip-download", "--no-flat-playlist", "--playlist-end",
        String(Limits.selections + 1),
        // The chosen format overwrites the page's value.
        "--parse-metadata", "%(has_drm)j:(?P<macease_page_drm>.+)",
    ]

    private func metadata(_ input: URL) async throws -> [MediaSource] {
        let page = try Self.validateURL(input.absoluteString)
        let directory = FileManager.default.temporaryDirectory.appending(
            path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let result = try await invoke(
            Self.analysisOptions + ["--", page.absoluteString], directory: directory, keepsFailedOutput: true)
        let decoded: Metadata
        do {
            decoded = try JSONDecoder().decode(Metadata.self, from: result.stdout)
        } catch {
            throw result.failure?.legacyEngineError ?? error
        }
        if decoded.exceededLimit == true { throw EngineError.decodeFailed("Playlist exceeds 512 entries") }
        // An unavailable child leaves a null entry.
        if let failure = result.failure {
            guard ["playlist", "multi_video", "compat_list"].contains(decoded.type), let entries = decoded.entries,
                (decoded.playlistCount ?? entries.count) == entries.count
            else { throw failure.legacyEngineError }
        }
        let sources = try decoded.sources(fallback: page)
        if sources.isEmpty, let failure = result.failure { throw failure.legacyEngineError }
        return sources
    }

    private static let thumbnailBytes = 4_000_000
    private static let thumbnailPixels = 320
    private static let thumbnailStallSeconds = 15
    private static let thumbnailTotal = Duration.seconds(30)

    /// The socket guard checks every hop.
    private static let thumbnailFetch = """

        import urllib.error, urllib.parse, urllib.request
        class _HTTPSOnly(urllib.request.HTTPRedirectHandler):
            def redirect_request(self, request, response, code, message, headers, address):
                # urllib would read the whole body.
                response.close()
                parsed = urllib.parse.urlsplit(address)
                if parsed.scheme.lower() != 'https' or not parsed.hostname or parsed.username is not None or parsed.password is not None:
                    raise urllib.error.HTTPError(address, code, 'Insecure redirect', headers, response)
                return super().redirect_request(request, response, code, message, headers, address)
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _HTTPSOnly)
        with opener.open(sys.argv[1], timeout=\(thumbnailStallSeconds)) as response:
            if response.status != 200:
                sys.exit('Thumbnail is unavailable')
            sys.stdout.buffer.write(response.read(\(thumbnailBytes + 1)))
        """

    static func isThumbnailURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host(), url.user == nil, url.password == nil
        else { return false }
        return !PublicNetwork.isLiteralNonPublic(host)
    }

    /// Fetched only after an explicit analysis.
    public func thumbnail(at url: URL) async throws -> CGImage {
        guard Self.isThumbnailURL(url) else {
            throw EngineError.invalidInput(.malformed("Thumbnail URL must be public HTTPS"))
        }
        let directory = FileManager.default.temporaryDirectory.appending(
            path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        // No watchdog reset: a total limit.
        let result = try await MediaToolProcess().run(
            executable: tools.python,
            arguments: ["-I", "-B", "-c", PublicNetwork.pythonGuard + Self.thumbnailFetch, url.absoluteString],
            directory: directory, tools: tools, noProgressTimeout: Self.thumbnailTotal)
        guard result.stdout.count <= Self.thumbnailBytes else {
            throw EngineError.decodeFailed("Thumbnail is too large")
        }
        return try Self.thumbnailImage(from: result.stdout)
    }

    static func thumbnailImage(from encoded: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(encoded as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary)
        else { throw EngineError.decodeFailed("Thumbnail cannot be decoded") }
        return image
    }

    private func download(
        _ selection: MediaDownloadSelection, destination: URL, context: ItemContext, index: Int,
        pendingDecision: (@Sendable (Int, WorkItem) -> Void)?
    ) async throws
        -> ItemResult
    {
        if selection.source.galleryCount != nil {
            return try await GalleryDownloader(tools: tools).download(
                selection.source, destination: destination, context: context)
        }
        var source = selection.source
        // Shared pages need a fresh entry index.
        if source.playlistIndex != nil || selection.subtitle != nil
            || (selection.format.audioOnly && selection.resolution != nil)
        {
            let fresh = try await metadata(source.resolverPage)
            guard let matched = fresh.first(where: { $0.id == source.id }) else {
                throw EngineError.decodeFailed("The selected media is no longer available")
            }
            source = matched
            if let height = selection.resolution, !source.resolutions.contains(height) {
                throw EngineError.decodeFailed("The selected resolution is no longer available")
            }
            if let subtitle = selection.subtitle, !source.subtitles.contains(subtitle) {
                throw EngineError.decodeFailed("The selected subtitles are no longer available")
            }
        }
        let directory = try context.stagingDirectory(for: destination)
        context.phase(.downloading)
        let prefix = source.webpageURL.absoluteString + "#"
        guard source.id.hasPrefix(prefix) else { throw EngineError.decodeFailed("Media metadata is incomplete") }
        let identifier = String(source.id.dropFirst(prefix.count))
        var arguments =
            source.playlistIndex.map { ["--yes-playlist", "--playlist-items", String($0)] } ?? [
                "--no-playlist", "--playlist-end", String(Limits.selections),
            ]
        let receipt = directory.appending(path: "selected.json")
        arguments +=
            Self.transferFilters(identifier: identifier) + [
                "--print-to-file", "after_move:{id,title,webpage_url,duration,extractor_key}",
                receipt.lastPathComponent,
                "--no-simulate", "--no-overwrites",
                "--no-continue", "--abort-on-unavailable-fragments", "--concurrent-fragments",
                String(Limits.fragmentWorkers),
                "--no-quiet", "--newline", "--progress",
                "--progress-template",
                "download:MACEASE:V2:%(progress.downloaded_bytes)s:%(progress.total_bytes)s:"
                    + "%(progress.fragment_index)s:%(progress.fragment_count)s:%(info.format_id)s",
                "--progress-template", "postprocess:MACEASE:POST",
                "--output", directory.appending(path: "download.%(ext)s").path,
            ] + Self.formatArguments(selection)
        if let subtitle = selection.subtitle {
            arguments += [
                subtitle.automatic ? "--write-auto-subs" : "--write-subs",
                "--sub-langs", "^" + NSRegularExpression.escapedPattern(for: subtitle.language) + "$",
                "--sub-format", "vtt/srt/best",
            ]
        }
        arguments += ["--", source.resolverPage.absoluteString]
        let measurement = Mutex((format: "", postprocessing: false))
        _ = try await invoke(
            arguments, directory: directory, captureOutput: false, playlistParents: source.playlistParents,
            watchdogReset: .transfer(directory)
        ) { line in
            measurement.withLock { stage in
                if line == "MACEASE:POST" {
                    stage.postprocessing = true
                    context.phase(.converting)
                    return
                }
                guard !stage.postprocessing, let parsed = Self.parseDownloadProgress(line) else { return }
                if stage.format != parsed.format {
                    stage.format = parsed.format
                    context.phase(.downloading)
                }
                if let fraction = parsed.fraction {
                    context.progress(fraction)
                }
            }
        }
        guard FileManager.default.fileExists(atPath: receipt.path) else {
            throw EngineError.decodeFailed("The selected media is no longer available")
        }
        let attributes = try receipt.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink == false,
            let size = attributes.fileSize, size <= Limits.receiptBytes
        else { throw EngineError.decodeFailed("Media metadata exceeds limit") }
        let fetched = try JSONDecoder().decode(Metadata.self, from: Data(contentsOf: receipt))
        // The transfer must report its page.
        guard fetched.entries == nil, let reported = fetched.webpageURL,
            let verified = try fetched.sources(fallback: try Self.validateURL(reported)).first,
            verified.id == source.id
        else {
            throw EngineError.decodeFailed("The selected media is no longer available")
        }
        let downloaded = try outputs(in: directory)
        let subtitles = downloaded.filter { ["srt", "vtt"].contains($0.pathExtension) }
        let media = downloaded.filter { !["srt", "vtt"].contains($0.pathExtension) }
        guard media.count == 1 else { throw EngineError.decodeFailed("Download did not produce one media file") }
        let isPage = fetched.extractorKey.map { $0 != "Generic" } ?? false
        let input = media[0]
        let stamps = try Dictionary(
            uniqueKeysWithValues: downloaded.map { ($0, try FileStamp(of: $0, includingIdentity: true)) })
        @Sendable func finish(in directory: URL, context: ItemContext) async throws -> ItemResult {
            try await finishDownload(
                input, subtitles: subtitles, selection: selection, verified: verified,
                isPage: isPage, destination: destination, directory: directory, context: context)
        }
        do {
            return try await finish(in: directory, context: context)
        } catch EngineError.invalidInput(.unpreservedStreams(let streams)) {
            if let pendingDecision {
                try Task.checkCancellation()
                let retained = RetainedDownload(directory: directory, staging: context.staging)
                var work = WorkItem(inputs: downloaded, lane: .download) { context in
                    try await finish(in: retained.directory, context: context)
                }
                work.requiredInputStamps = stamps
                work.omittedStreams = Set(streams)
                pendingDecision(index, work)
            }
            throw EngineError.invalidInput(.unpreservedStreams(streams))
        }
    }

    private func finishDownload(
        _ input: URL, subtitles: [URL], selection: MediaDownloadSelection, verified: MediaSource, isPage: Bool,
        destination: URL, directory: URL, context: ItemContext
    ) async throws -> ItemResult {
        var output = input
        if selection.format != .source {
            context.phase(.converting)
            output = try await convert(output, selection: selection, directory: directory, context: context)
        }
        context.phase(.verifying)
        let base = Self.safeName(verified.title)
        var staged = [
            StagedFile(
                url: output, name: base + "." + output.pathExtension,
                check: .downloadedMedia(tools, duration: verified.duration))
        ]
        if let requested = selection.subtitle {
            guard subtitles.count == 1 else { throw EngineError.decodeFailed("Requested subtitle was not downloaded") }
            let subtitle = subtitles[0]
            try DownloadSubtitles.validate(subtitle)
            let sidecar: URL
            if subtitle.pathExtension == selection.subtitleFormat.rawValue {
                sidecar = subtitle
            } else {
                sidecar = directory.appending(path: "subtitle." + selection.subtitleFormat.rawValue)
                _ = try await MediaToolProcess().run(
                    executable: tools.ffmpeg,
                    arguments: ["-nostdin", "-v", "error", "-n"] + MediaInputPolicy.input(subtitle)
                        + ["-map", "0:s:0", "-progress", "pipe:1", sidecar.path],
                    directory: directory, tools: tools, captureOutput: false,
                    noProgressTimeout: StagedMediaFallback.transcodeNoProgressTimeout,
                    watchdogReset: .mediaTime(in: directory))
                try DownloadSubtitles.validate(sidecar)
            }
            staged.append(
                StagedFile(
                    url: sidecar, name: base + "." + requested.language + "." + selection.subtitleFormat.rawValue,
                    check: .text(.utf8)))
        }
        for file in staged { try FileOrigin.record(verified.webpageURL, isPage: isPage, onStagedFile: file.url) }
        try await staged[0].verifyDownload(in: destination, progress: { context.progress($0) })
        return .created(in: destination, outputs: staged)
    }

    static func parseDownloadProgress(_ line: String) -> (format: String, fraction: Double?)? {
        guard line.hasPrefix("MACEASE:") else { return nil }
        let fields = line.split(separator: ":", maxSplits: 6, omittingEmptySubsequences: false)
        func fraction(_ value: Substring, _ total: Substring) -> Double? {
            guard let count = UInt64(value), let size = UInt64(total), size > 0 else { return nil }
            return min(1, Double(count) / Double(size))
        }
        if fields.count == 4 { return (String(fields[1]), fraction(fields[2], fields[3])) }
        guard fields.count == 7, fields[1] == "V2" else { return nil }
        return (String(fields[6]), fraction(fields[2], fields[3]) ?? fraction(fields[4], fields[5]))
    }

    static func transferFilters(identifier: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: identifier)
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "&", with: "\\x26")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let live = "!is_live & id ~= '^" + escaped + "$' & live_status!=?is_live & live_status!=?is_upcoming"
        // Filters OR; uncertain roots defer to formats.
        return ["--match-filters", live + " & !has_drm", "--match-filters", live + " & has_drm = maybe"]
    }

    static func formatArguments(_ selection: MediaDownloadSelection) -> [String] {
        let selector = ["--format", formatSelector(selection)]
        // Height before site preference; portrait too.
        return selection.format.audioOnly ? selector : selector + ["--format-sort", "height", "--format-sort-force"]
    }

    /// yt-dlp 2026.12.12 fetches these without FFmpeg.
    static let fetchableProtocols: Set = [
        "bunnycdn", "f4m", "http", "http_dash_segments", "http_dash_segments_generator", "https", "ism", "m3u8",
        "m3u8_native", "soopvod",
    ]

    static func formatSelector(_ selection: MediaDownloadSelection) -> String {
        // Never uncertain DRM or FFmpeg-only streams.
        let clear = "[has_drm!=?maybe][protocol~='^(" + fetchableProtocols.sorted().joined(separator: "|") + ")$']"
        if selection.format.audioOnly { return "ba\(clear)/b\(clear)" }
        // Muxed renditions compete before adding audio.
        // Clear audio alone is the last resort.
        guard let height = selection.resolution else {
            return "bv*\(clear)+ba\(clear)/b\(clear)/bv*\(clear)/ba\(clear)"
        }
        let filter = clear + "[height=\(height)]"
        return "bv*\(filter)+ba\(clear)/b\(filter)/bv*\(filter)"
    }

    private func convert(_ input: URL, selection: MediaDownloadSelection, directory: URL, context: ItemContext)
        async throws -> URL
    {
        let stamp = try FileStamp(of: input, includingIdentity: true)
        if selection.format == .audio {
            let header = try await Self.probe(input, tools: tools, countPackets: false)
            if header.streams.count == 1, let stream = header.streams.first, stream.codecType == "audio" {
                let container = header.format?["format_name"]?.split(separator: ",").first
                let suffix: String?
                switch (stream.codecName, container) {
                case ("opus", "ogg"): suffix = "opus"
                case ("opus", _): suffix = nil
                case ("aac", "mov"), ("alac", "mov"): suffix = "m4a"
                default: return input
                }
                if let suffix {
                    if input.pathExtension == suffix { return input }
                    let renamed = input.deletingPathExtension().appendingPathExtension(suffix)
                    try FileManager.default.moveItem(at: input, to: renamed)
                    return renamed
                }
            }
        }
        let probe = try await Self.probe(input, tools: tools)
        let video = probe.streams.first { $0.codecType == "video" }?.codecName
        let audio = probe.streams.first { $0.codecType == "audio" }?.codecName
        if selection.format == .mp4 || selection.format == .webm {
            var omitted: [UnpreservedStream] = []
            if probe.streams.count(where: { $0.codecType == "video" }) > 1 { omitted.append(.video) }
            if probe.streams.count(where: { $0.codecType == "audio" }) > 1 { omitted.append(.audio) }
            if probe.streams.contains(where: { $0.codecType == "subtitle" }) { omitted.append(.subtitle) }
            if !omitted.isEmpty {
                guard Set(omitted).isSubset(of: context.omittedStreams) else {
                    throw EngineError.invalidInput(.unpreservedStreams(omitted))
                }
                context.warnStreamsOmitted(omitted)
            }
        }
        var suffix = selection.format.rawValue
        var arguments: [String] = []
        if selection.format.audioOnly { arguments += ["-map", "0:a:0"] }
        switch selection.format {
        case .mp4:
            arguments += [
                "-map", "0:v:0", "-map", "0:a:0?", "-c:v",
                ["h264", "hevc", "av1"].contains(video ?? "") ? "copy" : "h264_videotoolbox",
                "-c:a", ["aac", "alac", "mp3", "ac3", "eac3"].contains(audio ?? "") ? "copy" : "aac",
                "-movflags", "+faststart",
            ]
        case .mkv:
            arguments += ["-map", "0:v?", "-map", "0:a?", "-map", "0:s?", "-c", "copy"]
            let subtitles = probe.streams.filter { $0.codecType == "subtitle" }
            guard subtitles.allSatisfy({ Self.matroskaSubtitles.contains($0.codecName ?? "") }) else {
                throw EngineError.decodeFailed(Self.mkvSubtitleMessage)
            }
            // Matroska cannot carry MP4 timed text.
            for (position, subtitle) in subtitles.enumerated() where subtitle.codecName == "mov_text" {
                arguments += ["-c:s:\(position)", "srt"]
            }
        case .webm:
            arguments += [
                "-map", "0:v:0", "-map", "0:a:0?", "-c:v",
                ["vp8", "vp9", "av1"].contains(video ?? "") ? "copy" : "libvpx-vp9",
                "-c:a", ["opus", "vorbis"].contains(audio ?? "") ? "copy" : "libopus",
            ]
        case .m4a: arguments += ["-c:a", ["aac", "alac"].contains(audio ?? "") ? "copy" : "aac"]
        case .mp3: arguments += ["-c:a", audio == "mp3" ? "copy" : "libmp3lame"]
        case .wav: arguments += ["-c:a", audio?.hasPrefix("pcm_") == true ? "copy" : "pcm_s24le"]
        case .flac: arguments += ["-c:a", audio == "flac" ? "copy" : "flac"]
        case .audio:
            switch audio {
            case "aac", "alac": suffix = "m4a"
            case "mp3", "flac", "ac3", "eac3", "opus": suffix = audio ?? "mka"
            case "vorbis": suffix = "ogg"
            default:
                // Preserve codecs specific to their container.
                let container = probe.format?["format_name"]?.split(separator: ",").first.map(String.init) ?? ""
                switch container {
                case "mpegts": suffix = "ts"
                case "mov", "avi", "asf", "flv", "mpeg", "ogg", "caf", "aiff", "wav", "nut", "rm":
                    suffix = container
                default: suffix = "mka"
                }
            }
            arguments += ["-c:a", "copy"]
        case .source: return input
        }
        if selection.format == .mp4, !["h264", "hevc", "av1"].contains(video ?? "") {
            arguments += ["-q:v", ConversionQuality.h264, "-b:v", "0", "-pix_fmt", "yuv420p"]
        }
        if selection.format == .webm, !["vp8", "vp9", "av1"].contains(video ?? "") {
            arguments += ["-crf", ConversionQuality.vp9, "-b:v", "0"]
        }
        let requestedBitrate = selection.audioBitrate.map { "\($0)k" }
        if selection.format == .m4a, !["aac", "alac"].contains(audio ?? "") {
            arguments += ["-b:a", requestedBitrate ?? ConversionQuality.audioBitrate]
        }
        if selection.format == .mp3, audio != "mp3" {
            arguments += requestedBitrate.map { ["-b:a", $0] } ?? ["-q:a", ConversionQuality.mp3]
        }
        let output = directory.appending(path: "converted." + suffix)
        _ = try await Self.verifyRead(
            input, stamp: stamp, probe: probe, tools: tools, duration: selection.source.duration,
            progress: context.progress, conversion: arguments + [output.path], output: output)
        return output
    }

    @discardableResult static func verify(
        _ output: URL, tools: MediaDownloadTools, duration: Double? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> FileStamp {
        let stamp = try FileStamp(of: output, includingIdentity: true)
        let probe = try await probe(output, tools: tools)
        return try await verifyRead(
            output, stamp: stamp, probe: probe, tools: tools, duration: duration, progress: progress)
    }

    private static func verifyRead(
        _ input: URL, stamp: FileStamp, probe: Probe, tools: MediaDownloadTools, duration: Double?,
        progress: @escaping @Sendable (Double) -> Void, conversion: [String] = [], output: URL? = nil
    ) async throws -> FileStamp {
        var verified = stamp
        guard stamp.matchesIdentity(input.path) else { throw FileCommitter.Failure.changedSinceScan }
        do {
            try await decode(input, tools: tools, duration: duration, progress: progress, conversion: conversion)
        } catch let failure as EngineError {
            guard case .decodeFailed(let reason) = failure, reason != MediaToolProcess.timedOutMessage,
                probe.streams.filter({ $0.codecType == "video" }).count == 1,
                let video = probe.streams.first(where: { $0.codecType == "video" }), video.codecName == "h264",
                let index = video.index,
                try await DownloadedMediaRepair.removeEmptyH264Tail(
                    input, videoIndex: index, tools: tools,
                    verify: {
                        if let output, FileManager.default.fileExists(atPath: output.path) {
                            try FileManager.default.removeItem(at: output)
                        }
                        verified = try FileStamp(of: $0, includingIdentity: true)
                        try await decode(
                            $0, tools: tools, duration: duration, progress: progress, conversion: conversion)
                    })
            else { throw failure }
        }
        guard verified.matchesIdentity(input.path) else { throw FileCommitter.Failure.changedSinceScan }
        return verified
    }

    private static func decode(
        _ output: URL, tools: MediaDownloadTools, duration: Double?, progress: @escaping @Sendable (Double) -> Void,
        conversion: [String]
    ) async throws {
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-nostdin", "-v", "error", "-n", "-xerror", "-err_detect", "explode",
            ] + MediaInputPolicy.input(output) + [
                "-map", "0:v?", "-map", "0:a?", "-progress", "pipe:1", "-nostats", "-f", "null", "-",
            ] + conversion,
            directory: output.deletingLastPathComponent(), tools: tools, captureOutput: false,
            noProgressTimeout: StagedMediaFallback.transcodeNoProgressTimeout,
            watchdogReset: .mediaTime(in: output.deletingLastPathComponent())
        ) { line in
            guard line.hasPrefix("out_time_us="), let duration, duration > 0,
                let microseconds = Double(line.dropFirst("out_time_us=".count))
            else { return }
            progress(microseconds / ConversionQuality.microsecondsPerSecond / duration)
        }
    }

    private static func probe(_ output: URL, tools: MediaDownloadTools, countPackets: Bool = true) async throws -> Probe
    {
        let attributes = try output.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink == false else {
            throw EngineError.decodeFailed("Download output is unsafe or incomplete")
        }
        let result = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: ["-v", "error"] + (countPackets ? ["-count_packets"] : []) + [
                "-show_entries",
                "stream=index,codec_type,codec_name,nb_read_packets:format=format_name",
                "-of", "json",
            ] + MediaInputPolicy.input(output),
            directory: output.deletingLastPathComponent(), tools: tools)
        let probe = try JSONDecoder().decode(Probe.self, from: result.stdout)
        if countPackets {
            let streams = probe.streams.filter { ["video", "audio"].contains($0.codecType) }
            guard !streams.isEmpty, streams.allSatisfy({ (Int($0.packets ?? "") ?? 0) > 0 }) else {
                throw EngineError.decodeFailed("Downloaded media has no valid packets")
            }
        }
        return probe
    }

    private func outputs(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        ).filter {
            guard $0.lastPathComponent.hasPrefix("download.") else { return false }
            let values = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                $0.resolvingSymlinksInPath().deletingLastPathComponent() == directory.resolvingSymlinksInPath(),
                !$0.lastPathComponent.contains(".part"), !$0.lastPathComponent.contains(".ytdl")
            else {
                throw EngineError.decodeFailed("Download output is unsafe or incomplete")
            }
            return true
        }
    }

    private func invoke(
        _ arguments: [String], directory: URL, captureOutput: Bool = true, keepsFailedOutput: Bool = false,
        playlistParents: [Int] = [], watchdogReset: MediaToolProcess.WatchdogReset = .output,
        line: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> MediaToolResult {
        return try await MediaToolProcess().run(
            executable: tools.python,
            arguments: Self.toolArguments(tools, metadata: keepsFailedOutput, playlistParents: playlistParents)
                + arguments,
            directory: directory, tools: tools, captureOutput: captureOutput,
            noProgressTimeout: StagedMediaFallback.transcodeNoProgressTimeout,
            watchdogReset: watchdogReset, keepsFailedOutput: keepsFailedOutput,
            line: line)
    }

    static func toolArguments(_ tools: MediaDownloadTools, metadata: Bool = false, playlistParents: [Int] = [])
        -> [String]
    {
        var launcher = PublicNetwork.pythonArguments(module: "yt_dlp")
        if metadata {
            launcher.append("macease-metadata")
        } else if !playlistParents.isEmpty {
            launcher += ["macease-nested", playlistParents.map(String.init).joined(separator: ",")]
        }
        return launcher + [
            "--ignore-config", "--no-plugin-dirs", "--no-update", "--no-cache-dir",
            "--no-remote-components", "--no-js-runtimes", "--js-runtimes", "quickjs:" + tools.quickJS.path,
            "--ffmpeg-location", tools.directory.path, "--socket-timeout", "30",
            // FFmpeg never fetches; its inputs are files.
            "--downloader", "native",
            // Regional restrictions stay final.
            "--xff", "never",
            // System proxies would hide the real destination.
            "--proxy", "",
        ]
    }

    static func safeName(_ title: String) -> String {
        let scalars = title.unicodeScalars.map { scalar -> String in
            CharacterSet.controlCharacters.contains(scalar) || "/:\\".unicodeScalars.contains(scalar)
                ? "_" : String(scalar)
        }.joined()
        let trimmed = scalars.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var bounded = ""
        for character in trimmed {
            guard bounded.utf8.count + String(character).utf8.count <= Limits.nameBytes else { break }
            bounded.append(character)
        }
        return bounded.isEmpty ? "Media" : bounded
    }

    private static func safeLanguage(_ language: String) -> Bool {
        !language.isEmpty && language.count <= Limits.languageCharacters
            && language.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || "-_".unicodeScalars.contains($0)
            }
    }

    private static func failureMessage(_ error: any Error) -> String {
        if case EngineError.invalidInput(.malformed(let message)) = error { return message }
        if case EngineError.decodeFailed(let message) = error { return message }
        return "Media could not be analyzed. The site may require login or be unsupported."
    }

    private struct Probe: Decodable {
        let format: [String: String]?
        let streams: [Stream]
        struct Stream: Decodable {
            let index: Int?
            let codecType: String
            let codecName: String?
            let packets: String?
            enum CodingKeys: String, CodingKey {
                case index, codecType = "codec_type", codecName = "codec_name", packets = "nb_read_packets"
            }
        }
    }

    private struct Metadata: Decodable {
        let exceededLimit: Bool?
        let type: String?
        let id: String?
        let title: String?
        let webpageURL: String?
        let duration: Double?
        let sectionStart: Double?
        let sectionEnd: Double?
        let entries: [Metadata?]?
        let playlistCount: Int?
        let playlistIndex: Int?
        let formats: [Format]?
        let height: Double?
        let width: Double?
        let ext: String?
        let subtitles: [String: [Track]]?
        let automaticCaptions: [String: [Track]]?
        let isLive: Bool?
        let liveStatus: String?
        let hasDRM: Protection?
        /// JSON `has_drm` before format selection.
        let pageDRM: String?
        let videoCodec: String?
        let audioCodec: String?
        let transport: String?
        let thumbnail: String?
        let extractorKey: String?
        enum CodingKeys: String, CodingKey {
            case exceededLimit = "macease_playlist_limit"
            case type = "_type", id, title, duration, entries, formats, subtitles, height, width, ext, thumbnail
            case sectionStart = "section_start", sectionEnd = "section_end"
            case extractorKey = "extractor_key"
            case videoCodec = "vcodec", audioCodec = "acodec", transport = "protocol"
            case webpageURL = "webpage_url", automaticCaptions = "automatic_captions"
            case isLive = "is_live", liveStatus = "live_status", hasDRM = "has_drm", pageDRM = "macease_page_drm"
            case playlistCount = "playlist_count", playlistIndex = "playlist_index"
        }
        struct Track: Decodable {
            let ext: String?
        }

        /// Languages with a WebVTT or SRT track.
        private static func savable(_ tracks: [String: [Track]]?) -> [String] {
            (tracks ?? [:]).filter { language, versions in
                MediaDownloader.safeLanguage(language) && versions.contains { ["vtt", "srt"].contains($0.ext) }
            }.map(\.key)
        }

        /// yt-dlp reports `true`, `false` or `"maybe"`.
        enum Protection: Decodable {
            case clear, protected, uncertain

            init(from decoder: any Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let flag = try? value.decode(Bool.self) {
                    self = flag ? .protected : .clear
                } else {
                    self = .uncertain
                }
            }
        }

        struct Format: Decodable {
            let height: Double?
            let width: Double?
            let ext: String?
            let hasDRM: Protection?
            let videoCodec: String?
            let audioCodec: String?
            let transport: String?
            enum CodingKeys: String, CodingKey {
                case height, width, ext, hasDRM = "has_drm", videoCodec = "vcodec", audioCodec = "acodec"
                case transport = "protocol"
            }
        }

        private static func thumbnailURL(_ text: String) -> URL? {
            guard text.utf8.count <= Limits.thumbnailURLBytes, let url = URL(string: text),
                MediaDownloader.isThumbnailURL(url)
            else { return nil }
            return url
        }

        /// Formats, or the root as one.
        private var renditions: [Format] {
            if let formats, !formats.isEmpty { return formats }
            return [
                Format(
                    height: height, width: width, ext: ext, hasDRM: hasDRM, videoCodec: videoCodec,
                    audioCodec: audioCodec, transport: transport)
            ]
        }

        func sources(fallback: URL) throws -> [MediaSource] {
            var remaining = Limits.selections
            let collected = try collect(
                fallback: fallback, requested: fallback, listPage: fallback, playlist: false, index: nil, parents: [],
                depth: 0,
                remaining: &remaining)
            if collected.sources.isEmpty, let skipped = collected.skipped { throw skipped }
            return collected.sources
        }

        /// Skips ineligible leaves; keeps first reason.
        private func collect(
            fallback: URL, requested: URL, listPage: URL, playlist: Bool, index: Int?, parents: [Int], depth: Int,
            remaining: inout Int
        ) throws -> (
            sources: [MediaSource], skipped: EngineError?
        ) {
            guard depth < Limits.playlistDepth else { throw EngineError.decodeFailed("Playlist nesting exceeds limit") }
            if let entries {
                guard entries.count <= remaining, (playlistCount ?? entries.count) <= Limits.selections else {
                    throw EngineError.decodeFailed("Playlist exceeds 512 entries")
                }
                remaining -= entries.count
                let parent = try MediaDownloader.validateURL(webpageURL ?? fallback.absoluteString)
                let groupPage = depth == 0 ? requested : (parent == fallback ? listPage : parent)
                let ancestors = groupPage == listPage ? parents + (index.map { [$0] } ?? []) : []
                let pages = entries.map {
                    $0.flatMap { try? MediaDownloader.validateURL($0.webpageURL ?? parent.absoluteString) }
                }
                let counts = pages.compactMap { $0 }.reduce(into: [URL: Int]()) { $0[$1, default: 0] += 1 }
                var found: [MediaSource] = []
                var skipped: EngineError?
                for (offset, entry) in entries.enumerated() {
                    guard let entry else { continue }
                    // Shared pages need the tool's index.
                    let shared = pages[offset].map { page in
                        page == parent || page == requested || counts[page, default: 0] > 1
                    }
                    let position = entry.playlistIndex.flatMap { $0 > 0 ? $0 : nil } ?? offset + 1
                    let child = try entry.collect(
                        fallback: parent, requested: requested, listPage: groupPage, playlist: true,
                        index: shared == true && type != "compat_list" ? position : nil, parents: ancestors,
                        depth: depth + 1, remaining: &remaining)
                    found += child.sources
                    skipped = skipped ?? child.skipped
                }
                return (found, skipped)
            }
            do {
                var item = try leaf(fallback: fallback, requested: listPage, playlist: playlist, index: index)
                if index != nil { item.playlistParents = parents }
                return ([item], nil)
            } catch let error as EngineError where playlist {
                return ([], error)
            }
        }

        private func leaf(fallback: URL, requested: URL, playlist: Bool, index: Int?) throws -> MediaSource {
            guard isLive != true, liveStatus != "is_live", liveStatus != "is_upcoming", hasDRM != .protected,
                pageDRM != "true"
            else {
                throw EngineError.decodeFailed("Live, upcoming and DRM-protected media are unsupported")
            }
            if (sectionStart ?? 0) > 0 || sectionEnd != nil {
                throw EngineError.decodeFailed(
                    "This clip selects part of a longer video; downloading a time range is unsupported")
            }
            let pageText = webpageURL ?? fallback.absoluteString
            let page = try MediaDownloader.validateURL(pageText)
            guard let id, !id.isEmpty, id.utf8.count <= Limits.sourceIDBytes, let title, !title.isEmpty,
                title.utf8.count <= Limits.titleBytes
            else {
                throw EngineError.decodeFailed("Media metadata is incomplete")
            }
            // Exclude storyboard and image-only renditions.
            let media = renditions.filter { !($0.videoCodec == "none" && $0.audioCodec == "none") }
            guard !media.isEmpty else {
                throw EngineError.decodeFailed("The selected format or resolution is unavailable")
            }
            let clear = media.filter { ($0.hasDRM ?? .clear) == .clear }
            guard !clear.isEmpty else { throw EngineError.decodeFailed("DRM-protected media is unsupported") }
            let usable = clear.filter { $0.transport.map(MediaDownloader.fetchableProtocols.contains) ?? true }
            guard !usable.isEmpty else { throw EngineError.decodeFailed(MediaToolProcess.streamOnlyMessage) }
            let heights = Set(
                usable.filter { $0.videoCodec != "none" }.compactMap(\.height).filter {
                    $0.isFinite && $0 > 0 && $0 <= Limits.maximumResolution
                }.map(Int.init))
            let dimensions = Set(
                usable.filter { $0.videoCodec != "none" }.map { ($0.width, $0.height) }
                    .compactMap { width, height -> MediaVideoDimensions? in
                        guard let width, let height, width.isFinite, height.isFinite,
                            width >= 1, height >= 1,
                            width <= Limits.maximumResolution, height <= Limits.maximumResolution
                        else { return nil }
                        return MediaVideoDimensions(width: Int(width), height: Int(height))
                    })
            let authored = Self.savable(subtitles).map { MediaSubtitle(language: $0, automatic: false) }
            let automatic = Self.savable(automaticCaptions).map { MediaSubtitle(language: $0, automatic: true) }
            let extensions = Set(
                usable.filter { $0.videoCodec != "none" || $0.audioCodec != "none" }.compactMap(\.ext).filter {
                    $0.count <= 16 && $0.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains)
                })
            return MediaSource(
                id: page.absoluteString + "#" + id, webpageURL: page, title: title,
                duration: duration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil },
                resolutions: heights.sorted(by: >),
                subtitles: (authored + automatic).sorted {
                    ($0.language, $0.automatic ? 1 : 0) < ($1.language, $1.automatic ? 1 : 0)
                }, isPlaylistEntry: playlist, availableFormats: extensions.sorted(), playlistIndex: index,
                videoDimensions: dimensions.sorted { ($0.height, $0.width) > ($1.height, $1.width) },
                thumbnailURL: thumbnail.flatMap(Self.thumbnailURL), requestedPage: requested)
        }
    }
}
