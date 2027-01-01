import AppKit
import Darwin
import Engine
import Observation
import SwiftUI
import os

struct MediaLinkIntake {
    typealias Page = (url: URL, number: Int)
    private(set) var additions: [Page] = []
    private(set) var invalid: [Int] = []
    private(set) var exceedsLimit = false
    let multiple: Bool
    let nextNumber: Int

    init(_ text: String, existing: Set<URL> = [], firstNumber: Int = 1) {
        var seen = existing
        let candidates = text.split(separator: #/\s+|,(?=(?i:https?)://)/#)
        multiple = candidates.count > 1
        nextNumber = firstNumber + candidates.count
        for (offset, candidate) in candidates.enumerated() {
            guard let url = try? MediaDownloader.validateURL(String(candidate)) else {
                invalid.append(firstNumber + offset)
                continue
            }
            guard seen.insert(url).inserted else { continue }
            guard seen.count <= MediaDownloader.inputLimit else {
                exceedsLimit = true
                break
            }
            additions.append((url, firstNumber + offset))
        }
    }
}

@MainActor
@Observable
final class MediaDownloadModel {
    typealias StartDownloads = (MediaDownloadRequest) throws -> (batchID: UUID, task: Task<BatchOutcome?, Never>)

    @ObservationIgnored var onRetryFromBatch:
        ((MediaDownloadRequest, UUID, [Int]) throws -> (batchID: UUID, task: Task<BatchOutcome?, Never>))?
    @ObservationIgnored var onRequestRename: (([DownloadedRenameTarget]) -> Void)?

    struct Download: Identifiable {
        let id = UUID()
        var request: MediaDownloadRequest
        // Continuations write receipts at the original index.
        var originalIndex: Int?
        var selection: MediaDownloadSelection { request.selections[originalIndex ?? index] }
        var receipt: MediaDownloadReceipt? { request.receipt(at: originalIndex ?? index) }
        var destination: URL { request.destination }
        var batchID: UUID
        var index: Int
        var outcome: ItemOutcome?
        var outputStamps: [URL: FileStamp] = [:]
        var retryable = false

        var savedFile: URL? {
            guard selection.source.galleryCount == nil, case .succeeded(let outputs, _) = outcome,
                let primary = outputs.first, outputStamps[primary]?.size != nil
            else { return nil }
            return primary
        }

        var displayName: String { savedFile?.lastPathComponent ?? selection.customName ?? selection.source.title }
    }

    enum DownloadStatus: Equatable {
        case queued
        case running(ItemPhase, fraction: Double?)
        case done([URL])
        case decision
        case failed(String)
        case skipped(String)
        case cancelled
    }

    var destination: URL
    var urlFocusRequest = 0
    var urls = "" {
        didSet {
            guard urls != oldValue else { return }
            error = nil
        }
    }

    struct Choices: Codable {
        var kind = MediaDownloadKind.video
        var video = MediaDownloadFormat.source
        var audio = MediaDownloadFormat.audio
        var audioBitrate: Int?
        var subtitleFormat = MediaSubtitleFormat.vtt

        @MainActor static func read(_ settings: SettingsStore?) -> Self {
            var saved = settings?.panelValue(for: .folderDownloadMedia, default: Self()) ?? Self()
            if saved.video.audioOnly { saved.video = .source }
            if !saved.audio.audioOnly { saved.audio = .audio }
            if let bitrate = saved.audioBitrate,
                !MediaDownloadSelection.audioBitrates.contains(bitrate) || bitrate == 192
            {
                saved.audioBitrate = nil
            }
            return saved
        }
    }

    private let settings: SettingsStore?
    private var choices: Choices

    // Merge only the field this window changed.
    private func choose<T: Equatable>(_ key: WritableKeyPath<Choices, T>, _ value: T) {
        guard choices[keyPath: key] != value else { return }
        choices[keyPath: key] = value
        guard let settings else { return }
        var saved = Choices.read(settings)
        saved[keyPath: key] = value
        saved.kind = kind
        settings.remember(saved, for: .folderDownloadMedia)
    }

    var kind: MediaDownloadKind {
        get { choices.kind }
        set {
            guard kind != newValue else { return }
            if images || newValue == .images {
                cancelAnalysis(restoringAllPages: true)
                clearResults()
            }
            choose(\.kind, newValue)
            updateOptions()
        }
    }

    var images: Bool {
        get { kind == .images }
        set { kind = newValue ? .images : .video }
    }

    var format: MediaDownloadFormat {
        get {
            switch kind {
            case .images: .source
            case .audio: choices.audio
            case .video: choices.video
            }
        }
        set {
            guard !images, newValue.audioOnly == isAudioOnly else { return }
            choose(isAudioOnly ? \.audio : \.video, newValue)
        }
    }

    var audioBitrate: Int? {
        get {
            guard let bitrate = choices.audioBitrate, format.supportedAudioBitrates.contains(bitrate)
            else { return nil }
            return bitrate
        }
        set { choose(\.audioBitrate, newValue) }
    }

    var subtitleFormat: MediaSubtitleFormat {
        get { choices.subtitleFormat }
        set { choose(\.subtitleFormat, newValue) }
    }

    var resolution: Int?
    var subtitle: MediaSubtitle?
    var selectedIDs: Set<String> = [] {
        didSet { if oldValue != selectedIDs { updateOptions() } }
    }
    private(set) var customNames: [String: String] = [:]
    private(set) var videoRanges: [String: [Range<Double>]] = [:]
    private(set) var editingID: String?
    var nameDraft = ""
    private(set) var sources: [MediaSource] = [] {
        didSet { if selectedIDs.isEmpty { updateOptions() } }
    }
    var failures: [MediaAnalysisFailure] { pages.compactMap { failedPages[$0.url] } }
    private var failedPages: [URL: MediaAnalysisFailure] = [:]
    private(set) var pending: [URL] = []
    var isAnalyzing: Bool { !pending.isEmpty }
    var waitingCount: Int { max(0, pending.count - MediaDownloader.analysisConcurrency) }
    private(set) var error: String?
    private(set) var thumbnails: [URL: CGImage] = [:]
    private(set) var clipboardHasURL = false
    private(set) var downloads: [Download] = []
    @ObservationIgnored private var pendingRenames: [UUID: [[String: URL]]] = [:]
    private let tools: MediaDownloadTools?
    private var workers: [UUID: Task<Void, Never>] = [:]
    private var running = Set<URL>()
    private var pages: [MediaLinkIntake.Page] = []
    private var nextPageNumber = 1
    private var resultCounts: [URL: Int] = [:]
    private var seen = Set<String>()
    @ObservationIgnored private var thumbnailDelay: Task<Void, Never>?
    @ObservationIgnored private var thumbnailBatches: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var visibleThumbnails: [String: URL] = [:]
    @ObservationIgnored private var thumbnailQueue: [URL] = []
    @ObservationIgnored private var loadingThumbnails: [URL: UUID] = [:]
    @ObservationIgnored private var thumbnailRecency: [URL] = []
    private static let thumbnailBatchSize = 4
    private static let maximumThumbnails = 64
    private var closed = false

    init(destination: URL, tools: MediaDownloadTools? = nil, settings: SettingsStore? = nil) {
        self.settings = settings
        choices = Choices.read(settings)
        self.destination = destination
        self.tools = tools
    }

    var selectedSources: [MediaSource] {
        let ids = selectedIDs
        return sources.filter { ids.contains($0.id) }
    }
    var isAudioOnly: Bool { kind == .audio }
    var hasDraft: Bool { !urls.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canAnalyze: Bool { !closed && hasDraft }
    var canRetryAnalysis: Bool { !closed && !hasDraft && !failures.isEmpty }
    var exceedsSelectionLimit: Bool { selectedIDs.count > MediaDownloader.selectionLimit }
    var canDownload: Bool { !closed && !selectedIDs.isEmpty && !exceedsSelectionLimit }
    var hasSavedFiles: Bool { downloads.contains { $0.savedFile != nil } }
    var canRenameDownloads: Bool { !closed && hasSavedFiles && !downloads.contains { $0.outcome == nil } }

    func downloadedRenameTargets() -> [DownloadedRenameTarget] {
        downloads.compactMap { row in
            guard let primary = row.savedFile, case .succeeded(let outputs, _) = row.outcome else { return nil }
            let stamps = row.outputStamps.filter { Self.matchingFile(at: $0.key, original: $0.value) != nil }
            guard stamps[primary] != nil else { return nil }
            let sidecars = outputs.dropFirst().filter { stamps[$0] != nil }
            return DownloadedRenameTarget(
                primary: primary, sidecars: sidecars, stamps: stamps, selection: row.selection)
        }
    }

    func requestRename() {
        guard canRenameDownloads else { return }
        let targets = downloadedRenameTargets()
        guard !targets.isEmpty else {
            error = String(localized: "No files to rename.")
            return
        }
        onRequestRename?(targets)
    }

    func applyRenamedURLs(_ mapping: [URL: URL]) {
        var paths: [String: URL] = [:]
        for (source, destination) in mapping { paths[source.path] = destination }
        var pending = Set<UUID>()
        for position in downloads.indices {
            let row = downloads[position]
            guard row.selection.source.galleryCount == nil else { continue }
            if row.outcome == nil {
                pending.insert(row.batchID)
            } else {
                Self.applyRenames([paths], to: &downloads[position])
            }
        }
        for batchID in pending { pendingRenames[batchID, default: []].append(paths) }
    }

    private static func destination(of url: URL, in mapping: [String: URL]) -> URL? {
        var path = url.path
        while !path.isEmpty && path != "/" {
            if let moved = mapping[path] {
                if path == url.path { return moved }
                return moved.appending(path: url.path.dropFirst(path.count + 1), directoryHint: .notDirectory)
            }
            path = (path as NSString).deletingLastPathComponent
        }
        return nil
    }

    private static func applyRenames(_ mappings: [[String: URL]], to row: inout Download) {
        guard !mappings.isEmpty, !row.outputStamps.isEmpty,
            case .succeeded(let outputs, let warnings) = row.outcome
        else { return }
        var stamps: [URL: FileStamp] = [:]
        let updated = outputs.map { url in
            guard let original = row.outputStamps[url] else { return url }
            // Intermediate names may already be gone.
            var candidates = [url]
            for mapping in mappings {
                for source in candidates {
                    guard let moved = destination(of: source, in: mapping) else { continue }
                    candidates.removeAll { $0 == moved }
                    candidates.append(moved)
                }
            }
            if candidates.count > 1 {
                var match: (url: URL, stamp: FileStamp)?
                for candidate in candidates.reversed() {
                    guard let file = matchingFile(at: candidate, original: original) else { continue }
                    // Hard links can make attribution ambiguous.
                    guard match == nil else { return url }
                    match = (candidate, file.stamp)
                    if !file.hasOtherLinks { break }
                }
                if let match {
                    stamps[match.url] = match.url == url ? original : match.stamp
                    return match.url
                }
            }
            stamps[url] = original
            return url
        }
        guard updated != outputs || stamps.count != row.outputStamps.count, Set(updated).count == updated.count
        else { return }
        row.outputStamps = stamps
        if updated != outputs { row.outcome = .succeeded(outputs: updated, warnings: warnings) }
    }

    func finderURLs(for id: Download.ID, progress: JobCenter.ActiveBatch?) -> [URL] {
        guard var row = downloads.first(where: { $0.id == id }),
            case .succeeded(let outputs, let warnings) = outcome(of: row, progress: progress)
        else { return [] }
        if row.selection.source.galleryCount != nil { return outputs }
        if row.outcome == nil {
            row.outcome = .succeeded(outputs: outputs, warnings: warnings)
            row.outputStamps = progress?.downloadStamps[row.index] ?? [:]
            Self.applyRenames(pendingRenames[row.batchID] ?? [], to: &row)
        }
        guard case .succeeded(let saved, _) = row.outcome else { return [] }
        let verified = saved.filter { url in
            guard let original = row.outputStamps[url] else { return false }
            return Self.matchingFile(at: url, original: original) != nil
        }
        if verified.isEmpty { error = UserMessages.describeActivity(ActivityAvailability.unavailable) }
        return verified
    }

    private static func matchingFile(at url: URL, original: FileStamp) -> (stamp: FileStamp, hasOtherLinks: Bool)? {
        var status = stat()
        guard url.isFileURL, lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG
        else { return nil }
        let current = FileStamp(fileStatus: status, includingIdentity: true)
        return current.hasSameIdentity(as: original) ? (current, status.st_nlink > 1) : nil
    }

    private(set) var resolutions: [Int] = []
    private(set) var resolutionsDiffer = false
    private(set) var trimmedCount = 0
    private(set) var subtitles: [MediaSubtitle] = []
    private var widths: [Int: Int] = [:]

    private func updateOptions() {
        let candidates = selectedIDs.isEmpty ? sources : selectedSources
        var common = Set(candidates.first?.resolutions ?? [])
        for source in candidates.dropFirst() {
            if common.isEmpty { break }
            common.formIntersection(source.resolutions)
        }
        resolutions = common.sorted(by: >)
        resolutionsDiffer = common.isEmpty && candidates.contains { !$0.resolutions.isEmpty }
        var dimensions: [Int: Int] = [:]
        if !common.isEmpty {
            for source in candidates {
                for size in source.videoDimensions where common.contains(size.height) {
                    // Zero marks conflicting widths.
                    if let prior = dimensions[size.height], prior != size.width {
                        dimensions[size.height] = 0
                    } else {
                        dimensions[size.height] = size.width
                    }
                }
            }
        }
        widths = dimensions
        var languages: Set<MediaSubtitle>?
        let trimmed = kind == .video ? videoRanges : [:]
        let ids = selectedIDs
        trimmedCount = trimmed.keys.count { ids.contains($0) }
        for source in candidates where trimmed[source.id] == nil {
            if languages == nil {
                languages = Set(source.subtitles)
            } else {
                languages?.formIntersection(source.subtitles)
            }
            if languages?.isEmpty == true { break }
        }
        subtitles = (languages ?? []).sorted {
            $0.language == $1.language ? !$0.automatic && $1.automatic : $0.language < $1.language
        }
    }

    func resolutionTitle(_ height: Int) -> String {
        if let width = widths[height], width > 0 { return "\(width) × \(height)" }
        return "\(height)p"
    }

    func normalizeOptions() {
        if let resolution, !resolutions.contains(resolution) { self.resolution = nil }
        if let subtitle, !subtitles.contains(subtitle) { self.subtitle = nil }
    }

    func setVideoRanges(_ ranges: [Range<Double>], for source: MediaSource) {
        videoRanges[source.id] = ranges.isEmpty ? nil : ranges
        if !ranges.isEmpty && !selectedIDs.contains(source.id) {
            selectedIDs.insert(source.id)
        } else {
            updateOptions()
        }
        normalizeOptions()
    }

    func editName(_ source: MediaSource) {
        commitName()
        editingID = source.id
        nameDraft = customNames[source.id] ?? source.title
    }

    func commitName() {
        guard let editingID else { return }
        let title = sources.first { $0.id == editingID }?.title
        customNames[editingID] = nameDraft == title ? nil : MediaDownloadSelection.normalizedName(nameDraft)
        cancelName()
    }

    func cancelName() {
        editingID = nil
        nameDraft = ""
    }

    func clearResults() {
        guard !isAnalyzing else { return }
        error = nil
        thumbnailDelay?.cancel()
        for worker in thumbnailBatches.values { worker.cancel() }
        thumbnailQueue.removeAll()
        visibleThumbnails.removeAll()
        thumbnailRecency.removeAll()
        thumbnails.removeAll()
        pages.removeAll()
        resultCounts.removeAll()
        seen.removeAll()
        sources.removeAll()
        cancelName()
        customNames.removeAll()
        videoRanges.removeAll()
        selectedIDs.removeAll()
        resolution = nil
        subtitle = nil
        failedPages.removeAll()
        nextPageNumber = 1
    }

    func editURLs(_ text: String) {
        let wasEmpty = urls.isEmpty
        urls = text
        if wasEmpty { analyze(multipleOnly: true) }
    }

    func analyze(multipleOnly: Bool = false) {
        guard canAnalyze else { return }
        error = nil
        let existing = Set(pages.map(\.url))
        let intake = MediaLinkIntake(
            urls, existing: existing.subtracting(failedPages.keys), firstNumber: nextPageNumber)
        if multipleOnly && !intake.multiple { return }
        guard !intake.exceedsLimit,
            existing.union(intake.additions.map(\.url)).count <= MediaDownloader.inputLimit
        else {
            error = String(localized: "Analyze up to 100 links at a time.")
            return
        }
        let additions = intake.additions
        let invalid = intake.invalid.map(String.init).formatted(.list(type: .and))
        let warning =
            invalid.isEmpty
            ? nil
            : String(
                localized: "Use public HTTP or HTTPS URLs without credentials for entries \(invalid).")
        guard !additions.isEmpty else {
            if warning == nil { urls = "" }
            error = warning
            return
        }
        enqueue(additions, nextNumber: intake.nextNumber, warning: warning)
    }

    func retryAnalysis(_ page: URL? = nil) {
        guard !closed else { return }
        let additions = pages.filter { failedPages[$0.url] != nil && (page == nil || page == $0.url) }
        if !additions.isEmpty { enqueue(additions) }
    }

    func removeFailure(_ page: URL) {
        guard failedPages.removeValue(forKey: page) != nil, resultCounts[page] == nil else { return }
        pages.removeAll { $0.url == page }
    }

    func failureLabel(_ failure: MediaAnalysisFailure) -> String {
        let host = failure.url.host() ?? ""
        guard let page = pages.first(where: { $0.url == failure.url }) else { return host }
        return "#\(page.number)  \(host)"
    }

    private func enqueue(_ additions: [MediaLinkIntake.Page], nextNumber: Int? = nil, warning: String? = nil) {
        let downloader: MediaDownloader
        do {
            downloader = try MediaDownloader(tools: tools)
        } catch {
            self.error = UserMessages.describeActivity(error)
            return
        }
        if let nextNumber {
            urls = ""
            nextPageNumber = nextNumber
        }
        for page in additions {
            if failedPages.removeValue(forKey: page.url) != nil { continue }
            pages.append(page)
        }
        pending += additions.map(\.url)
        error = warning
        startNext(downloader)
    }

    private func startNext(_ downloader: MediaDownloader) {
        let mode = images
        while running.count < MediaDownloader.analysisConcurrency,
            let page = pending.first(where: { !running.contains($0) })
        {
            running.insert(page)
            let id = UUID()
            workers[id] = Task {
                defer { workers[id] = nil }
                do {
                    let result = try await downloader.analyze(urls: [page], images: mode)
                    guard !Task.isCancelled else { return }
                    failedPages[page] = result.failures.first
                    let added = result.sources.filter { seen.insert($0.id).inserted }
                    if !added.isEmpty {
                        resultCounts[page] = added.count
                        let offset = pages.prefix { $0.url != page }.reduce(0) { $0 + (resultCounts[$1.url] ?? 0) }
                        sources.insert(contentsOf: added, at: offset)
                    }
                    selectedIDs.formUnion(
                        added.compactMap { source in
                            guard !source.isPlaylistEntry else { return nil }
                            if !isAudioOnly, let resolution, !source.resolutions.contains(resolution) { return nil }
                            if let subtitle, !source.subtitles.contains(subtitle) { return nil }
                            return source.id
                        })
                    if selectedIDs.isEmpty { normalizeOptions() }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = UserMessages.describeActivity(error)
                }
                if resultCounts[page] == nil && failedPages[page] == nil {
                    pages.removeAll { $0.url == page }
                }
                running.remove(page)
                pending.removeAll { $0 == page }
                startNext(downloader)
            }
        }
    }

    func showThumbnail(_ source: MediaSource) {
        guard !closed, seen.contains(source.id), let url = source.thumbnailURL else { return }
        visibleThumbnails[source.id] = url
        if thumbnails[url] != nil {
            touchThumbnail(url)
            return
        }
        guard !thumbnailQueue.contains(url) else { return }
        if let id = loadingThumbnails[url], thumbnailBatches[id]?.isCancelled != true { return }
        thumbnailQueue.append(url)
        loadThumbnails()
    }

    func hideThumbnail(_ id: String) {
        guard let url = visibleThumbnails.removeValue(forKey: id), !visibleThumbnails.values.contains(url) else {
            return
        }
        thumbnailQueue.removeAll { $0 == url }
        if let batch = loadingThumbnails[url] { cancelIfHidden(batch) }
    }

    private func cancelIfHidden(_ batch: UUID) {
        let remaining = loadingThumbnails.filter { $0.value == batch }
        if !remaining.isEmpty && !visibleThumbnails.values.contains(where: { remaining[$0] != nil }) {
            thumbnailBatches[batch]?.cancel()
        }
    }

    private func touchThumbnail(_ url: URL) {
        thumbnailRecency.removeAll { $0 == url }
        thumbnailRecency.append(url)
        if thumbnailRecency.count > Self.maximumThumbnails {
            let index = thumbnailRecency.firstIndex { !visibleThumbnails.values.contains($0) } ?? 0
            thumbnails[thumbnailRecency.remove(at: index)] = nil
        }
    }

    private func loadThumbnails() {
        guard !thumbnailQueue.isEmpty, !closed, loadingThumbnails.count < Self.thumbnailBatchSize,
            !thumbnailBatches.values.contains(where: { $0.isCancelled })
        else { return }
        if let thumbnailDelay {
            if thumbnailQueue.count >= Self.thumbnailBatchSize - loadingThumbnails.count { thumbnailDelay.cancel() }
            return
        }
        thumbnailDelay = Task {
            defer {
                thumbnailDelay = nil
                loadThumbnails()
            }
            // Coalesce newly visible rows and freed slots.
            if thumbnailQueue.count < Self.thumbnailBatchSize - loadingThumbnails.count {
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard !Task.isCancelled, !thumbnailQueue.isEmpty,
                !thumbnailBatches.values.contains(where: { $0.isCancelled })
            else { return }
            let batch = Array(thumbnailQueue.prefix(Self.thumbnailBatchSize - loadingThumbnails.count))
            thumbnailQueue.removeFirst(batch.count)
            let id = UUID()
            for url in batch { loadingThumbnails[url] = id }
            thumbnailBatches[id] = Task { await fetchThumbnails(batch, id: id) }
        }
    }

    private func fetchThumbnails(_ batch: [URL], id: UUID) async {
        defer {
            thumbnailBatches[id] = nil
            loadingThumbnails = loadingThumbnails.filter { $0.value != id }
            loadThumbnails()
        }
        do {
            let downloader = try MediaDownloader(tools: tools)
            let images = try await downloader.thumbnails(at: batch) { [self] url, image in
                await receivedThumbnail(image, at: url, batch: id)
            }
            if images.count < batch.count { Logger(category: "downloads").info("Some thumbnails unavailable") }
        } catch {
            if Task.isCancelled { return }
            Logger(category: "downloads").info(
                "Thumbnail unavailable: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func receivedThumbnail(_ image: CGImage?, at url: URL, batch: UUID) {
        guard !Task.isCancelled else { return }
        loadingThumbnails[url] = nil
        if let image, visibleThumbnails.values.contains(url) {
            thumbnails[url] = image
            touchThumbnail(url)
        }
        cancelIfHidden(batch)
        loadThumbnails()
    }

    /// Detection reveals no clipboard contents.
    func checkClipboard(_ name: NSPasteboard.Name = .general) async {
        guard urls.isEmpty else { return }
        let probableURL = \NSPasteboard.DetectedValues.probableWebURL
        do {
            clipboardHasURL = try await NSPasteboard(name: name).detectedPatterns(for: [probableURL])
                .contains(probableURL)
        } catch {
            clipboardHasURL = false
            Logger(category: "downloads").info(
                "Clipboard detection failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    func pasteClipboardURLs(_ name: NSPasteboard.Name = .general) {
        guard urls.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let text = NSPasteboard(name: name).string(forType: .string)
        else { return }
        clipboardHasURL = false
        urls = text
        analyze()
    }

    func addDroppedURLs(_ dropped: [URL]) {
        addDroppedLinks(dropped.map(\.absoluteString))
    }

    func addDroppedLinks(_ dropped: [String]) {
        guard !closed, !dropped.isEmpty else { return }
        let existing = urls.trimmingCharacters(in: .whitespacesAndNewlines)
        urls = ([existing].filter { !$0.isEmpty } + dropped).joined(separator: "\n")
        analyze()
    }

    func cancelAnalysis(restoringAllPages: Bool = false) {
        for task in workers.values { task.cancel() }
        running.removeAll()
        let stopped = restoringAllPages ? pages.map(\.url.absoluteString) : pending.map(\.absoluteString)
        let stoppedPages = Set(pending)
        pages.removeAll { stoppedPages.contains($0.url) }
        let draft = hasDraft ? [urls] : []
        pending.removeAll()
        if !closed && !stopped.isEmpty { urls = (stopped + draft).joined(separator: "\n") }
    }

    func submitURLs(_ start: StartDownloads) {
        if editingID != nil {
            commitName()
            return
        }
        if hasDraft { analyze() } else { download(start) }
    }

    func download(_ start: StartDownloads) {
        commitName()
        guard canDownload else { return }
        normalizeOptions()
        let selections = selectedSources.map { source in
            let ranges = kind == .video ? videoRanges[source.id] ?? [] : []
            return MediaDownloadSelection(
                source: source, format: ranges.isEmpty ? format : .mp4, resolution: resolution,
                subtitle: ranges.isEmpty ? subtitle : nil, subtitleFormat: subtitleFormat,
                audioBitrate: format.acceptsAudioBitrate ? audioBitrate : nil, customName: customNames[source.id],
                videoRanges: ranges)
        }
        let request = MediaDownloadRequest(destination: destination, selections: selections)
        guard let started = submit(request, start) else { return }
        downloads += selections.indices.map {
            Download(request: request, batchID: started.batchID, index: $0)
        }
        Task { [weak self] in
            let outcome = await started.task.value
            self?.finish(started.batchID, outcome: outcome)
        }
        removeSources(selectedIDs)
    }

    func removeSources(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        if let editingID, ids.contains(editingID) { cancelName() }
        for id in ids {
            customNames[id] = nil
            videoRanges[id] = nil
            hideThumbnail(id)
        }
        var offset = 0
        for (page, _) in pages {
            guard let count = resultCounts[page] else { continue }
            let remaining = sources[offset..<(offset + count)].count { !ids.contains($0.id) }
            resultCounts[page] = remaining == 0 ? nil : remaining
            offset += count
        }
        let retainedPages = Set(pending).union(failedPages.keys)
        pages.removeAll { resultCounts[$0.url] == nil && !retainedPages.contains($0.url) }
        sources.removeAll { ids.contains($0.id) }
        seen.subtract(ids)
        selectedIDs.subtract(ids)
        let retained = Set(sources.compactMap(\.thumbnailURL))
        thumbnailRecency.removeAll { !retained.contains($0) }
        thumbnails = thumbnails.filter { retained.contains($0.key) }
        normalizeOptions()
        if !hasDraft { urls = "" }
    }

    func canRetry(_ download: Download, progress: JobCenter.ActiveBatch?) -> Bool {
        if download.outcome != nil { return download.retryable }
        // Receipts precede commits. Await final output stamps.
        return download.receipt == nil && JobCenter.DownloadSession.canRetry(outcome(of: download, progress: progress))
    }

    func retry(_ id: Download.ID, progress: JobCenter.ActiveBatch? = nil, _ start: StartDownloads) {
        guard let download = downloads.first(where: { $0.id == id }), canRetry(download, progress: progress) else {
            return
        }
        let request = MediaDownloadRequest(destination: download.destination, selections: [download.selection])
        let started = submit(request) { request in
            if let onRetryFromBatch {
                return try onRetryFromBatch(request, download.batchID, [download.index])
            }
            return try start(request)
        }
        guard let started else { return }
        let origin = JobCenter.RetryOrigin(parentBatchID: download.batchID, itemIndices: [download.index])
        followRetry(origin, request: request, started: started)
    }

    func followRetry(
        _ origin: JobCenter.RetryOrigin, request: MediaDownloadRequest?,
        started: (batchID: UUID, task: Task<BatchOutcome?, Never>)
    ) {
        guard !closed else { return }
        for position in downloads.indices where downloads[position].batchID == origin.parentBatchID {
            let row = downloads[position]
            guard let index = origin.itemIndices.firstIndex(of: row.index) else { continue }
            if let request {
                downloads[position].request = request
                downloads[position].originalIndex = nil
            } else {
                downloads[position].originalIndex = row.index
            }
            downloads[position].batchID = started.batchID
            downloads[position].index = index
            downloads[position].outcome = nil
            downloads[position].outputStamps = [:]
            downloads[position].retryable = false
        }
        Task { [weak self] in
            let outcome = await started.task.value
            self?.finish(started.batchID, outcome: outcome)
        }
    }

    func decline(_ batchID: UUID, indices: Set<Int>) {
        for position in downloads.indices
        where downloads[position].batchID == batchID
            && indices.contains(downloads[position].index)
        {
            downloads[position].outcome = .failed(.cancelled)
            downloads[position].retryable = false
        }
    }

    private func submit(_ request: MediaDownloadRequest, _ start: StartDownloads) -> (
        batchID: UUID, task: Task<BatchOutcome?, Never>
    )? {
        guard !closed else { return nil }
        do {
            return try start(request)
        } catch {
            self.error = UserMessages.describeDownloadRequestError(error)
            return nil
        }
    }

    private static func committedStamps(_ batch: BatchOutcome) -> [Int: [URL: FileStamp]] {
        guard batch.operation == .folderDownloadMedia else { return [:] }
        if let record = batch.record,
            record.id != batch.batchID || record.operation != batch.operation || record.undone
        {
            return [:]
        }
        let commits = batch.downloadCommits.isEmpty ? batch.record?.items ?? [] : batch.downloadCommits
        var created: [String: [FileStamp?]] = [:]
        for case .derived(let path, let stamp) in commits { created[path, default: []].append(stamp) }
        var claims: [String: [(index: Int, url: URL, stamp: FileStamp?)]] = [:]
        for (index, result) in batch.outcomes.enumerated() {
            guard case .succeeded(let outputs, _) = result else { continue }
            let details = batch.details.indices.contains(index) ? batch.details[index].outputStamps : [:]
            for url in outputs { claims[url.path, default: []].append((index, url, details[url])) }
        }
        var verified: [Int: [URL: FileStamp]] = [:]
        for (path, rows) in claims {
            guard let commits = created[path] else { continue }
            for row in rows {
                // Only unambiguous paths allow history alone.
                let fallback = rows.count == 1 && commits.count == 1 ? commits[0] : nil
                guard let stamp = row.stamp ?? fallback, stamp.hasSameIdentity(as: stamp),
                    commits.count(where: { $0 == stamp }) == 1,
                    rows.count(where: { $0.stamp == stamp }) <= 1
                else { continue }
                verified[row.index, default: [:]][row.url] = stamp
            }
        }
        return verified
    }

    private func finish(_ batchID: UUID, outcome: BatchOutcome?) {
        let created = outcome.map(Self.committedStamps) ?? [:]
        let mappings = pendingRenames.removeValue(forKey: batchID) ?? []
        for position in downloads.indices
        where downloads[position].batchID == batchID && downloads[position].outcome == nil {
            let index = downloads[position].index
            downloads[position].outcome =
                outcome.flatMap { $0.outcomes.indices.contains(index) ? $0.outcomes[index] : nil }
                ?? .failed(.cancelled)
            if downloads[position].selection.source.galleryCount == nil {
                downloads[position].outputStamps = created[index] ?? [:]
                Self.applyRenames(mappings, to: &downloads[position])
            }
            downloads[position].retryable = outcome.map { JobCenter.DownloadSession.canRetry($0, at: index) } ?? false
        }
    }

    private func outcome(of download: Download, progress: JobCenter.ActiveBatch?) -> ItemOutcome? {
        if let outcome = download.outcome { return outcome }
        guard let progress, progress.batchID == download.batchID,
            progress.itemOutcomes.indices.contains(download.index)
        else { return nil }
        return progress.itemOutcomes[download.index]
    }

    func status(of download: Download, progress: JobCenter.ActiveBatch?) -> DownloadStatus {
        let title = download.selection.source.title
        switch outcome(of: download, progress: progress) {
        case .succeeded(let outputs, _): return .done(outputs)
        case .failed(.invalidInput(.unpreservedStreams)): return .decision
        case .failed(.cancelled): return .cancelled
        case .failed(let error): return .failed(UserMessages.describeDownloadFailure(error, title: title))
        case .skipped(let reason): return .skipped(UserMessages.describe(reason, file: title))
        case nil: break
        }
        let index = download.index
        guard let progress, progress.batchID == download.batchID,
            progress.itemPhases.indices.contains(index), progress.itemPhases[index] != .queued
        else { return .queued }
        let fraction = progress.stageFractions.indices.contains(index) ? progress.stageFractions[index] : nil
        return .running(progress.itemPhases[index], fraction: fraction)
    }

    func close() async {
        closed = true
        cancelAnalysis()
        clearResults()
        for task in Array(workers.values) { await task.value }
        await thumbnailDelay?.value
        for worker in Array(thumbnailBatches.values) { await worker.value }
    }
}

enum MediaDownloadKind: String, Codable {
    case video, audio, images

    var formats: [MediaDownloadFormat] {
        self == .images ? [.source] : MediaDownloadFormat.allCases.filter { $0.audioOnly == (self == .audio) }
    }
}

struct MediaDownloadView: View {
    @Bindable var model: MediaDownloadModel
    let close: () -> Void
    let start: MediaDownloadModel.StartDownloads
    let progress: (UUID) -> JobCenter.ActiveBatch?
    @FocusState private var urlsFocused: Bool
    @FocusState private var resultsFocused: Bool
    @State private var highlightedID: String?
    @FocusState private var focusedName: String?
    @State private var trimming: MediaSource?

    private var linkPrompt: LocalizedStringKey {
        if model.canDownload { return "Paste another link or press Return to download the selection" }
        if model.isAnalyzing || !model.sources.isEmpty || !model.downloads.isEmpty { return "Add more links" }
        return "Paste links separated by spaces or new lines"
    }

    var body: some View {
        VStack(spacing: 0) {
            urlBar
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            options
            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 520)
        .dropDestination(for: URL.self) { dropped, _ in
            model.addDroppedURLs(dropped)
        }
        .dropDestination(for: String.self) { dropped, _ in
            model.addDroppedLinks(dropped)
        }
        .task { await model.checkClipboard() }
        .sheet(item: $trimming) { source in
            DownloadTrimSheet(source: source, ranges: model.videoRanges[source.id] ?? []) {
                model.setVideoRanges($0, for: source)
            }
        }
        .onAppear {
            if model.editingID == nil { urlsFocused = true }
        }
        .onChange(of: model.urlFocusRequest) { urlsFocused = true }
        .onKeyPress(keys: ["l"], phases: .down) { key in
            guard key.modifiers == .command else { return .ignored }
            urlsFocused = true
            return .handled
        }
        .onChange(of: model.selectedIDs) { model.normalizeOptions() }
        .onChange(of: model.kind) { model.normalizeOptions() }
        .onChange(of: focusedName) { previous, current in
            if previous == model.editingID, current == nil { model.commitName() }
        }
    }

    private var urlBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Media Type", selection: $model.kind) {
                    Text("Video").tag(MediaDownloadKind.video)
                    Text("Audio Only").tag(MediaDownloadKind.audio)
                    Text("Images").tag(MediaDownloadKind.images)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .disabled(model.isAnalyzing)
                Spacer()
                if !model.isAnalyzing && (!model.sources.isEmpty || !model.failures.isEmpty) {
                    Button("Clear Results") { model.clearResults() }
                        .buttonStyle(.link)
                }
            }
            HStack(alignment: .top, spacing: 10) {
                TextField(linkPrompt, text: Binding(get: { model.urls }, set: { model.editURLs($0) }), axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($urlsFocused)
                    .onSubmit { model.submitURLs(start) }
                    .onKeyPress(.downArrow) {
                        guard !model.hasDraft, let first = model.sources.first else { return .ignored }
                        highlightedID = first.id
                        resultsFocused = true
                        return .handled
                    }
                    .accessibilityLabel(Text("Paste links separated by spaces or new lines"))
                let retry = model.canRetryAnalysis
                Button(retry ? String(localized: "Retry Failed Links") : String(localized: "Analyze")) {
                    if retry { model.retryAnalysis() } else { model.analyze() }
                    urlsFocused = true
                }
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: .command)
                .help(retry ? String(localized: "Retry Failed Links (⌘R)") : String(localized: "Analyze Links (⌘R)"))
                .disabled(!model.canAnalyze && !retry)
            }
            if model.isAnalyzing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Analyzing…")
                    if model.waitingCount > 0 {
                        Text("\(model.waitingCount) waiting").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Stop Analysis") { model.cancelAnalysis() }
                }
                .font(.callout)
            }
        }
        .padding(16)
    }

    @ViewBuilder private var content: some View {
        if model.sources.isEmpty && model.downloads.isEmpty && model.failures.isEmpty && model.error == nil {
            if model.isAnalyzing {
                List(model.pending, id: \.self) { page in
                    Text(page.host() ?? "").foregroundStyle(.secondary)
                }
                .listStyle(.inset)
            } else {
                ContentUnavailableView {
                    Label(
                        model.images
                            ? String(localized: "Paste or drop gallery links")
                            : String(localized: "Paste or drop video links"),
                        systemImage: "arrow.down.circle")
                } actions: {
                    if model.clipboardHasURL, model.urls.isEmpty {
                        Button {
                            model.pasteClipboardURLs()
                        } label: {
                            Label("Paste Links from Clipboard", systemImage: "doc.on.clipboard")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                }
            }
        } else {
            List(selection: $highlightedID) {
                if let error = model.error { ProblemLabel(text: error) }
                failureList
                if !model.sources.isEmpty {
                    Section {
                        ForEach(model.sources) { source in sourceRow(source).tag(source.id) }
                    } header: {
                        HStack {
                            Text("\(model.selectedIDs.count) of \(model.sources.count) selected")
                            Spacer()
                            let allSelected = model.selectedIDs.count == model.sources.count
                            Button(allSelected ? String(localized: "Clear Selection") : String(localized: "Select All"))
                            {
                                model.selectedIDs = allSelected ? [] : Set(model.sources.map(\.id))
                            }
                            .buttonStyle(.link)
                        }
                        if model.exceedsSelectionLimit {
                            ProblemLabel(
                                text: String(localized: String.LocalizationValue(MediaDownloader.selectionLimitMessage))
                            )
                        }
                    }
                }
                if !model.downloads.isEmpty {
                    Section {
                        ForEach(model.downloads) { download in downloadRow(download) }
                    } header: {
                        HStack {
                            Text("Downloads")
                            Spacer()
                            if model.onRequestRename != nil, model.hasSavedFiles {
                                Button("Rename Downloaded Files…", action: model.requestRename)
                                    .buttonStyle(.link)
                                    .disabled(!model.canRenameDownloads)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .alternatingRowBackgrounds(.disabled)
            .focused($resultsFocused)
            .onDeleteCommand {
                guard model.editingID == nil, let highlightedID else { return }
                removeSource(highlightedID)
            }
            .onKeyPress(keys: [.space], phases: .down) { key in
                guard key.modifiers.isEmpty, model.editingID == nil, let highlightedID,
                    model.sources.contains(where: { $0.id == highlightedID })
                else { return .ignored }
                model.selectedIDs.formSymmetricDifference([highlightedID])
                return .handled
            }
        }
    }

    private func removeSource(_ id: String) {
        guard let index = model.sources.firstIndex(where: { $0.id == id }) else { return }
        model.removeSources([id])
        if model.sources.isEmpty {
            highlightedID = nil
            urlsFocused = true
        } else {
            highlightedID = model.sources[min(index, model.sources.count - 1)].id
        }
    }

    private func downloadRow(_ download: MediaDownloadModel.Download) -> some View {
        let status = model.status(of: download, progress: progress(download.batchID))
        return HStack(spacing: 12) {
            statusSymbol(status)
            VStack(alignment: .leading, spacing: 4) {
                Text(download.displayName).lineLimit(1).truncationMode(.middle)
                    .help(download.selection.source.title)
                switch status {
                case .queued:
                    Text(UserMessages.describe(ItemPhase.queued)).font(.caption).foregroundStyle(.secondary)
                case .running(let phase, let fraction):
                    HStack(spacing: 8) {
                        ProgressView(value: fraction)
                            .controlSize(.small)
                            .accessibilityLabel(Text(download.selection.source.title))
                        Text(UserMessages.describe(phase)).font(.caption).foregroundStyle(.secondary)
                            .fixedSize()
                    }
                case .done:
                    Text(Self.completionText(download))
                        .font(.caption).foregroundStyle(.secondary)
                case .decision:
                    Text("Review download in Activity.").font(.caption).foregroundStyle(.secondary)
                case .failed(let message):
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(1).truncationMode(.tail)
                        .help(message)
                case .skipped(let message):
                    Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(message)
                case .cancelled:
                    Text(String(localized: "Cancelled.", comment: "Activity status"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            switch status {
            case .done:
                Button(String(localized: "Show in Finder", comment: "Activity button")) {
                    let outputs = model.finderURLs(for: download.id, progress: progress(download.batchID))
                    guard !outputs.isEmpty else { return }
                    NSWorkspace.shared.activateFileViewerSelecting(outputs)
                }
            case .failed where model.canRetry(download, progress: progress(download.batchID)):
                Button(String(localized: "Retry")) {
                    model.retry(download.id, progress: progress(download.batchID), start)
                }
            default:
                EmptyView()
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func statusSymbol(_ status: MediaDownloadModel.DownloadStatus) -> some View {
        Group {
            switch status {
            case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
            case .running: Image(systemName: "arrow.down.circle").foregroundStyle(.tint)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            case .decision: Image(systemName: "questionmark.circle").foregroundStyle(.tint)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            case .cancelled, .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
            }
        }
        .font(.title3)
        .frame(width: 24)
        .accessibilityHidden(true)
    }

    private static func completionText(_ download: MediaDownloadModel.Download) -> String {
        var parts = [String(localized: "Done.", comment: "Activity status")]
        if let receipt = download.receipt {
            if let size = receipt.dimensions { parts.append("\(size.width) × \(size.height)") }
            for codec in [receipt.videoCodec, receipt.audioCodec].compactMap({ $0 }) where codec != "none" {
                guard let name = codec.split(separator: ".").first, name.count <= 16,
                    name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
                else { continue }
                parts.append(name == "h264" ? "H.264" : name.uppercased())
            }
        }
        if download.selection.format.audioOnly, let file = download.savedFile,
            let bytes = download.outputStamps[file]?.size
        {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    private func sourceRow(_ source: MediaSource) -> some View {
        let selected = Binding(
            get: { model.selectedIDs.contains(source.id) },
            set: {
                if $0 { model.selectedIDs.insert(source.id) } else { model.selectedIDs.remove(source.id) }
            })
        return HStack(spacing: 12) {
            Toggle(isOn: selected) { Text("Download \(source.title)") }
                .toggleStyle(.checkbox)
                .labelsHidden()
            Group {
                if let url = source.thumbnailURL, let thumbnail = model.thumbnails[url] {
                    Image(decorative: thumbnail, scale: 1).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: source.galleryCount == nil ? "play.rectangle" : "photo.on.rectangle")
                        .font(.title2).foregroundStyle(.secondary)
                }
            }
            .frame(width: 64, height: 36)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
            .onTapGesture { selected.wrappedValue.toggle() }
            VStack(alignment: .leading, spacing: 3) {
                nameField(source)
                Text(Self.details(source, audioOnly: model.isAudioOnly).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .onTapGesture { selected.wrappedValue.toggle() }
            }
            Spacer(minLength: 0)
            if model.kind == .video {
                let canTrim = (0.1...Double(Int32.max)).contains(source.duration ?? 0)
                Button {
                    model.commitName()
                    trimming = source
                } label: {
                    if let ranges = model.videoRanges[source.id] {
                        let total = MediaDownloadSelection.duration(of: ranges)
                        Label("Trimmed to \(Timecode.string(total, fractionDigits: 1))", systemImage: "scissors")
                    } else {
                        Label("Trim…", systemImage: "scissors")
                    }
                }
                .fixedSize()
                .disabled(!canTrim)
                .help(
                    canTrim ? String(localized: "Trim") : String(localized: "Trimming requires a known video length."))
            }
            removeButton(source.title) { removeSource(source.id) }
        }
        .padding(.vertical, 4)
        .onAppear { model.showThumbnail(source) }
        .onDisappear { model.hideThumbnail(source.id) }
        .contextMenu {
            Button("Rename") { model.editName(source) }
            Link("Open Source Page", destination: source.webpageURL)
        }
    }

    private func nameField(_ source: MediaSource) -> some View {
        let name = model.customNames[source.id] ?? source.title
        return HStack(spacing: 6) {
            if model.editingID == source.id {
                TextField("Name", text: $model.nameDraft)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedName, equals: source.id)
                    .onAppear { focusedName = source.id }
                    .onSubmit { model.commitName() }
                    .onExitCommand { model.cancelName() }
            } else {
                Button {
                    model.editName(source)
                } label: {
                    HStack(spacing: 4) {
                        Text(name).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "pencil").foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Rename “\(name)”"))
                .help(String(localized: "Click to change the saved name.") + "\n" + source.title)
            }
            Group {
                if model.images {
                    Image(systemName: "folder").accessibilityLabel(Text("Folder"))
                } else if model.kind == .video, model.videoRanges[source.id] != nil {
                    Text(verbatim: ".mp4")
                } else if model.format == .source || model.format == .audio {
                    Text("Original Format")
                } else {
                    Text(verbatim: "." + model.format.rawValue)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize()
        }
    }

    private func removeButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel(Text("Remove from List"))
        .accessibilityValue(Text(verbatim: title))
        .help("Remove from List")
    }

    @ViewBuilder private var failureList: some View {
        if !model.failures.isEmpty {
            DisclosureGroup(String(localized: "URLs that could not be analyzed")) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.failures, id: \.url) { failure in
                            let label = model.failureLabel(failure)
                            HStack {
                                Text(verbatim: "\(label) — \(UserMessages.downloadReason(failure.message))")
                                    .textSelection(.enabled)
                                Spacer()
                                Button("Retry") { model.retryAnalysis(failure.url) }
                                    .buttonStyle(.link)
                                    .accessibilityValue(Text(verbatim: label))
                                removeButton(label) { model.removeFailure(failure.url) }
                            }
                            .focusable()
                            .onDeleteCommand { model.removeFailure(failure.url) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 90)
            }
            .font(.callout)
        }
    }

    @ViewBuilder private var options: some View {
        if model.images {
            Text("Original images are saved in a new folder with a source record. Select galleries before downloading.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        } else {
            let trimmed = model.trimmedCount
            let allTrimmed = trimmed > 0 && trimmed == model.selectedIDs.count
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .bottom, spacing: 16) {
                    option(String(localized: "Format")) {
                        Picker("Format", selection: allTrimmed ? .constant(.mp4) : $model.format) {
                            let formats = model.kind.formats
                            Section("No Re-encoding") {
                                ForEach(formats.filter { !$0.requiresReencoding }, id: \.self) { format in
                                    Text(Self.formatTitle(format)).tag(format)
                                }
                            }
                            Section("Converts If Needed") {
                                ForEach(formats.filter(\.requiresReencoding), id: \.self) { format in
                                    Text(Self.formatTitle(format)).tag(format)
                                }
                            }
                        }
                        .fixedSize()
                        .disabled(allTrimmed)
                    }
                    if model.format.acceptsAudioBitrate {
                        option(String(localized: "Quality")) {
                            Picker("Quality", selection: $model.audioBitrate) {
                                if model.format == .opus {
                                    Text("Standard (192 kbps)").tag(nil as Int?)
                                } else {
                                    Text("Standard").tag(nil as Int?)
                                }
                                ForEach(model.format.supportedAudioBitrates.filter { $0 != 192 }, id: \.self) {
                                    Text("\($0) kbps").tag(Optional($0))
                                }
                            }
                            .fixedSize()
                            .help(String(localized: "Applies when the audio is converted."))
                        }
                    }
                    if !model.isAudioOnly {
                        option(String(localized: "Resolution")) {
                            Picker("Resolution", selection: $model.resolution) {
                                Text("Best available").tag(nil as Int?)
                                ForEach(model.resolutions, id: \.self) { resolution in
                                    Text(model.resolutionTitle(resolution)).tag(Optional(resolution))
                                }
                            }
                            .fixedSize()
                            .disabled(model.sources.isEmpty)
                        }
                    }
                    option(String(localized: "Subtitles")) {
                        HStack(spacing: 6) {
                            Picker("Subtitles", selection: $model.subtitle) {
                                Text("Off").tag(nil as MediaSubtitle?)
                                ForEach(model.subtitles, id: \.self) { subtitle in
                                    Text(Self.subtitleTitle(subtitle)).tag(Optional(subtitle))
                                }
                            }
                            .fixedSize()
                            .disabled(model.subtitles.isEmpty)
                            if model.subtitle != nil {
                                Picker("Subtitle file", selection: $model.subtitleFormat) {
                                    ForEach(MediaSubtitleFormat.allCases, id: \.self) { format in
                                        Text(format.rawValue.uppercased()).tag(format)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .fixedSize()
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .labelsHidden()
                VStack(alignment: .leading, spacing: 2) {
                    if trimmed > 0 {
                        Text(
                            "Trimmed videos are re-encoded as MP4 without subtitles. Format and subtitle settings apply to untrimmed videos."
                        )
                    } else {
                        Text(
                            model.format.requiresReencoding
                                ? String(localized: "May re-encode to match the selected format.")
                                : String(localized: "Keeps the original quality without re-encoding.")
                        )
                    }
                    if model.format == .aiff || model.format == .wav {
                        Text("Uncompressed PCM audio can take up much more space than the original.")
                    }
                    if trimmed > 0 || [.mp4, .mov, .webm].contains(model.format) {
                        Text(
                            "Only the first video and audio tracks are saved. Activity asks before leaving out extra tracks or embedded subtitles."
                        )
                    }
                    if !model.isAudioOnly, model.resolutionsDiffer {
                        Text("The selected items share no resolution, so each downloads at its best.")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(16)
        }
    }

    private func option<Control: View>(_ title: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            control()
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Label {
                Text(model.destination.displayName).lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: "folder.fill").foregroundStyle(.secondary)
            }
            .help(model.destination.path(percentEncoded: false))
            .accessibilityLabel(Text("Save to \(model.destination.displayName)"))
            Button(String(localized: "Choose…", comment: "Choose a download folder")) { chooseDestination() }
                .accessibilityLabel(Text("Choose Download Folder"))
            Spacer()
            Button(
                model.downloads.isEmpty
                    ? String(localized: "Cancel", comment: "Panel button")
                    : String(localized: "Close", comment: "Panel button"),
                action: close
            )
            .keyboardShortcut(model.editingID == nil ? .cancelAction : nil)
            Button(String(localized: "Download")) {
                model.download(start)
                urlsFocused = true
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(model.editingID == nil && !model.hasDraft ? .defaultAction : nil)
            .disabled(!model.canDownload)
        }
        .padding(16)
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = model.destination
        panel.prompt = String(localized: "Choose", comment: "Download folder panel button")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.destination = folder
    }

    private static func formatTitle(_ format: MediaDownloadFormat) -> String {
        switch format {
        case .source, .audio: String(localized: "Original Format")
        case .webm: "WebM"
        case .opus: "Opus"
        default: format.rawValue.uppercased()
        }
    }

    private static func subtitleTitle(_ subtitle: MediaSubtitle) -> String {
        let language = Locale.current.localizedString(forLanguageCode: subtitle.language) ?? subtitle.language
        return subtitle.automatic
            ? String(localized: "\(language) (automatic)")
            : String(localized: "\(language) (authored)")
    }

    private static func details(_ source: MediaSource, audioOnly: Bool) -> [String] {
        var details = [source.webpageURL.host() ?? source.webpageURL.absoluteString]
        if let duration = duration(source.duration) { details.append(duration) }
        if !audioOnly, let largest = source.videoDimensions.max(by: { $0.height < $1.height }) {
            details.append("\(largest.width) × \(largest.height)")
        }
        if let count = source.galleryCount {
            details.append(String(localized: "\(count) images"))
        } else if source.isPlaylistEntry {
            details.append(String(localized: "Playlist entry"))
        }
        return details
    }

    private static func duration(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return nil }
        let total = Int(seconds)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
