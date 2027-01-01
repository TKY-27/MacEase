import Darwin
import Formats
import Foundation
import ImageIO
import MenuCatalog
import Synchronization
import os

public struct MediaDownloader: Sendable {
    private static let timing = OSSignposter(subsystem: "io.github.tky27.MacEase", category: "Downloads")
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
        static let videoToolbox = "82"
        static let vp9 = "24"
        static let audioBitrate = "256k"
        static let mp3 = "0"
        static let microsecondsPerSecond = 1_000_000.0
    }
    private actor PlaylistRefresh {
        typealias Snapshot = (entries: [String: MediaSource], missing: any Error)
        private var pages: [URL: Task<Snapshot, Error>] = [:]
        private let selected: [URL: Set<String>]

        init(_ selections: [MediaDownloadSelection]) {
            selected = selections.reduce(into: [:]) { pages, selection in
                let source = selection.source
                if source.playlistIndex != nil {
                    pages[source.resolverPage, default: []].insert(source.id)
                }
            }
        }

        static func transient(_ error: any Error) -> Bool {
            guard case EngineError.decodeFailed(let reason) = error else { return false }
            return reason == MediaToolProcess.networkMessage || reason == MediaToolProcess.timedOutMessage
        }

        func entries(for page: URL, downloader: MediaDownloader) async throws -> Snapshot {
            try Task.checkCancellation()
            if let active = pages[page] { return try await active.value }
            let ids = selected[page, default: []]
            let task = Task<Snapshot, Error> {
                var entries: [String: MediaSource] = [:]
                for attempt in 0...1 {
                    try Task.checkCancellation()
                    do {
                        let result = try await downloader.metadata(page, refreshing: true)
                        // Keep the first position per refresh.
                        for source in result.sources.reversed() where ids.contains(source.id) {
                            entries[source.id] = source
                        }
                        guard entries.count < ids.count, let failure = result.failure, Self.transient(failure) else {
                            break
                        }
                        throw failure
                    } catch {
                        if attempt == 0 && Self.transient(error) { continue }
                        if error is CancellationError || entries.isEmpty { throw error }
                        return (entries, error)
                    }
                }
                return (entries, EngineError.decodeFailed(MediaDownloader.missingMediaMessage))
            }
            pages[page] = task
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        }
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
    static let videoRangesMessage = "The selected ranges could not be saved from this video"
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
        var requested = Set<URL>()
        let pages = urls.map { (try? Self.validateURL($0.absoluteString)) ?? $0 }.filter {
            requested.insert($0).inserted
        }
        guard !pages.isEmpty, pages.count <= Self.inputLimit else { throw EngineError.invalidInput(.emptyInput) }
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
            let sources = try await images ? [GalleryDownloader(tools: tools).analyze(url)] : metadata(url).sources
            guard !sources.isEmpty else { throw EngineError.decodeFailed(MediaToolProcess.missingMediaMessage) }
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
        let playlists = PlaylistRefresh(request.selections)
        let selections = try request.selections.enumerated().map { index, selection in
            _ = try Self.validateURL(selection.source.webpageURL.absoluteString)
            _ = try Self.validateURL(selection.source.requestedPage.absoluteString)
            if !selection.videoRanges.isEmpty {
                guard selection.format == .mp4, selection.source.galleryCount == nil, selection.subtitle == nil,
                    MediaDownloadSelection.validVideoRanges(selection.videoRanges, duration: selection.source.duration)
                else { throw EngineError.invalidInput(.invalidNumericParameter) }
            }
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
                guard selection.format.supportedAudioBitrates.contains(bitrate)
                else { throw EngineError.invalidInput(.invalidNumericParameter) }
            }
            if let subtitle = selection.subtitle {
                guard selection.source.subtitles.contains(subtitle), Self.safeLanguage(subtitle.language) else {
                    throw EngineError.invalidInput(.malformed("Subtitle language is unavailable"))
                }
            }
            return WorkItem(inputs: [], lane: .download) { context in
                try await download(
                    request, context: context, index: index, playlists: playlists,
                    pendingDecision: pendingDecision)
            }
        }
        return Batch(operation: .folderDownloadMedia, items: selections)
    }

    static let analysisOptions = [
        // One extra entry reveals an unreported total.
        "--quiet", "--simulate", "--skip-download", "--format", "macease-analysis-0", "--no-flat-playlist",
        "--playlist-end",
        String(Limits.selections + 1),
        // The chosen format overwrites the page's value.
        "--parse-metadata", "%(has_drm)j:(?P<macease_page_drm>.+)",
    ]

    private func metadata(_ input: URL, refreshing: Bool = false) async throws -> (
        sources: [MediaSource], failure: EngineError?
    ) {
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
        let failure = result.failure?.legacyEngineError
        // An unavailable child leaves a null entry.
        if let failure {
            guard ["playlist", "multi_video", "compat_list"].contains(decoded.type), let entries = decoded.entries,
                (decoded.playlistCount ?? entries.count) == entries.count
            else { throw failure }
        }
        let sources = try decoded.sources(fallback: page, refreshFailure: refreshing ? failure : nil)
        if sources.isEmpty, let failure { throw failure }
        return (sources, failure)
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
        def fetch(url):
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _HTTPSOnly)
            with opener.open(url, timeout=\(thumbnailStallSeconds)) as response:
                if response.status != 200:
                    raise ValueError('Thumbnail is unavailable')
                return response.read(\(thumbnailBytes + 1))
        def optional(url):
            try:
                image = fetch(url)
                return image if len(image) <= \(thumbnailBytes) else b''
            except (OSError, ValueError, http.client.HTTPException):
                return b''
        if len(sys.argv) == 2:
            sys.stdout.buffer.write(fetch(sys.argv[1]))
        else:
            import http.client
            from concurrent.futures import ThreadPoolExecutor, as_completed
            with ThreadPoolExecutor(max_workers=4) as pool:
                tasks = {pool.submit(optional, url): i for i, url in enumerate(sys.argv[1:])}
                for task in as_completed(tasks):
                    image = task.result()
                    sys.stdout.buffer.write(bytes([tasks[task]]) + len(image).to_bytes(4, 'big'))
                    sys.stdout.buffer.write(image)
                    sys.stdout.buffer.flush()
        """

    static func isThumbnailURL(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= Limits.thumbnailURLBytes,
            url.scheme?.lowercased() == "https", let host = url.host(), url.user == nil, url.password == nil
        else { return false }
        return !PublicNetwork.isLiteralNonPublic(host)
    }

    /// Fetched only after an explicit analysis.
    public func thumbnail(at url: URL) async throws -> CGImage {
        let bytes = try await thumbnailData([url])
        guard bytes.count <= Self.thumbnailBytes else {
            throw EngineError.decodeFailed("Thumbnail is too large")
        }
        return try Self.thumbnailImage(from: bytes)
    }

    public func thumbnails(
        at urls: [URL], onResult: @Sendable (URL, CGImage?) async -> Void = { _, _ in }
    ) async throws -> [URL: CGImage] {
        guard urls.count <= 4 else { throw EngineError.invalidInput(.invalidNumericParameter) }
        let urls = urls.filter { $0.absoluteString.utf8.count <= Limits.thumbnailURLBytes }
        guard !urls.isEmpty else { return [:] }
        if let url = urls.first, urls.count == 1 {
            let image = try await thumbnail(at: url)
            try Task.checkCancellation()
            await onResult(url, image)
            return [url: image]
        }
        let (stream, output) = AsyncStream.makeStream(of: Data.self)
        async let completed = thumbnailData(urls, output: output)
        let invalid = EngineError.decodeFailed("Invalid thumbnail batch")
        var bytes = Data()
        var pending = Set(urls.indices)
        var images: [URL: CGImage] = [:]
        for await chunk in stream {
            bytes.append(chunk)
            while bytes.count >= 5, let first = bytes.first {
                try Task.checkCancellation()
                let index = Int(first)
                let count = bytes.dropFirst().prefix(4).reduce(0) { $0 << 8 | Int($1) }
                guard pending.contains(index), count <= Self.thumbnailBytes else { throw invalid }
                guard bytes.count >= count + 5 else { break }
                pending.remove(index)
                bytes.removeFirst(5)
                let image = count > 0 ? try? Self.thumbnailImage(from: bytes.prefix(count)) : nil
                bytes.removeFirst(count)
                if let image { images[urls[index]] = image }
                await onResult(urls[index], image)
            }
        }
        try Task.checkCancellation()
        do {
            _ = try await completed
        } catch EngineError.decodeFailed(MediaToolProcess.timedOutMessage) where !images.isEmpty {
            return images
        }
        guard pending.isEmpty, bytes.isEmpty else { throw invalid }
        return images
    }

    private func thumbnailData(_ urls: [URL], output: AsyncStream<Data>.Continuation? = nil) async throws -> Data {
        defer { output?.finish() }
        guard urls.allSatisfy(Self.isThumbnailURL) else {
            throw EngineError.invalidInput(.malformed("Thumbnail URL must be public HTTPS"))
        }
        let directory = FileManager.default.temporaryDirectory.appending(
            path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        // No watchdog reset: a total limit.
        let result = try await MediaToolProcess(output: output).run(
            executable: tools.python,
            arguments: ["-I", "-B", "-c", PublicNetwork.pythonGuard + Self.thumbnailFetch] + urls.map(\.absoluteString),
            directory: directory, tools: tools, noProgressTimeout: Self.thumbnailTotal)
        return result.stdout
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
        _ request: MediaDownloadRequest, context: ItemContext, index: Int,
        playlists: PlaylistRefresh, pendingDecision: (@Sendable (Int, WorkItem) -> Void)?
    ) async throws
        -> ItemResult
    {
        let selection = request.selections[index]
        let destination = request.destination
        if selection.source.galleryCount != nil {
            return try await GalleryDownloader(tools: tools).download(
                selection, destination: destination, context: context)
        }
        var source = selection.source
        // Shared pages need a fresh entry index.
        if source.playlistIndex != nil {
            let fresh = try await playlists.entries(for: source.resolverPage, downloader: self)
            try Task.checkCancellation()
            guard let matched = fresh.entries[source.id] else { throw fresh.missing }
            source = matched
            if let height = selection.resolution, !source.resolutions.contains(height) {
                throw EngineError.decodeFailed(Self.missingResolutionMessage)
            }
            if let subtitle = selection.subtitle, !source.subtitles.contains(subtitle) {
                throw EngineError.decodeFailed(Self.missingSubtitleMessage)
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
                "--print-to-file",
                "after_move:{id,title,webpage_url,duration,section_start,section_end,"
                    + "extractor_key,ext,macease_components}",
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
                // yt-dlp matches languages case-insensitively by default.
                "--sub-langs", "(?-i:^" + NSRegularExpression.escapedPattern(for: subtitle.language) + "$)",
                "--sub-format", "vtt/srt/best",
            ]
        }
        arguments += ["--", source.resolverPage.absoluteString]
        let measurement = Mutex((format: "", postprocessing: false))
        _ = try await invoke(
            arguments, directory: directory, captureOutput: false, source: source,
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
            throw EngineError.decodeFailed(Self.missingMediaMessage)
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
            throw EngineError.decodeFailed(Self.missingMediaMessage)
        }
        let downloaded = try outputs(in: directory)
        let subtitles = downloaded.filter { ["srt", "vtt"].contains($0.pathExtension) }
        let media = downloaded.filter { !["srt", "vtt"].contains($0.pathExtension) }
        let input: URL
        let donor: URL?
        if let components = fetched.components {
            guard !selection.format.audioOnly, components.count == 2, media.count == 2,
                let video = media.first(where: { $0.lastPathComponent == components[0] }),
                let audio = media.first(where: { $0.lastPathComponent == components[1] }), video != audio
            else { throw EngineError.decodeFailed("Download output is unsafe or incomplete") }
            input = video
            donor = audio
        } else {
            guard media.count == 1 else { throw EngineError.decodeFailed("Download did not produce one media file") }
            input = media[0]
            donor = nil
        }
        let isPage = fetched.extractorKey.map { $0 != "Generic" } ?? false
        let stamps = try Dictionary(
            uniqueKeysWithValues: downloaded.map { ($0, try FileStamp(of: $0, includingIdentity: true)) })
        @Sendable func finish(in directory: URL, context: ItemContext) async throws -> ItemResult {
            try await finishDownload(
                input, donor: donor, mergeExtension: fetched.ext, subtitles: subtitles, request: request, index: index,
                verified: verified, isPage: isPage, directory: directory, context: context)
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
        _ input: URL, donor: URL?, mergeExtension: String?, subtitles: [URL], request: MediaDownloadRequest, index: Int,
        verified: MediaSource, isPage: Bool, directory: URL, context: ItemContext
    ) async throws -> ItemResult {
        try await context.beginDownloadProcessing()
        let selection = request.selections[index]
        let destination = request.destination
        let base = Self.safeName(selection.customName ?? verified.title)
        func verifyOutput(_ output: URL, preserveQuickTimeTags: Bool, counted: CountedInput?) async throws
            -> (StagedFile, Probe)
        {
            let interval = Self.timing.beginInterval("Verify", id: Self.timing.makeSignpostID())
            defer { Self.timing.endInterval("Verify", interval) }
            context.phase(.verifying)
            let duration =
                selection.videoRanges.isEmpty
                ? verified.duration : MediaDownloadSelection.duration(of: selection.videoRanges)
            var file = StagedFile(
                url: output, name: base + "." + output.pathExtension,
                check: .downloadedMedia(tools, duration: duration))
            try FileOrigin.record(verified.webpageURL, isPage: isPage, onStagedFile: output)
            guard
                let header = try await file.verifyDownload(
                    in: destination, preserveQuickTimeTags: preserveQuickTimeTags, counted: counted,
                    progress: context.progress)
            else { throw EngineError.decodeFailed("Media metadata is incomplete") }
            return (file, header)
        }
        let (media, header) = try await convert(
            input, donor: donor, mergeExtension: mergeExtension, selection: selection, directory: directory,
            context: context, verifyOutput: verifyOutput)
        var staged = [media]
        if let suffix = selection.subtitleSuffix {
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
            try FileOrigin.record(verified.webpageURL, isPage: isPage, onStagedFile: sidecar)
            staged.append(StagedFile(url: sidecar, name: base + suffix, check: .text(.utf8)))
        }
        let video = header.primaryVideo
        let receipt = MediaDownloadReceipt(
            dimensions: video?.dimensions, videoCodec: video?.codecName,
            audioCodec: header.streams.first { $0.codecType == "audio" }?.codecName)
        request.receipts.withLock { $0[index] = receipt }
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
        let mode = selection.format.audioOnly ? "audio" : "video"
        return ["--format", "macease-\(mode)-\(selection.resolution ?? 0)"]
    }

    /// yt-dlp 2026.12.12 fetches these without FFmpeg.
    static let fetchableProtocols: Set = [
        "bunnycdn", "f4m", "http", "http_dash_segments", "http_dash_segments_generator", "https", "ism", "m3u8",
        "m3u8_native", "soopvod",
    ]

    struct MovieFile {
        let file: FileHandle
        let bounds: Range<UInt64>
        let siblingLimit: Int
        let invalid = EngineError.decodeFailed("The audio track headers are incomplete")

        init(_ staged: URL, stamp: FileStamp, writable: Bool = false) throws {
            let mode = writable ? O_RDWR : O_RDONLY
            let descriptor = open(staged.path, mode | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var status = stat()
            guard fstat(descriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_nlink == 1,
                FileStamp(fileStatus: status, includingIdentity: true) == stamp
            else { throw FileCommitter.Failure.changedSinceScan }
            bounds = 0..<UInt64(status.st_size)
            // Bound speculative reads only.
            siblingLimit = writable ? .max : 64
        }

        func read(at offset: UInt64, count: Int) throws -> Data {
            try file.seek(toOffset: offset)
            guard let bytes = try file.readChunk(upToCount: count), bytes.count == count else { throw invalid }
            return bytes
        }
        func box(_ name: String, in parent: Range<UInt64>, firstOnly: Bool = false) throws -> Range<UInt64>? {
            var offset = parent.lowerBound
            var budget = siblingLimit
            while offset < parent.upperBound {
                try Task.checkCancellation()
                guard budget > 0 else { throw invalid }
                budget -= 1
                let remaining = parent.upperBound - offset
                guard remaining >= 8 else { throw invalid }
                let header = try read(at: offset, count: 8)
                var length = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                let prefix: UInt64 = length == 1 ? 16 : 8
                if length == 1 {
                    guard remaining >= prefix else { throw invalid }
                    length = try read(at: offset + 8, count: 8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                } else if length == 0 {
                    length = remaining
                }
                guard length >= prefix, length <= remaining else { throw invalid }
                if header.suffix(4).elementsEqual(name.utf8) { return (offset + prefix)..<(offset + length) }
                if firstOnly { return nil }
                offset += length
            }
            return nil
        }

        func isProgressiveMP4(tracks: Int) throws -> Bool {
            guard let type = try box("ftyp", in: bounds, firstOnly: true), type.count >= 8,
                ["isom", "mp41", "mp42"].contains(
                    String(decoding: try read(at: type.lowerBound, count: 4), as: UTF8.self)),
                let movie = try box("moov", in: type.upperBound..<bounds.upperBound, firstOnly: true)
            else { return false }
            let free = try box("free", in: movie.upperBound..<bounds.upperBound, firstOnly: true)
            let start = free?.upperBound ?? movie.upperBound
            guard let media = try box("mdat", in: start..<bounds.upperBound, firstOnly: true),
                !media.isEmpty, media.upperBound == bounds.upperBound,
                try box("mvex", in: movie) == nil, try box("rmra", in: movie) == nil
            else { return false }

            // Exactly one self-contained url entry per track.
            let local = Data([0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 12]) + Data("url ".utf8) + Data([0, 0, 0, 1])
            func unique(_ name: String, in parent: Range<UInt64>) throws -> Range<UInt64>? {
                guard let child = try box(name, in: parent),
                    try box(name, in: child.upperBound..<parent.upperBound) == nil
                else { return nil }
                return child
            }
            var offset = movie.lowerBound
            for _ in 0..<tracks {
                guard let track = try box("trak", in: offset..<movie.upperBound),
                    let info = try unique("mdia", in: track), let mediaInfo = try unique("minf", in: info),
                    let dataInfo = try unique("dinf", in: mediaInfo), let refs = try unique("dref", in: dataInfo),
                    refs.count == local.count, try read(at: refs.lowerBound, count: local.count) == local
                else { return false }
                offset = track.upperBound
            }
            return try box("trak", in: offset..<movie.upperBound) == nil
        }
    }

    // Remuxing loses cover art or QuickTime tags.
    private static func normalizeQuickTimeAudio(_ staged: URL, stamp: FileStamp, audioCount: Int) throws {
        let movieFile = try MovieFile(staged, stamp: stamp, writable: true)
        let file = movieFile.file
        guard let movie = try movieFile.box("moov", in: movieFile.bounds) else { throw movieFile.invalid }
        var start = movie.lowerBound
        var flags: [UInt64] = []
        while let track = try movieFile.box("trak", in: start..<movie.upperBound) {
            start = track.upperBound
            guard let media = try movieFile.box("mdia", in: track), let handler = try movieFile.box("hdlr", in: media),
                handler.count >= 12
            else { throw movieFile.invalid }
            guard try movieFile.read(at: handler.lowerBound + 8, count: 4).elementsEqual("soun".utf8) else { continue }
            guard flags.count < audioCount, let header = try movieFile.box("tkhd", in: track), header.count >= 4 else {
                throw movieFile.invalid
            }
            flags.append(header.lowerBound + 3)
        }
        guard flags.count == audioCount else { throw movieFile.invalid }
        guard stamp.matchesIdentity(staged.path) else { throw FileCommitter.Failure.changedSinceScan }
        // Only change the track_enabled bit.
        for (index, offset) in flags.enumerated() {
            let byte = try movieFile.read(at: offset, count: 1)[0]
            try file.seek(toOffset: offset)
            try file.write(contentsOf: [index == 0 ? byte | 1 : byte & ~1])
        }
        try file.close()
    }

    struct CountedInput: Sendable {
        fileprivate let stamp: FileStamp
        fileprivate let header: Probe
        fileprivate let fastStart: Bool
    }

    private static let movAudio = ["aac", "alac", "pcm_s16le", "pcm_s16be", "pcm_s24le", "pcm_s24be"]
    private static let aiffPCM = ["pcm_s8", "pcm_s16be", "pcm_s24be", "pcm_s32be"]

    // Wrapped chunk sizes can decode successfully.
    private static func verifyAIFF(_ output: URL, stamp: FileStamp) throws {
        let file = try MovieFile(output, stamp: stamp)
        let length = file.bounds.upperBound
        let incomplete = EngineError.decodeFailed("Media metadata is incomplete")
        guard length >= 12, length <= UInt32.max else { throw incomplete }
        let form = try file.read(at: 0, count: 12)
        guard form.prefix(4).elementsEqual("FORM".utf8),
            form[4..<8].reduce(UInt64(0), { $0 << 8 | UInt64($1) }) == length - 8,
            form.suffix(4).elementsEqual("AIFF".utf8) || form.suffix(4).elementsEqual("AIFC".utf8)
        else { throw incomplete }
        var offset: UInt64 = 12
        var expected: UInt64?
        var sound: UInt64?
        while offset < length {
            try Task.checkCancellation()
            guard length - offset >= 8 else { throw incomplete }
            let header = try file.read(at: offset, count: 8)
            let size = header.suffix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            offset += 8
            guard size <= length - offset else { throw incomplete }
            if header.prefix(4).elementsEqual("COMM".utf8) {
                guard expected == nil, size >= 18 else { throw incomplete }
                let common = try file.read(at: offset, count: 8)
                let channels = common.prefix(2).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                let frames = common[2..<6].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                let bits = common.suffix(2).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard channels > 0, frames > 0, (1...32).contains(bits) else { throw incomplete }
                expected = frames * channels * ((bits + 7) / 8)
            } else if header.prefix(4).elementsEqual("SSND".utf8) {
                guard sound == nil, size >= 8 else { throw incomplete }
                let skip = try file.read(at: offset, count: 4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard skip <= size - 8 else { throw incomplete }
                sound = size - 8 - skip
            }
            offset += size + size % 2
        }
        guard offset == length, let expected, expected == sound else { throw incomplete }
    }

    private func convert(
        _ input: URL, donor: URL?, mergeExtension: String?, selection: MediaDownloadSelection, directory: URL,
        context: ItemContext, verifyOutput verify: (URL, Bool, CountedInput?) async throws -> (StagedFile, Probe)
    ) async throws -> (StagedFile, Probe) {
        func verifyOutput(_ output: URL, preserving original: Probe? = nil) async throws -> (StagedFile, Probe) {
            let (file, saved) = try await verify(output, original?.container == "mov", nil)
            guard let original else { return (file, saved) }
            guard !saved.needsAudioDefault,
                saved.streams.map(\.codecType) == original.streams.map(\.codecType),
                saved.streams.map(\.attachedPicture) == original.streams.map(\.attachedPicture),
                saved.chapters?.count == original.chapters?.count
            else { throw EngineError.decodeFailed("The remuxed media is incomplete") }
            return (file, saved)
        }
        let stamp = try FileStamp(of: input, includingIdentity: true)
        let donorStamp = try donor.map { try FileStamp(of: $0, includingIdentity: true) }
        let probe: Probe
        let donorProbe: Probe?
        if let donor {
            async let soundtrack = Self.probe(donor, tools: tools)
            probe = try await Self.probe(input, tools: tools)
            donorProbe = try await soundtrack
        } else {
            probe = try await Self.probe(input, tools: tools)
            donorProbe = nil
        }
        let counted = CountedInput(stamp: stamp, header: probe, fastStart: selection.format == .mp4)
        let singleSource = selection.format == .source && donor == nil
        var suffix = selection.format.rawValue
        if singleSource {
            guard probe.needsAudioDefault else { return try await verify(input, false, counted) }
            let original = input.pathExtension.lowercased()
            switch probe.container {
            case "mov":
                if original == "mov" || probe.streams.contains(where: { $0.codecTag == "tmcd" }) {
                    suffix = "mov"
                } else {
                    suffix = original == "m4v" ? "m4v" : "mp4"
                }
                context.phase(.converting)
                try Self.normalizeQuickTimeAudio(
                    input, stamp: stamp, audioCount: probe.streams.count { $0.codecType == "audio" })
                let output = directory.appending(path: "converted." + suffix)
                try FileManager.default.moveItem(at: input, to: output)
                return try await verifyOutput(output, preserving: probe)
            case "matroska":
                // FFmpeg cannot copy arbitrary private tracks.
                if probe.streams.contains(where: { $0.codecType == "data" && $0.codecTag != "tmcd" }) {
                    return try await verify(input, false, counted)
                }
                suffix = original == "webm" ? "webm" : "mkv"
            // Transport streams use program order for playback.
            default: return try await verify(input, false, counted)
            }
        }
        context.phase(.converting)
        if selection.format.audioOnly, donor == nil, probe.streams.count == 1,
            let stream = probe.streams.first, stream.codecType == "audio"
        {
            let keepAs: String?
            switch (selection.format, stream.codecName, probe.container) {
            case (.audio, "opus", "ogg"), (.opus, "opus", "ogg"): keepAs = "opus"
            case (.audio, "opus", _): keepAs = nil
            case (.audio, "aac", "mov"), (.audio, "alac", "mov"): keepAs = "m4a"
            case (.audio, _, _): keepAs = input.pathExtension
            case (.m4a, "aac", "mov"), (.m4a, "alac", "mov"), (.mp3, "mp3", "mp3"), (.flac, "flac", "flac"):
                keepAs = selection.format.rawValue
            case (.aiff, let codec?, "aiff") where Self.aiffPCM.contains(codec): keepAs = "aiff"
            case (.wav, let codec?, "wav") where codec.hasPrefix("pcm_"): keepAs = "wav"
            default: keepAs = nil
            }
            if let keepAs {
                if input.pathExtension == keepAs { return try await verify(input, false, counted) }
                let renamed = input.deletingPathExtension().appendingPathExtension(keepAs)
                try FileManager.default.moveItem(at: input, to: renamed)
                return try await verify(renamed, false, counted)
            }
        }
        let videoStream = probe.primaryVideo
        let video = videoStream?.codecName
        var losses = probe.unmappedKinds
        var chapterSource: Int? = probe.hasChapters ? 0 : nil
        var donorStreams: [Probe.Stream] = []
        if let donorProbe {
            donorStreams = donorProbe.streams
            losses.formUnion(donorProbe.unmappedKinds)
            // FFmpeg copies one chapter table only.
            if donorProbe.hasChapters {
                if chapterSource == nil { chapterSource = 1 } else { losses.insert(.chapter) }
            }
            guard videoStream != nil, donorStreams.contains(where: { $0.codecType == "audio" }) else {
                throw EngineError.decodeFailed("The selected format or resolution is unavailable")
            }
            // Only the donor's picture is superseded.
            if let redundant = donorStreams.firstIndex(where: { $0.codecType == "video" && !$0.attachedPicture }) {
                donorStreams.remove(at: redundant)
            }
        }
        let streams = probe.streams + donorStreams
        let audioStream = (donor == nil ? probe.streams : donorStreams).first { $0.codecType == "audio" }
        let audio = audioStream?.codecName
        let firstAudio = donor == nil ? "0:a:0?" : "1:a:0"
        if selection.format.audioOnly, !probe.streams.contains(where: { $0.codecType == "audio" }) {
            throw EngineError.decodeFailed(Self.noAudioMessage)
        }
        var extra = Set<UnpreservedStream>()
        if streams.count(where: { $0.codecType == "video" && !$0.attachedPicture }) > 1 { extra.insert(.video) }
        if streams.count(where: { $0.codecType == "audio" }) > 1 { extra.insert(.audio) }
        for stream in streams where stream.codecType == "subtitle" { extra.insert(stream.subtitleKind) }
        if streams.contains(where: { $0.codecType == "attachment" || $0.attachedPicture }) {
            extra.insert(.attachment)
        }
        if [.mp4, .mov, .webm].contains(selection.format) { losses.formUnion(extra) }
        var arguments: [String] = []
        var ranges = selection.videoRanges
        if selection.format.audioOnly { arguments += ["-map", "0:a:0"] }
        switch selection.format {
        case .mp4:
            guard let videoStream else {
                throw EngineError.decodeFailed("The selected format or resolution is unavailable")
            }
            if let last = ranges.last {
                guard let duration = (videoStream.duration ?? probe.format?.duration).flatMap(Double.init),
                    duration.isFinite, duration > last.lowerBound
                else { throw EngineError.decodeFailed(Self.videoRangesMessage) }
                // Some extractors round to whole seconds.
                if last.upperBound == selection.source.duration, abs(duration - last.upperBound) <= 0.5 {
                    ranges[ranges.count - 1] = last.lowerBound..<duration
                }
                guard MediaDownloadSelection.validVideoRanges(ranges, duration: duration) else {
                    throw EngineError.decodeFailed(Self.videoRangesMessage)
                }
                if let soundDuration = audioStream?.duration.flatMap(Double.init),
                    let end = ranges.last?.upperBound, soundDuration + 0.05 < end
                {
                    throw EngineError.decodeFailed(Self.videoRangesMessage)
                }
                if chapterSource != nil { losses.insert(.chapter) }
                chapterSource = nil
                arguments += Self.videoRangeArguments(
                    ranges, audioInput: audioStream == nil ? nil : (donor == nil ? 0 : 1))
                arguments += videoStream.mp4Arguments(editing: true)
            } else {
                if donor == nil, losses.isEmpty, input.pathExtension == "mp4", probe.canKeepMP4,
                    (try? MovieFile(input, stamp: stamp).isProgressiveMP4(tracks: streams.count)) == true,
                    (try? await UntrustedMediaAsset.rejectExternalReferences(in: input)) != nil
                {
                    return try await verify(input, true, counted)
                }
                try Task.checkCancellation()
                arguments += ["-map", "0:V:0", "-map", firstAudio]
                arguments += videoStream.mp4Arguments(editing: false)
                if ["aac", "alac", "mp3", "ac3", "eac3"].contains(audio ?? "") {
                    arguments += ["-c:a", "copy"]
                } else {
                    arguments += ["-c:a", "aac", "-b:a", ConversionQuality.audioBitrate]
                }
            }
        case .mov:
            guard let videoStream else {
                throw EngineError.decodeFailed("The selected format or resolution is unavailable")
            }
            arguments += ["-map", "0:V:0", "-map", firstAudio]
            if video == "hevc", try await hasStableHEVCParameters(in: input) {
                arguments += ["-c:v", "copy", "-tag:v", "hvc1"]
                if videoStream.codecTag != "hvc1" { arguments += ["-bsf:v", "hevc_mp4toannexb"] }
            } else if video == "h264" || video == "prores" {
                arguments += ["-c:v", "copy"]
            } else {
                arguments += videoStream.encodedVideoArguments(editing: false)
            }
            if Self.movAudio.contains(audio ?? "") {
                arguments += ["-c:a", "copy"]
            } else {
                arguments += ["-c:a", "aac", "-b:a", ConversionQuality.audioBitrate]
            }
        case .source where singleSource:
            arguments += ["-map", "0", "-map_metadata", "0", "-c", "copy"]
            losses = []
        case .source, .mkv:
            if selection.format == .source {
                if extra.isEmpty, let mergeExtension, ["mp4", "webm"].contains(mergeExtension) {
                    suffix = mergeExtension
                } else {
                    suffix = "mkv"
                }
            }
            arguments += ["-map", "0:v?"]
            if donor != nil {
                for track in donorStreams where track.codecType == "video" {
                    guard let index = track.index else {
                        throw EngineError.decodeFailed("Media metadata is incomplete")
                    }
                    arguments += ["-map", "1:\(index)"]
                }
                arguments += ["-map", "1:a"]
            }
            arguments += ["-map", "0:a?", "-c", "copy"]
            var position = 0
            for (number, tracks) in [probe.streams, donorStreams].enumerated() {
                let subtitles = tracks.filter { $0.codecType == "subtitle" }
                for (ordinal, subtitle) in subtitles.enumerated() {
                    guard Self.matroskaSubtitles.contains(subtitle.codecName ?? "") else {
                        guard selection.format != .mkv else { throw EngineError.decodeFailed(Self.mkvSubtitleMessage) }
                        losses.insert(subtitle.subtitleKind)
                        continue
                    }
                    arguments += ["-map", "\(number):s:\(ordinal)"]
                    // Matroska cannot carry MP4 timed text.
                    if subtitle.codecName == "mov_text" { arguments += ["-c:s:\(position)", "srt"] }
                    position += 1
                }
            }
            arguments += ["-map", "0:t?"]
            if donor != nil { arguments += ["-map", "1:t?"] }
        case .webm:
            arguments += [
                "-map", "0:V:0", "-map", firstAudio, "-c:v",
                ["vp8", "vp9", "av1"].contains(video ?? "") ? "copy" : "libvpx-vp9",
                "-c:a", ["opus", "vorbis"].contains(audio ?? "") ? "copy" : "libopus",
            ]
        case .m4a: arguments += ["-c:a", ["aac", "alac"].contains(audio ?? "") ? "copy" : "aac"]
        case .mp3: arguments += ["-c:a", audio == "mp3" ? "copy" : "libmp3lame"]
        case .opus: arguments += ["-c:a", audio == "opus" ? "copy" : "libopus"]
        case .aiff: arguments += ["-c:a", Self.aiffPCM.contains(audio ?? "") ? "copy" : "pcm_s24be"]
        case .wav: arguments += ["-c:a", audio?.hasPrefix("pcm_") == true ? "copy" : "pcm_s24le"]
        case .flac: arguments += ["-c:a", audio == "flac" ? "copy" : "flac"]
        case .audio:
            switch audio {
            case "aac", "alac": suffix = "m4a"
            case "mp3", "flac", "ac3", "eac3", "opus": suffix = audio ?? "mka"
            case "vorbis": suffix = "ogg"
            default:
                // Preserve codecs specific to their container.
                let container = probe.container ?? ""
                switch container {
                case "mpegts": suffix = "ts"
                case "mov", "avi", "asf", "flv", "mpeg", "ogg", "caf", "aiff", "wav", "nut", "rm":
                    suffix = container
                default: suffix = "mka"
                }
            }
            arguments += ["-c:a", "copy"]
        }
        if suffix == "opus", audio == "opus", probe.format?.formatName == "matroska,webm" {
            arguments += ["-bsf:a", try await opusTimingFilter(input)]
        }
        if ["mp4", "mov"].contains(suffix) {
            arguments += [
                "-movflags",
                [.mp4, .mov].contains(selection.format) ? "+faststart+use_metadata_tags" : "+use_metadata_tags",
            ]
        }
        if !selection.format.audioOnly {
            if (selection.format == .source || selection.format == .mkv),
                streams.contains(where: { $0.codecType == "audio" })
            {
                arguments += ["-disposition:a", "-default", "-disposition:a:0", "+default"]
            }
            if let chapterSource { arguments += ["-map_chapters", String(chapterSource)] }
            if !losses.isEmpty {
                let kinds = UnpreservedStream.allCases.filter(losses.contains)
                guard
                    context.settings.unpreservedStreams.permitsAutomaticOmission
                        || losses.isSubset(of: context.omittedStreams)
                else { throw EngineError.invalidInput(.unpreservedStreams(kinds)) }
                context.warnStreamsOmitted(kinds)
            }
        }
        if selection.format == .webm, !["opus", "vorbis"].contains(audio ?? "") {
            arguments += ["-b:a", "192k"]
        }
        if selection.format == .webm, !["vp8", "vp9", "av1"].contains(video ?? "") {
            arguments += ["-crf", ConversionQuality.vp9, "-b:v", "0"]
        }
        let requestedBitrate = selection.audioBitrate.map { "\($0)k" }
        if selection.format == .m4a, !["aac", "alac"].contains(audio ?? "") {
            arguments += ["-b:a", requestedBitrate ?? ConversionQuality.audioBitrate]
        }
        if selection.format == .opus, audio != "opus" {
            arguments += ["-b:a", requestedBitrate ?? "192k"]
        }
        if selection.format == .mp3, audio != "mp3" {
            arguments += requestedBitrate.map { ["-b:a", $0] } ?? ["-q:a", ConversionQuality.mp3]
        }
        func write(_ options: [String], to output: URL) async throws -> (StagedFile, Probe) {
            if let donor, donorStamp?.matchesIdentity(donor.path) != true {
                throw FileCommitter.Failure.changedSinceScan
            }
            do {
                let converts = zip(options, options.dropFirst()).contains { flag, value in
                    (flag == "-c" || flag.hasPrefix("-c:")) && value != "copy"
                }
                let stage: StaticString =
                    donor == nil ? (converts ? "Convert" : "Remux") : (converts ? "Merge and convert" : "Merge")
                let interval = Self.timing.beginInterval(stage, id: Self.timing.makeSignpostID())
                defer { Self.timing.endInterval(stage, interval) }
                _ = try await Self.verifyRead(
                    input, stamp: stamp, probe: probe, tools: tools, duration: selection.source.duration,
                    progress: context.progress, conversion: options + [output.path], output: output, donor: donor,
                    donorProbe: donorProbe)
            }
            if let donor, donorStamp?.matchesIdentity(donor.path) != true {
                throw FileCommitter.Failure.changedSinceScan
            }
            let result = try await verifyOutput(output, preserving: singleSource ? probe : nil)
            let saved = result.1
            let incomplete = EngineError.decodeFailed("Media metadata is incomplete")
            switch selection.format {
            case .mov:
                let sounds = saved.streams.filter { $0.codecType == "audio" }
                guard saved.container == "mov", let stamp = result.0.verifiedDownload?.file,
                    try MovieFile(output, stamp: stamp).read(at: 4, count: 8).elementsEqual("ftypqt  ".utf8),
                    let picture = saved.primaryVideo, picture.dimensions != nil,
                    ["h264", "hevc", "prores"].contains(picture.codecName ?? ""),
                    picture.codecName != "hevc" || picture.codecTag == "hvc1",
                    sounds.count == (audioStream == nil ? 0 : 1),
                    sounds.allSatisfy({ Self.movAudio.contains($0.codecName ?? "") })
                else { throw incomplete }
            case .opus, .aiff:
                guard saved.streams.count == 1, let track = saved.streams.first, track.codecType == "audio",
                    let codec = track.codecName,
                    selection.format == .opus
                        ? saved.container == "ogg" && codec == "opus"
                        : saved.container == "aiff" && Self.aiffPCM.contains(codec)
                else { throw incomplete }
            default: break
            }
            if !ranges.isEmpty {
                let expected = MediaDownloadSelection.duration(of: ranges)
                guard saved.primaryVideo != nil,
                    saved.streams.count == (audioStream == nil ? 1 : 2),
                    saved.streams.allSatisfy({ stream in
                        guard let duration = stream.duration.flatMap(Double.init) else { return false }
                        let frame =
                            stream.codecType == "video" ? duration / Double(stream.packets.flatMap(Int.init) ?? 1) : 0
                        return abs(duration - expected) <= max(0.05, min(frame, 0.25))
                    }),
                    saved.streams.contains(where: { $0.codecType == "audio" }) == (audioStream != nil)
                else { throw EngineError.decodeFailed(Self.videoRangesMessage) }
            }
            return result
        }
        let output = directory.appending(path: "converted." + suffix)
        guard selection.videoRanges.isEmpty, suffix == "mp4", video == "hevc", let videoStream else {
            return try await write(arguments, to: output)
        }
        if let dimensions = videoStream.dimensions, try await hasStableHEVCParameters(in: input) {
            let normalize = videoStream.codecTag == "hvc1" ? [] : ["-bsf:v", "hevc_mp4toannexb"]
            do {
                let result = try await write(arguments + normalize + ["-tag:v", "hvc1"], to: output)
                if let copied = result.1.primaryVideo, copied.codecName == "hevc",
                    copied.codecTag == "hvc1", copied.dimensions == dimensions
                {
                    return result
                }
            } catch {
                switch error {
                case EngineError.decodeFailed(let reason) where reason != MediaToolProcess.timedOutMessage: break
                case is DecodingError: break
                default: throw error
                }
            }
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
            context.phase(.converting)
        }
        let fallback = try await write(arguments + ["-tag:v", "hev1"], to: directory.appending(path: "in-band.mp4"))
        guard let copied = fallback.1.primaryVideo,
            copied.codecName == "hevc", copied.codecTag == "hev1", copied.dimensions != nil
        else { throw EngineError.decodeFailed("The converted HEVC video is incomplete") }
        return fallback
    }

    private static func videoRangeArguments(_ ranges: [Range<Double>], audioInput: Int?) -> [String] {
        // Keep frame rounding from accumulating across cuts.
        var video = "[0:V:0]settb=AVTB"
        var offsets = "PTS"
        var previousEnd: Int64 = 0
        var filters: [String] = []
        var audio = ""
        for (index, range) in ranges.enumerated() {
            let start = Int64((range.lowerBound * ConversionQuality.microsecondsPerSecond).rounded())
            let end = Int64((range.upperBound * ConversionQuality.microsecondsPerSecond).rounded())
            if index == 0 {
                video += ",trim=start_pts=\(start)"
                offsets += "-\(start)"
            } else if previousEnd < start {
                video += ",select='not(between(pts,\(previousEnd),\(start - 1)))'"
                offsets += "-gte(PTS,\(start))*\(start - previousEnd)"
            }
            previousEnd = end
            if audioInput != nil {
                filters.append("[a\(index)]atrim=start=\(start)us:end=\(end)us,asetpts=PTS-STARTPTS[s\(index)]")
                audio += "[s\(index)]"
            }
        }
        filters.append(video + ",trim=end_pts=\(previousEnd),setpts='\(offsets)'[picture]")
        var options = ["-map", "[picture]", "-map_metadata", "-1", "-map_chapters", "-1"]
        if let audioInput {
            let labels = ranges.indices.map { "[a\($0)]" }.joined()
            filters.insert(
                "[\(audioInput):a:0]aresample=async=1:first_pts=0,asplit=\(ranges.count)\(labels)", at: 0)
            filters.append(audio + "concat=n=\(ranges.count):v=0:a=1[sound]")
            options += ["-map", "[sound]", "-c:a", "aac", "-b:a", ConversionQuality.audioBitrate]
        }
        return ["-filter_complex", filters.joined(separator: ";")] + options
    }

    private func opusTimingFilter(_ input: URL) async throws -> String {
        // Matroska milliseconds round the final packet duration.
        let timing = Mutex((preSkip: 0, lastFrame: 0))
        _ = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: [
                "-v", "error", "-select_streams", "a:0", "-show_entries", "frame=nb_samples:stream=initial_padding",
                "-of", "default=nw=1",
            ] + MediaInputPolicy.input(input), directory: input.deletingLastPathComponent(), tools: tools,
            captureOutput: false, noProgressTimeout: StagedMediaFallback.probeNoProgressTimeout, watchdogReset: .output
        ) { line in
            let fields = line.split(separator: "=", maxSplits: 1)
            guard fields.count == 2, let count = Int(fields[1]) else { return }
            if fields[0] == "nb_samples" { timing.withLock { $0.lastFrame = count } }
            if fields[0] == "initial_padding" { timing.withLock { $0.preSkip = count } }
        }
        let (preSkip, lastFrame) = timing.withLock { $0 }
        guard lastFrame > 0, preSkip >= 0 else { throw EngineError.decodeFailed("Media metadata is incomplete") }
        // Opus frames span multiples of 120 samples.
        let end = "\(lastFrame)+eq(N,0)*\(preSkip)"
        return "setts=ts='round((PTS-STARTPTS)/120)*120-\(preSkip)'"
            + ":duration='if(eq(NEXT_PTS,NOPTS),\(end),round(DURATION/120)*120)':time_base=1/48000:prescale=1"
    }

    private func hasStableHEVCParameters(in input: URL) async throws -> Bool {
        let directory = input.deletingLastPathComponent()
        let result: MediaToolResult
        do {
            result = try await MediaToolProcess().runTyped(
                executable: tools.ffmpeg,
                arguments: ["-nostdin", "-v", "error", "-xerror"] + MediaInputPolicy.input(input) + [
                    "-map", "0:V:0", "-c:v", "copy", "-bsf:v", "hevc_mp4toannexb,filter_units=pass_types=32-34",
                    "-progress", "pipe:2", "-nostats", "-f", "data", "pipe:1",
                ], directory: directory, tools: tools,
                noProgressTimeout: StagedMediaFallback.transcodeNoProgressTimeout,
                watchdogReset: .mediaTime(in: directory, standardError: true))
        } catch let failure as MediaToolProcess.Failure {
            switch failure {
            case .exited, .outputLimitExceeded: return false
            default: throw failure.legacyEngineError
            }
        }
        // Keyframes may repeat identical parameter sets.
        var sets: [UInt8: ArraySlice<UInt8>] = [:]
        for unit in VideoFormat.nalUnits(annexB: result.stdout) {
            try Task.checkCancellation()
            guard unit.count > 2, let header = unit.first else { return false }
            let type = (header >> 1) & 63
            guard (32...34).contains(type) else { return false }
            if let previous = sets[type], previous != unit { return false }
            sets[type] = unit
        }
        return sets.count == 3
    }

    @discardableResult static func verify(
        _ output: URL, tools: MediaDownloadTools, duration: Double? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> FileStamp {
        try await verifyAndProbe(output, tools: tools, duration: duration, progress: progress).stamp
    }

    @discardableResult static func verifyAndProbe(
        _ output: URL, tools: MediaDownloadTools, duration: Double? = nil,
        preserveQuickTimeTags: Bool = false, counted: CountedInput? = nil,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> (stamp: FileStamp, probe: Probe) {
        let stamp = try FileStamp(of: output, includingIdentity: true)
        var header: Probe
        if let counted {
            guard stamp == counted.stamp else { throw FileCommitter.Failure.changedSinceScan }
            header = counted.header
        } else {
            header = try await probe(output, tools: tools)
        }
        let verified = try await verifyRead(
            output, stamp: stamp, probe: header, tools: tools, duration: duration, progress: progress,
            fastStartRepair: counted?.fastStart == true
        ) { repaired in
            // Only a remux can drop QuickTime tags.
            var tags: [String: String] = [:]
            if preserveQuickTimeTags {
                tags = try await probe(output, tools: tools, countPackets: false, includeQuickTimeTags: true)
                    .quickTimeTags
            }
            header = try await probe(repaired, tools: tools, countPackets: false, includeQuickTimeTags: !tags.isEmpty)
            guard tags.allSatisfy({ header.format?.tags?[$0.key] == $0.value }) else {
                throw EngineError.decodeFailed("The remuxed media is incomplete")
            }
        }
        return (verified, header)
    }

    private static func verifyRead(
        _ input: URL, stamp: FileStamp, probe: Probe, tools: MediaDownloadTools, duration: Double?,
        progress: @escaping @Sendable (Double) -> Void, conversion: [String] = [], output: URL? = nil,
        donor: URL? = nil, donorProbe: Probe? = nil, fastStartRepair: Bool = false,
        verifyRepair: (URL) async throws -> Void = { _ in }
    ) async throws -> FileStamp {
        var verified = stamp
        guard stamp.matchesIdentity(input.path) else { throw FileCommitter.Failure.changedSinceScan }
        do {
            try await decode(
                input, tools: tools, duration: duration, progress: progress, conversion: conversion, donor: donor)
        } catch let failure as EngineError {
            guard case .decodeFailed(let reason) = failure, reason != MediaToolProcess.timedOutMessage else {
                throw failure
            }
            func verify(_ repaired: URL, isDonor: Bool) async throws {
                if let output, FileManager.default.fileExists(atPath: output.path) {
                    try FileManager.default.removeItem(at: output)
                }
                let repairedStamp = try FileStamp(of: repaired, includingIdentity: true)
                try await decode(
                    isDonor ? input : repaired, tools: tools, duration: duration, progress: progress,
                    conversion: conversion, donor: isDonor ? repaired : donor)
                if !isDonor {
                    verified = repairedStamp
                    try await verifyRepair(repaired)
                }
                guard stamp.matchesIdentity(input.path), repairedStamp.matchesIdentity(repaired.path) else {
                    throw FileCommitter.Failure.changedSinceScan
                }
            }
            func repairAudio(_ file: URL, _ header: Probe, isDonor: Bool) async throws -> Bool {
                let audio = header.streams.filter { $0.codecType == "audio" }
                guard audio.count == 1, let track = audio.first, track.codecName == "aac", track.profile == "LC",
                    track.channelLayout == "stereo", track.sampleRate == "48000", let index = track.index
                else { return false }
                return try await DownloadedMediaRepair.repairStereoAACTail(
                    file, audioIndex: index, tools: tools, replace: !isDonor
                ) { try await verify($0, isDonor: isDonor) }
            }
            var repaired = false
            if let donor, let donorProbe {
                repaired = try await repairAudio(donor, donorProbe, isDonor: true)
            }
            if !repaired { repaired = try await repairAudio(input, probe, isDonor: false) }
            if !repaired {
                guard probe.streams.filter({ $0.codecType == "video" }).count == 1,
                    let video = probe.streams.first(where: { $0.codecType == "video" }), video.codecName == "h264",
                    let index = video.index,
                    try await DownloadedMediaRepair.removeEmptyH264Tail(
                        input, videoIndex: index, tools: tools, fastStart: fastStartRepair,
                        verify: { try await verify($0, isDonor: false) })
                else { throw failure }
            }
        }
        guard verified.matchesIdentity(input.path) else { throw FileCommitter.Failure.changedSinceScan }
        return verified
    }

    private static func decode(
        _ output: URL, tools: MediaDownloadTools, duration: Double?, progress: @escaping @Sendable (Double) -> Void,
        conversion: [String], donor: URL?
    ) async throws {
        var inputs = ["-err_detect", "explode"] + MediaInputPolicy.input(output)
        var maps = ["-map", "0:v?", "-map", "0:a?"]
        if let donor {
            inputs += ["-err_detect", "explode"] + MediaInputPolicy.input(donor)
            maps += ["-map", "1:v?", "-map", "1:a?"]
        }
        let result = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: ["-nostdin", "-v", "error", "-n", "-xerror"] + inputs + maps + [
                "-progress", "pipe:1", "-nostats", "-f", "null", "-",
            ] + conversion,
            directory: output.deletingLastPathComponent(), tools: tools, captureOutput: false,
            noProgressTimeout: StagedMediaFallback.transcodeNoProgressTimeout,
            watchdogReset: .mediaTime(in: output.deletingLastPathComponent()), keepsFailedOutput: true
        ) { line in
            guard line.hasPrefix("out_time_us="), let duration, duration > 0,
                let microseconds = Double(line.dropFirst("out_time_us=".count))
            else { return }
            progress(microseconds / ConversionQuality.microsecondsPerSecond / duration)
        }
        if let failure = result.failure {
            if conversion.contains("hvc1") { throw failure.engineError(path: output.path) }
            throw failure.legacyEngineError
        }
    }

    private static func probe(
        _ output: URL, tools: MediaDownloadTools, countPackets: Bool = true, includeQuickTimeTags: Bool = false
    ) async throws -> Probe {
        let attributes = try output.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink == false else {
            throw EngineError.decodeFailed("Download output is unsafe or incomplete")
        }
        let result = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: ["-v", "error"] + (countPackets ? ["-count_packets"] : []) + [
                "-show_entries",
                "stream=index,codec_type,codec_name,profile,sample_rate,channel_layout,nb_read_packets,"
                    + "width,height,time_base,pix_fmt,duration,"
                    + "codec_tag_string,color_transfer,color_primaries,color_space:stream_disposition=attached_pic,timed_thumbnails,default"
                    + ":stream_tags=handler_name,timecode:chapter=id:format=format_name,duration"
                    + (includeQuickTimeTags ? ":format_tags" : ""),
                "-of", "json",
            ] + MediaInputPolicy.input(output),
            directory: output.deletingLastPathComponent(), tools: tools)
        let probe = try JSONDecoder().decode(Probe.self, from: result.stdout)
        if probe.container == "aiff", let codec = probe.streams.first?.codecName, aiffPCM.contains(codec) {
            try verifyAIFF(output, stamp: FileStamp(of: output, includingIdentity: true))
        }
        if countPackets {
            let streams = probe.streams.filter { $0.codecType == "video" || $0.codecType == "audio" }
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
        source: MediaSource? = nil, watchdogReset: MediaToolProcess.WatchdogReset = .output,
        line: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> MediaToolResult {
        let stage: StaticString = source == nil ? "Analyze" : "Transfer"
        let interval = Self.timing.beginInterval(stage, id: Self.timing.makeSignpostID())
        defer { Self.timing.endInterval(stage, interval) }
        do {
            return try await MediaToolProcess().runTyped(
                executable: tools.python,
                arguments: Self.toolArguments(
                    tools, metadata: keepsFailedOutput, expectedPage: source?.webpageURL,
                    playlistParents: source?.playlistParents ?? []) + arguments,
                directory: directory, tools: tools, captureOutput: captureOutput,
                noProgressTimeout: StagedMediaFallback.transcodeNoProgressTimeout,
                watchdogReset: watchdogReset, keepsFailedOutput: keepsFailedOutput,
                line: line)
        } catch MediaToolProcess.Failure.exited(Self.noAudioExit, _) {
            throw EngineError.decodeFailed(Self.noAudioMessage)
        } catch MediaToolProcess.Failure.exited(Self.missingSubtitleExit, _) {
            throw EngineError.decodeFailed(Self.missingSubtitleMessage)
        } catch MediaToolProcess.Failure.exited(Self.missingResolutionExit, _) {
            throw EngineError.decodeFailed(Self.missingResolutionMessage)
        } catch MediaToolProcess.Failure.exited(Self.partialVideoExit, _) {
            throw EngineError.decodeFailed(Self.partialVideoMessage)
        } catch MediaToolProcess.Failure.exited(Self.changedPageExit, _) {
            throw EngineError.decodeFailed(Self.missingMediaMessage)
        } catch let failure as MediaToolProcess.Failure {
            throw failure.legacyEngineError
        }
    }

    static func toolArguments(
        _ tools: MediaDownloadTools, metadata: Bool = false, expectedPage: URL? = nil, playlistParents: [Int] = []
    )
        -> [String]
    {
        var launcher = PublicNetwork.pythonArguments(module: "yt_dlp")
        if let expectedPage { launcher += ["macease-page", expectedPage.absoluteString] }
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

    struct Probe: Decodable, Sendable {
        let format: StagedMediaFallback.Probe.Format?
        let streams: [Stream]
        let chapters: [StagedMediaFallback.Probe.Chapter]?
        var container: String? { format?.formatName?.split(separator: ",").first.map(String.init) }
        var quickTimeTags: [String: String] {
            format?.tags?.filter { $0.key.hasPrefix("com.apple.quicktime.") } ?? [:]
        }
        var primaryVideo: Stream? { streams.first { $0.codecType == "video" && !$0.attachedPicture } }
        var hasChapters: Bool { chapters?.isEmpty == false }
        var canKeepMP4: Bool {
            guard container == "mov", !hasChapters, (1...2).contains(streams.count),
                let video = streams.first, video.codecType == "video", !video.attachedPicture,
                video.codecName == "h264", video.codecTag == "avc1", video.dimensions != nil,
                streams.allSatisfy({ $0.disposition?["default"] == 1 })
            else { return false }
            if streams.count == 1 { return true }
            let audio = streams[1]
            return audio.codecType == "audio" && audio.codecName == "aac" && audio.codecTag == "mp4a"
        }

        var needsAudioDefault: Bool {
            let audio = streams.filter { $0.codecType == "audio" }
            guard primaryVideo != nil, audio.count > 1 else { return false }
            return audio[0].disposition?["default"] != 1
                || audio.dropFirst().contains { $0.disposition?["default"] == 1 }
        }

        var unmappedKinds: Set<UnpreservedStream> {
            Set(
                streams.compactMap { stream in
                    switch stream.codecType {
                    case "video", "audio", "subtitle", "attachment": return nil
                    case "chapter": return .chapter
                    case "timecode": return .timecode
                    case "metadata": return .metadata
                    default:
                        let tag = stream.codecTag?.lowercased()
                        let handler = stream.tags?["handler_name"]?.lowercased() ?? ""
                        if tag == "tmcd" || stream.codecName == "timecode" || stream.tags?["timecode"] != nil
                            || handler.contains("timecode")
                        {
                            return .timecode
                        }
                        if tag == "mebx" || handler.contains("metadata") { return .metadata }
                        // QuickTime exposes chapters as text tracks.
                        if hasChapters && stream.codecType == "data" && tag == "text" { return nil }
                        return .data
                    }
                })
        }

        struct Stream: Decodable {
            let index: Int?
            let codecType: String?
            let codecName: String?
            let profile: String?
            let sampleRate: String?
            let channelLayout: String?
            let packets: String?
            let width: Int?
            let height: Int?
            let timeBase: String?
            let duration: String?
            let pixelFormat: String?
            let codecTag: String?
            let transfer: String?
            let primaries: String?
            let space: String?
            let disposition: [String: Int]?
            let tags: [String: String]?
            var attachedPicture: Bool { disposition?["attached_pic"] == 1 || disposition?["timed_thumbnails"] == 1 }
            var subtitleKind: UnpreservedStream {
                ["eia_608", "cea_608", "cea_708"].contains(codecName ?? "") ? .closedCaption : .subtitle
            }
            enum CodingKeys: String, CodingKey {
                case index, codecType = "codec_type", codecName = "codec_name", packets = "nb_read_packets"
                case profile, sampleRate = "sample_rate", channelLayout = "channel_layout"
                case width, height, duration, timeBase = "time_base", pixelFormat = "pix_fmt"
                case codecTag = "codec_tag_string"
                case transfer = "color_transfer", primaries = "color_primaries", space = "color_space", disposition,
                    tags
            }

            var dimensions: MediaVideoDimensions? {
                guard let width, let height, width > 0, height > 0 else { return nil }
                return MediaVideoDimensions(width: width, height: height)
            }

            func mp4Arguments(editing: Bool) -> [String] {
                if !editing, ["h264", "hevc", "av1"].contains(codecName ?? "") {
                    return ["-c:v", "copy"]
                }
                return encodedVideoArguments(editing: editing)
            }

            func encodedVideoArguments(editing: Bool) -> [String] {
                let main10 =
                    ["10", "12"].contains { pixelFormat?.contains($0) == true }
                    || ["smpte2084", "arib-std-b67"].contains(transfer ?? "")
                var options =
                    main10
                    ? ["-c:v", "hevc_videotoolbox", "-profile:v", "main10", "-pix_fmt", "p010le", "-tag:v", "hvc1"]
                    : ["-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p"]
                options += [
                    "-q:v", ConversionQuality.videoToolbox, "-b:v", "0", "-fps_mode", "passthrough",
                    "-enc_time_base:v", editing ? "filter" : "demux",
                ]
                // Round the last sample in source ticks.
                if let timeBase, timeBase.hasPrefix("1/"), let scale = Int32(timeBase.dropFirst(2)), scale > 0 {
                    options += ["-video_track_timescale", String(scale)]
                }
                if let primaries,
                    [
                        "bt709", "bt470m", "bt470bg", "smpte170m", "smpte240m", "film", "bt2020",
                        "smpte428", "smpte431", "smpte432", "ebu3213",
                    ].contains(primaries)
                {
                    options += ["-color_primaries", primaries]
                }
                if let transfer,
                    [
                        "bt709", "gamma22", "gamma28", "smpte170m", "smpte240m", "linear", "log100", "log316",
                        "iec61966-2-4", "bt1361e", "iec61966-2-1", "bt2020-10", "bt2020-12", "smpte2084",
                        "smpte428", "arib-std-b67",
                    ].contains(transfer)
                {
                    options += ["-color_trc", transfer]
                }
                if let space,
                    [
                        "bt709", "fcc", "bt470bg", "smpte170m", "smpte240m", "ycgco", "bt2020nc", "bt2020c",
                        "smpte2085", "chroma-derived-nc", "chroma-derived-c", "ictcp",
                    ].contains(space)
                {
                    options += ["-colorspace", space]
                }
                return options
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
        let components: [String]?
        enum CodingKeys: String, CodingKey {
            case exceededLimit = "macease_playlist_limit"
            case type = "_type", id, title, duration, entries, formats, subtitles, height, width, ext, thumbnail
            case sectionStart = "section_start", sectionEnd = "section_end"
            case extractorKey = "extractor_key"
            case components = "macease_components"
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
            if let formats { return formats }
            return [
                Format(
                    height: height, width: width, ext: ext, hasDRM: hasDRM, videoCodec: videoCodec,
                    audioCodec: audioCodec, transport: transport)
            ]
        }

        func sources(fallback: URL, refreshFailure: EngineError? = nil) throws -> [MediaSource] {
            var remaining = Limits.selections
            let collected = try collect(
                fallback: fallback, requested: fallback, listPage: fallback, playlist: false, index: nil, parents: [],
                depth: 0,
                remaining: &remaining)
            if collected.sources.isEmpty, let skipped = collected.skipped {
                if case .decodeFailed = skipped, let refreshFailure, PlaylistRefresh.transient(refreshFailure) {
                    throw refreshFailure
                }
                throw skipped
            }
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
                var source = try leaf(fallback: fallback, requested: listPage, playlist: playlist, index: index)
                if index != nil { source.playlistParents = parents }
                return ([source], nil)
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
                throw EngineError.decodeFailed(MediaDownloader.partialVideoMessage)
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
