import AVFoundation
import CoreImage
import Engine
import Observation
import SwiftUI
import os

enum EditorCategory: String, CaseIterable {
    case video, adjust, styles, crop, markup

    var title: String {
        switch self {
        case .video: String(localized: "Video")
        case .adjust: String(localized: "Adjust")
        case .styles: String(localized: "Styles")
        case .crop: String(localized: "Crop")
        case .markup: String(localized: "Markup")
        }
    }
}

struct EditorValues: Equatable {
    private var singlePhoto = ImageEdit()
    var photoEdits: [URL: ImageEdit] = [:]
    var selectedPhoto: URL?
    var sources: [VideoEditSource] = []
    var photo: ImageEdit {
        get { selectedPhoto.flatMap { photoEdits[$0] } ?? singlePhoto }
        set {
            if let selectedPhoto { photoEdits[selectedPhoto] = newValue } else { singlePhoto = newValue }
        }
    }
    var resolution = 0
    var segments: [VideoSegment] = []
    var selectedID: UUID?
    var overlays: [TimedOverlay] = []
    var selectedOverlayIDs: Set<UUID> = []
    /// Handles and styling need exactly one.
    var selectedOverlayID: UUID? {
        get { selectedOverlayIDs.count == 1 ? selectedOverlayIDs.first : nil }
        set { selectedOverlayIDs = newValue.map { [$0] } ?? [] }
    }
    var music: BackgroundMusic?

    var selectedIndex: Int? { segments.firstIndex { $0.id == selectedID } }
    var start: Double {
        get { selectedIndex.map { segments[$0].start } ?? 0 }
        set { if let selectedIndex { segments[selectedIndex].start = newValue } }
    }
    var end: Double {
        get { selectedIndex.map { segments[$0].end } ?? 0 }
        set { if let selectedIndex { segments[selectedIndex].end = newValue } }
    }
    var speed: Double {
        get { selectedIndex.map { segments[$0].speed } ?? 1 }
        set { if let selectedIndex { segments[selectedIndex].speed = newValue } }
    }
    var volume: Double {
        get { selectedIndex.map { segments[$0].volume } ?? 1 }
        set { if let selectedIndex { segments[selectedIndex].volume = newValue } }
    }
    var fadeIn: Double {
        get { selectedIndex.map { segments[$0].fadeIn } ?? 0 }
        set { if let selectedIndex { segments[selectedIndex].fadeIn = newValue } }
    }
    var fadeOut: Double {
        get { selectedIndex.map { segments[$0].fadeOut } ?? 0 }
        set { if let selectedIndex { segments[selectedIndex].fadeOut = newValue } }
    }
    var freezeDuration: Double {
        get { selectedIndex.flatMap { segments[$0].freezeDuration } ?? 0 }
        set {
            if let selectedIndex, segments[selectedIndex].isFreeze { segments[selectedIndex].freezeDuration = newValue }
        }
    }
    var videoAdjustments: MediaAdjustments {
        get { selectedIndex.map { segments[$0].adjustments } ?? MediaAdjustments() }
        set { if let selectedIndex { segments[selectedIndex].adjustments = newValue } }
    }
    var video: VideoEdit {
        var edit = VideoEdit(start: 0, end: segments.map(\.end).max() ?? 0, trimMode: .exact)
        edit.geometry = photo.geometry
        edit.resize = resolution == 0 ? nil : .lines(resolution)
        edit.segments = segments
        edit.sources = sources.isEmpty ? nil : sources
        edit.sourceStamp = photo.sourceStamp
        edit.overlays = overlays
        edit.music = music
        return edit
    }
}

struct EditorInteraction: Hashable {
    fileprivate let id = UUID()
}

@Observable @MainActor
final class MediaEditorModel {
    let saveSessionID = UUID()
    var url: URL { values.selectedPhoto ?? initialURLs[0] }
    let initialURLs: [URL]
    let isVideo: Bool
    let settings: Engine.Settings
    let staging: StagingArea
    var values = EditorValues()
    var initialVideoRange: ClosedRange<Double>?
    var category: EditorCategory {
        didSet {
            if !isVideo, category == .markup, oldValue != .markup { inspectorGeneration += 1 }
        }
    }
    /// Dismissals can outlive a Markup round-trip.
    private(set) var inspectorGeneration = 0
    var original = false
    /// Remembered for this window only.
    var inspectorShown = true
    var photoZoom: PhotoZoomState = .fit
    /// Where Z returns from 100%.
    var zoomBeforeActualSize: PhotoZoomState?
    var zoom: Double {
        get {
            switch photoZoom {
            case .fit: Self.photoZoomRange.lowerBound
            case .magnification(let level): level / (photoFitScale ?? 1)
            }
        }
        set { setPhotoZoom(newValue) }
    }
    /// Real magnification at Fit, from the preview.
    private(set) var photoFitScale: Double?
    var timelineZoom = 1.0
    var timelineViewportWidth = 600.0
    var playheadRevealRequest: UUID?
    var hoverPosition: Double?
    var cropAspect = 0.0
    var cropPortrait = false
    var markupTool = MarkupTool.select {
        didSet { if markupTool != .select { selectOverlay(nil) } }
    }
    var redactionStyle = RedactionStyle.mosaic
    var markColor = MarkColor.red
    var markSize = MarkSize.medium
    var inkStyles = InkStyle.defaults
    var editingTextID: UUID?
    var markupPaletteCollapsed = false
    /// Plain keys then belong to the palette.
    var markupPaletteFocused = false
    /// Normalized output; insertions centre here.
    var markupVisibleRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var ruler: EditorRuler?
    /// Budget left when drawing hit it.
    var inkLimitBudget: Int?
    /// Why a paste or duplicate failed.
    var markupLimitNotice: String?
    var markupStyleInteraction: EditorInteraction?
    var markupStyleEnd: Task<Void, Never>?
    var position = 0.0
    var duration = 0.0
    var frameDuration = 1.0 / 30
    var sourceSize = CGSize.zero
    var containsHDR = false
    var requiresNewFile = false
    var requiresSDRForGeometry = false
    var hasAudio = false
    var ready = false
    var preparingPlayback = false
    var splitting = false
    var failure: String?
    private var saveTask: Task<BatchOutcome?, Never>?
    private(set) var savingBatchID: UUID?
    /// Save is settling input before its job.
    private var preparingSave = false
    /// A successful save wrote this session's output.
    private var wroteOutput = false
    private(set) var saveFailure: String?
    var frameTask: Task<BatchOutcome?, Never>?
    var frameBatchID: UUID?
    var frameNote: FrameNote?
    var reverseProgress: Double?
    var reverseFailure: String?
    var reverseTask: Task<Void, Never>?
    var silenceLevels: [URL: EditorSilenceAnalysis] = [:]
    var silenceTask: Task<Void, Never>?
    var silenceFailure: String?
    var silenceRule = SilenceRule()
    var showsSilencePreview = false
    var overlayBoundaryTask: Task<Void, Never>?
    var overlayBoundaryGeneration = 0
    var musicTask: Task<Void, Never>?
    var musicFailure: String?
    var musicRevealRequest: UUID?
    var streamConsent: StreamConsentRequest?
    private(set) var consents: [URL: StreamOmission] = [:]
    var invalidFields: Set<String> = []
    var image: CGImage?
    var thumbnails: [CGImage] = []
    private var sourceThumbnails: [URL: [CGImage]] = [:]
    private var thumbnailOrder: [URL] = []
    var player: AVPlayer?
    var playing = false
    var loops = false
    private(set) var playbackRate: Float = 1
    private var sourceWaveforms: [URL: AudioWaveformSnapshot] = [:]
    private var waveformsUnavailable: Set<URL> = []
    private var waveformTask: Task<Void, Never>?
    var playerReady = false
    var muted = false
    private(set) var photoSource: PhotoEditorSource?
    /// Recent subjects, oldest first.
    var styleThumbnailCache: [(subject: StyleThumbnailSubject, images: [MediaStyle: CGImage])] = []
    private var photoDetails: [URL: PhotoEditorDetails] = [:]
    var videoSource: VideoEditorSource?
    var videoSources: [URL: VideoEditorSource] = [:]
    var videoDetails: [URL: VideoEditorDetails] = [:]
    var selectedPhotos: Set<URL> = []
    private var photoCache: [URL: CGImage] = [:]
    private var photoCacheOrder: [URL] = []
    private var selectionTask: Task<Void, Never>?
    var importing = false
    var loadingPhoto = false
    private var baseline = EditorValues()
    /// Values matching what is on disk.
    private var savedValues = EditorValues()
    private var undoValues: [EditorValues] = []
    private var redoValues: [EditorValues] = []
    private(set) var activeInteraction: EditorInteraction?
    private var recordedInteraction: EditorInteraction?
    /// The pointer drag Escape can cancel.
    private(set) var pointerDrag: EditorInteraction?
    private var historyBeforeDrag: (values: EditorValues, undo: [EditorValues], redo: [EditorValues])?
    private var cancelledDrag: EditorInteraction?
    private(set) var closed = false
    private var timeObserver: Any?
    private var playbackEndObserver: (any NSObjectProtocol)?
    private var loadTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var playbackTask: Task<Void, Never>?
    var splitTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var seekTask: Task<Void, Never>?
    private var desiredSeek: Double?
    private var trimBaseline: VideoTimeline?
    private var trimSegment: VideoSegment?
    private var trimStartBoundary = false
    private var trimInteraction: EditorInteraction?
    private var requestedTrim: Double?
    private var trimTask: Task<Void, Never>?
    private var trimRevision = 0
    /// Start and End snap independently.
    private var boundaryInputTasks: [Bool: Task<Void, Never>] = [:]
    private var boundaryInputGenerations: [Bool: Int] = [:]
    private var boundaryInputTail: Task<Void, Never>?
    private var boundaryInputEpoch = 0
    var revision = 0
    private var preparedEdit: VideoEdit?
    private(set) var renderedRevision = -1
    private static let previewTimescale: CMTimeScale = 1_000_000_000
    private static let maximumCachedPhotos = 3
    private static let maximumCachedVideoSources = 8
    private static let maximumCachedPhotoDimension = 1600

    init(url: URL, isVideo: Bool, settings: Engine.Settings, staging: StagingArea) {
        self.initialURLs = [url]
        self.isVideo = isVideo
        self.settings = settings
        self.staging = staging
        category = isVideo ? .video : .adjust
    }

    convenience init(urls: [URL], isVideo: Bool, settings: Engine.Settings, staging: StagingArea) {
        self.init(url: urls[0], isVideo: isVideo, settings: settings, staging: staging)
        initialSelection(urls)
    }

    private func initialSelection(_ urls: [URL]) {
        openingURLs = urls
        selectedPhotos = Set(urls.prefix(1))
    }

    private var openingURLs: [URL] = []
    var photoURLs: [URL] { openingURLs.isEmpty ? initialURLs : openingURLs }
    var sourceDuration: Double {
        guard let index = values.selectedIndex else { return duration }
        let sourceIndex = values.segments[index].sourceIndex
        return values.sources.indices.contains(sourceIndex) ? values.sources[sourceIndex].duration : duration
    }
    var selectedHasAudio: Bool {
        guard let index = values.selectedIndex, values.sources.indices.contains(values.segments[index].sourceIndex)
        else { return hasAudio }
        return videoDetails[values.sources[values.segments[index].sourceIndex].url]?.hasAudio == true
    }
    var sourceFrameDuration: Double {
        guard let index = values.selectedIndex, values.sources.indices.contains(values.segments[index].sourceIndex)
        else { return frameDuration }
        return videoDetails[values.sources[values.segments[index].sourceIndex].url]?.frameDuration ?? frameDuration
    }
    func source(for segment: VideoSegment) -> VideoEditorSource? {
        guard values.sources.indices.contains(segment.sourceIndex) else { return videoSource }
        return videoSources[values.sources[segment.sourceIndex].url]
    }
    var timeline: VideoTimeline? { try? VideoTimeline(edit: values.video, sourceDuration: duration) }
    var outputDuration: Double { timeline?.duration ?? 0 }
    var timelineDuration: Double { trimBaseline?.duration ?? outputDuration }
    var maximumTimelineZoom: Double {
        let speed = values.selectedIndex.map { values.segments[$0].speed } ?? 1
        return max(
            timelineZoom,
            MediaTimeline.maximumZoom(
                duration: timelineDuration, viewport: timelineViewportWidth, interval: sourceFrameDuration / speed))
    }
    var trimming: Bool { trimSegment != nil }

    func timelineRanges() -> [ClosedRange<Double>] {
        guard let reference = trimBaseline ?? timeline else { return [] }
        var ranges: [ClosedRange<Double>] = []
        ranges.reserveCapacity(values.segments.count)
        var cursor = 0.0
        for (segment, original) in zip(values.segments, reference.segments) {
            let left = cursor + (segment.start - original.start) / segment.speed
            let right =
                segment.isFreeze
                ? cursor + segment.outputDuration
                : cursor + (segment.end - original.start) / segment.speed
            ranges.append(left...max(left, right))
            cursor += original.outputDuration
        }
        return ranges
    }

    static let photoZoomRange = 1.0...8.0
    private static let photoFitSnapTolerance = 1e-9

    func setPhotoZoom(_ value: Double) {
        guard !editingLocked, value.isFinite else { return }
        let clamped = clampedPhotoZoom(value)
        let fit = photoFitScale ?? 1
        if fit <= 1, abs(clamped - Self.photoZoomRange.lowerBound) <= Self.photoFitSnapTolerance {
            photoZoom = .fit
        } else {
            photoZoom = .magnification(clamped * fit)
        }
    }

    /// Resizing keeps a chosen percentage, like Preview.
    func updatePhotoFitScale(_ fit: Double) {
        guard fit.isFinite, fit > 0, fit != photoFitScale else { return }
        photoFitScale = fit
        if case .magnification(let level) = photoZoom {
            photoZoom = .magnification(clampedPhotoMagnification(level, fit: fit))
        }
    }

    func zoomTimeline(by factor: Double) {
        guard !editingLocked else { return }
        timelineZoom = min(maximumTimelineZoom, max(1, timelineZoom * factor))
    }
    private var lastPlayablePosition: Double {
        let end = CMTime(seconds: outputDuration, preferredTimescale: Self.previewTimescale)
        let tick = CMTime(value: 1, timescale: Self.previewTimescale)
        return max(0, (end - tick).seconds)
    }
    var hasSelection: Bool { values.selectedIndex != nil }
    func sourceHasAudio(_ index: Int) -> Bool {
        values.sources.indices.contains(index) && videoDetails[values.sources[index].url]?.hasAudio == true
    }
    var selectedSegment: VideoSegment? { values.selectedIndex.map { values.segments[$0] } }
    func frameDuration(ofSource index: Int) -> Double {
        guard values.sources.indices.contains(index) else { return frameDuration }
        return videoDetails[values.sources[index].url]?.frameDuration ?? frameDuration
    }
    var canUndo: Bool { !undoValues.isEmpty }
    /// Photo markup gives the viewer everything.
    var inspectorAvailable: Bool { isVideo || category != .markup }
    var hasUnsavedEdits: Bool {
        guard ready else { return false }
        return isVideo
            ? Self.written(values.video) != Self.written(savedValues.video)
            : Self.written(values.photoEdits) != Self.written(savedValues.photoEdits)
    }

    /// Closing now would lose output.
    var needsSaving: Bool {
        hasUnsavedEdits || ready && isVideo && !wroteOutput && writesNewVideo
    }

    /// Joined or trimmed output, edited or not.
    private var writesNewVideo: Bool {
        values.sources.count > 1 || Self.written(values.video) != Self.written(baseline.video)
    }

    /// What closing this editor now would lose.
    var closeReadiness: FeatureWindowHost.Readiness {
        if savingBatchID != nil || preparingSave { return .saving }
        // Edits still arriving from async work.
        if editPending || musicTask != nil || importing || reverseProgress != nil { return .pending }
        // Invalid typed input is unsaved work.
        return needsSaving || !invalidFields.isEmpty ? .needsSaving : .closable
    }

    /// What saving writes, minus invisible settings.
    private static func written(_ edits: [URL: ImageEdit]) -> [URL: ImageEdit] {
        edits.mapValues { edit in
            var edit = edit
            edit.geometry = edit.geometry.normalized
            edit.adjustments = edit.adjustments.normalized
            return edit
        }.filter { !$0.value.isIdentity }
    }

    private static func written(_ edit: VideoEdit) -> VideoEdit {
        var edit = edit
        edit.geometry = edit.geometry.normalized
        edit.segments = edit.segments?.map { segment in
            var segment = segment
            segment.adjustments = segment.adjustments.normalized
            return segment
        }
        return edit
    }
    var canRedo: Bool { !redoValues.isEmpty }
    var changesColor: Bool { isVideo ? values.video.changesColor : values.photo.changesColor }
    var adjustments: MediaAdjustments { isVideo ? values.videoAdjustments : values.photo.adjustments }
    var convertsToSDR: Bool {
        containsHDR
            && (isVideo && values.sources.count > 1 || changesColor
                || !isVideo && (requiresSDRForGeometry || values.photo.geometry.straighten != 0))
    }
    /// Names a staged source after its original.
    func sourceName(_ segment: VideoSegment) -> String {
        guard values.sources.indices.contains(segment.sourceIndex) else { return url.lastPathComponent }
        let source = values.sources[segment.sourceIndex]
        let original = source.reversedOrigin.map(\.sourceIndex).flatMap {
            values.sources.indices.contains($0) ? values.sources[$0] : nil
        }
        return (original ?? source).url.lastPathComponent
    }

    /// Reversed segments add staged sources.
    var originalSources: [VideoEditSource] { values.sources.filter { $0.reversedOrigin == nil } }

    var newFileReason: String? {
        if originalSources.count > 1, !values.segments.contains(where: \.isReversed) {
            return String(localized: "Joined videos can only be saved as a new file.")
        }
        if let notice = values.video.joinedExportNotice { return notice }
        let editedPhotos = values.photoEdits.filter { !$0.value.isIdentity }
        if isVideo && requiresNewFile
            || editedPhotos.keys.contains(where: { photoDetails[$0]?.requiresNewFile == true })
        {
            return String(localized: "This file can only be saved as a new file.")
        }
        let editedHDRPhotos = editedPhotos.filter { photoDetails[$0.key]?.containsHDR == true && $0.value.changesColor }
        if isVideo && containsHDR && changesColor || !editedHDRPhotos.isEmpty {
            let marked = isVideo ? !values.overlays.isEmpty : editedHDRPhotos.values.contains { !$0.overlays.isEmpty }
            return marked
                ? String(localized: "Markup on HDR media saves a new SDR file.")
                : String(localized: "HDR color edits can only be saved as a new SDR file.")
        }
        return nil
    }
    var forcesNewFile: Bool { newFileReason != nil }
    var outputSize: CGSize {
        guard (try? values.photo.geometry.validate()) != nil else { return .zero }
        let geometry = values.photo.geometry.outputSize(sourceSize)
        guard isVideo else { return geometry }
        let resize = values.resolution == 0 ? VideoResize.percent(100) : .lines(values.resolution)
        guard let size = try? resize.dimensions(width: Int(geometry.width), height: Int(geometry.height)) else {
            return .zero
        }
        return CGSize(width: max(2, size.width / 2 * 2), height: max(2, size.height / 2 * 2))
    }
    var previewSize: CGSize {
        if original { return sourceSize }
        var geometry = values.photo.geometry
        if category == .crop { geometry.crop = EditCrop() }
        return geometry.outputSize(sourceSize)
    }
    var preparingPreview: Bool {
        failure == nil
            && (preparingPlayback || splitting || loadingPhoto
                || isVideo && !playerReady && !values.segments.isEmpty)
    }

    var canPlay: Bool {
        !editingLocked && ready && !values.segments.isEmpty && player != nil && !preparingPlayback && failure == nil
    }
    var canSplit: Bool { values.selectedID.map(canSplitSegment) ?? false }

    func canSplitSegment(_ id: UUID) -> Bool {
        guard !editingLocked, !splitting, !trimming, let timeline, !values.segments.isEmpty else { return false }
        let segment = timeline.segment(at: position)
        guard segment.id == id else { return false }
        let source = timeline.sourceTime(at: position)
        return source > segment.start && source < segment.end
    }

    var canSave: Bool {
        guard ready, !closed, !editingLocked, failure == nil, invalidFields.isEmpty, !preparingPlayback,
            !splitting, !trimming, !importing,
            !loadingPhoto, boundaryInputTasks.isEmpty,
            renderedRevision == revision,
            (try? values.photo.validate()) != nil
        else { return false }
        if !isVideo { return !Self.written(values.photoEdits).isEmpty }
        guard timeline != nil, !values.segments.isEmpty else { return false }
        return writesNewVideo
    }

    func load() {
        guard !editingLocked, loadTask == nil else { return }
        loadTask = Task {
            do {
                if isVideo {
                    let blocked = try await openVideoSources(photoURLs)
                    guard blocked.isEmpty else {
                        streamConsent = StreamConsentRequest(purpose: .open, files: blocked)
                        loadTask = nil
                        return
                    }
                    guard let source = videoSources[url] else { throw EngineError.unexpected("video source missing") }
                    videoSource = source
                    let details = await source.details
                    videoDetails[url] = details
                    sourceSize = details.size
                    duration = details.duration
                    frameDuration = details.frameDuration
                    hasAudio = details.hasAudio
                    containsHDR = details.containsHDR
                    let segment = VideoSegment(start: 0, end: duration)
                    values.segments = [segment]
                    values.selectedID = segment.id
                    values.photo.sourceStamp = details.stamp
                    values.sources = [VideoEditSource(url: url, duration: details.duration, stamp: details.stamp)]
                    for additional in photoURLs.dropFirst() { try await appendVideo(additional, recordingUndo: false) }
                } else {
                    for photo in photoURLs {
                        var edit = ImageEdit()
                        edit.sourceStamp = try MediaSourceStamp(url: photo)
                        values.photoEdits[photo] = edit
                    }
                    values.selectedPhoto = photoURLs.first
                    let source = try await PhotoEditorSource.open(url)
                    photoSource = source
                    let details = await source.details
                    photoDetails[url] = details
                    sourceSize = details.size
                    containsHDR = details.containsHDR
                    requiresNewFile = details.requiresNewFile
                    requiresSDRForGeometry = details.requiresSDRForGeometry
                    values.photo.sourceStamp = details.stamp
                }
                try Task.checkCancellation()
                baseline = values
                if isVideo, let range = initialVideoRange, !values.segments.isEmpty {
                    values.segments[0].start = min(range.lowerBound, duration)
                    values.segments[0].end = min(range.upperBound, duration)
                }
                savedValues = values
                ready = true
                refresh()
            } catch is CancellationError { return } catch { report(error) }
        }
    }

    func binding<Value: Equatable>(
        _ keyPath: WritableKeyPath<EditorValues, Value>, in interaction: EditorInteraction? = nil
    ) -> Binding<Value> {
        Binding(
            get: { self.values[keyPath: keyPath] },
            set: { value in self.change(in: interaction) { $0[keyPath: keyPath] = value } })
    }

    func adjustmentBinding<Value: Equatable>(
        _ keyPath: WritableKeyPath<MediaAdjustments, Value>, in interaction: EditorInteraction? = nil
    ) -> Binding<Value> {
        Binding(
            get: { self.adjustments[keyPath: keyPath] },
            set: { value in
                self.change(in: interaction) {
                    if self.isVideo {
                        $0.videoAdjustments[keyPath: keyPath] = value
                    } else {
                        $0.photo.adjustments[keyPath: keyPath] = value
                    }
                }
            })
    }

    func setAdjustment(_ adjustment: MediaAdjustment, to amount: Double, in interaction: EditorInteraction? = nil) {
        guard amount.isFinite else { return }
        let bounded = min(max(adjustment.range.lowerBound, amount), adjustment.range.upperBound)
        change(in: interaction) {
            if isVideo {
                $0.videoAdjustments[adjustment] = bounded
            } else {
                $0.photo.adjustments[adjustment] = bounded
            }
        }
    }

    /// Saving or reversing owns the values.
    var editingLocked: Bool { closed || savingBatchID != nil || reverseProgress != nil }

    func change(in interaction: EditorInteraction? = nil, _ mutation: (inout EditorValues) -> Void) {
        guard !editingLocked, interaction == nil || interaction != cancelledDrag else { return }
        let previous = values
        var edited = previous
        mutation(&edited)
        guard previous != edited else { return }
        values = edited
        hoverPosition = nil
        if let interaction, activeInteraction == interaction || hasPendingBoundaryInput {
            if recordedInteraction != interaction { remember(previous) }
            recordedInteraction = interaction
        } else {
            activeInteraction = nil
            recordedInteraction = nil
            remember(previous)
        }
        position = min(position, lastPlayablePosition)
        pause()
        failure = nil
        saveFailure = nil
        reverseFailure = nil
        silenceFailure = nil
        refresh()
    }

    func selectSegment(_ id: UUID) {
        guard !editingLocked, let segment = values.segments.first(where: { $0.id == id }) else { return }
        closeInteraction()
        values.selectedID = id
        invalidFields.removeAll()
        if thumbnails(for: segment).isEmpty { refresh() }
    }

    func selectMusic() {
        guard !editingLocked, values.music != nil else { return }
        category = .video
        musicRevealRequest = UUID()
    }

    /// The C key, like Final Cut Pro.
    func selectSegmentAtPlayhead() {
        guard let timeline, !values.segments.isEmpty else { return }
        selectSegment(timeline.segment(at: position).id)
    }

    func beginTimelineTrim(_ id: UUID, start: Bool) {
        guard !editingLocked, !hasPendingBoundaryInput, !trimming, trimTask == nil, let timeline,
            let segment = values.segments.first(where: { $0.id == id }), !segment.isFreeze
        else { return }
        selectSegment(id)
        trimInteraction = beginInteraction()
        trimBaseline = timeline
        trimSegment = segment
        trimStartBoundary = start
        hoverPosition = nil
    }

    func updateTimelineTrim(to seconds: Double) {
        guard !editingLocked, let original = trimSegment, let baseline = trimBaseline,
            let offset = baseline.outputTime(for: original.start, segmentID: original.id)
        else { return }
        requestedTrim = original.start + (seconds - offset) * original.speed
        trimRevision += 1
        guard trimTask == nil else { return }
        trimTask = Task {
            defer { trimTask = nil }
            while let request = requestedTrim, !closed, !Task.isCancelled {
                requestedTrim = nil
                let generation = trimRevision
                do {
                    let boundary = try await snappedVideoBoundary(request, segment: original, start: trimStartBoundary)
                    try Task.checkCancellation()
                    guard !closed, generation == trimRevision, let boundary,
                        let index = values.segments.firstIndex(where: { $0.id == original.id })
                    else { continue }
                    let starts = trimStartBoundary
                    change(in: trimInteraction) { values in
                        if starts {
                            values.segments[index].start = boundary
                        } else {
                            values.segments[index].end = boundary
                        }
                    }
                } catch is CancellationError { return } catch { report(error); return }
            }
        }
    }

    func nextFrameTimeOrEnd(
        after seconds: Double, sourceIndex: Int, source: VideoEditorSource
    ) async throws -> Double {
        let sourceDuration =
            values.sources.indices.contains(sourceIndex) ? values.sources[sourceIndex].duration : duration
        let next = try await source.adjacentFrameTime(to: seconds, forward: true)
        return next > seconds ? next : sourceDuration
    }

    private func snappedVideoBoundary(_ requested: Double, segment: VideoSegment, start: Bool) async throws -> Double? {
        guard let actor = source(for: segment) else { return nil }
        let sourceDuration =
            values.sources.indices.contains(segment.sourceIndex)
            ? values.sources[segment.sourceIndex].duration : duration
        let lower = start ? 0 : segment.start.nextUp
        let upper = start ? segment.end : sourceDuration
        let target = min(upper, max(lower, requested))
        if !start, target == sourceDuration { return sourceDuration }
        if !start, target == lower {
            return try await nextFrameTimeOrEnd(after: segment.start, sourceIndex: segment.sourceIndex, source: actor)
        }
        return try await actor.nearestFrameTime(to: target, within: lower..<upper)
    }

    func setVideoBoundary(_ seconds: Double, start: Bool, in interaction: EditorInteraction? = nil) {
        guard !editingLocked, seconds.isFinite, let index = values.selectedIndex,
            !values.segments[index].isFreeze
        else { return }
        let segmentID = values.segments[index].id
        let predecessor = boundaryInputTail
        let epoch = boundaryInputEpoch
        let generation = (boundaryInputGenerations[start] ?? 0) + 1
        boundaryInputGenerations[start] = generation
        let task = Task {
            defer {
                if boundaryInputGenerations[start] == generation { boundaryInputTasks[start] = nil }
                if boundaryInputTasks.isEmpty, activeInteraction == nil { recordedInteraction = nil }
            }
            await predecessor?.value
            guard !closed, epoch == boundaryInputEpoch, !Task.isCancelled,
                let segment = values.segments.first(where: { $0.id == segmentID })
            else { return }
            do {
                let boundary = try await snappedVideoBoundary(seconds, segment: segment, start: start)
                try Task.checkCancellation()
                guard !editingLocked, epoch == boundaryInputEpoch, values.selectedID == segment.id,
                    let boundary, let current = values.segments.firstIndex(where: { $0.id == segment.id })
                else { return }
                change(in: interaction) {
                    if start { $0.segments[current].start = boundary } else { $0.segments[current].end = boundary }
                }
            } catch is CancellationError { return } catch { if !closed { report(error) } }
        }
        boundaryInputTasks[start] = task
        boundaryInputTail = task
    }

    var hasPendingBoundaryInput: Bool { !boundaryInputTasks.isEmpty }

    func finishBoundaryInput() async { await boundaryInputTail?.value }

    func endTimelineTrim() async {
        guard !editingLocked, trimSegment != nil else { return }
        let generation = trimRevision
        await trimTask?.value
        guard !editingLocked, trimRevision == generation else { return }
        trimSegment = nil
        trimBaseline = nil
        requestedTrim = nil
        if let token = trimInteraction {
            trimInteraction = nil
            endInteraction(token)
        }
        position = min(position, lastPlayablePosition)
        refresh()
    }

    func setTrimBoundaryAtPlayhead(start: Bool) {
        guard !editingLocked, !trimming, let id = values.selectedID, selectedSegment?.isFreeze == false
        else { return }
        let boundary = position
        beginTimelineTrim(id, start: start)
        updateTimelineTrim(to: boundary)
        Task { await endTimelineTrim() }
    }

    func split() {
        guard canSplit, let timeline else { return }
        guard let videoSource = source(for: timeline.segment(at: position)) else { return }
        pause()
        let segment = timeline.segment(at: position)
        let requestedPosition = position
        let generation = revision
        let seconds = timeline.sourceTime(at: position)
        splitTask?.cancel()
        splitting = true
        splitTask = Task {
            defer { splitting = false }
            do {
                let boundary = try await videoSource.nearestFrameTime(
                    to: seconds, within: segment.start.nextUp..<segment.end)
                try Task.checkCancellation()
                guard !closed, revision == generation, values.selectedID == segment.id, position == requestedPosition,
                    let boundary, let index = values.segments.firstIndex(where: { $0.id == segment.id }),
                    let snappedPosition = timeline.outputTime(for: boundary, segmentID: segment.id)
                else { return }
                change {
                    var right = segment
                    right.id = UUID()
                    right.start = boundary
                    right.fadeIn = 0
                    $0.segments[index].end = boundary
                    $0.segments[index].fadeOut = 0
                    $0.segments.insert(right, at: index + 1)
                    $0.selectedID = right.id
                }
                position = snappedPosition
                requestSeek()
            } catch is CancellationError { return } catch {
                if !closed, revision == generation, values.selectedID == segment.id, position == requestedPosition {
                    report(error)
                }
            }
        }
    }

    func deleteSelection() {
        guard !editingLocked, !trimming, let index = values.selectedIndex else { return }
        let segment = values.segments[index]
        let start = timeline?.outputTime(for: segment.start, segmentID: segment.id) ?? 0
        let removedDuration = segment.outputDuration
        let nextPosition = position < start ? position : max(start, position - removedDuration)
        change {
            $0.segments.remove(at: index)
            $0.selectedID = $0.segments.isEmpty ? nil : $0.segments[min(index, $0.segments.count - 1)].id
        }
        position = min(nextPosition, lastPlayablePosition)
        requestSeek()
    }

    func duplicateSelection() {
        guard !editingLocked, !trimming else { return }
        guard let index = values.selectedIndex else { return }
        change {
            var duplicate = $0.segments[index]
            duplicate.id = UUID()
            $0.segments.insert(duplicate, at: index + 1)
            $0.selectedID = duplicate.id
        }
    }

    func moveSelection(_ offset: Int) {
        guard !editingLocked, !trimming else { return }
        guard let index = values.selectedIndex else { return }
        moveSegment(values.segments[index].id, to: index + offset)
    }

    func moveSegment(_ id: UUID, to destination: Int) {
        guard !editingLocked, !trimming else { return }
        guard let index = values.segments.firstIndex(where: { $0.id == id }),
            values.segments.indices.contains(destination),
            index != destination
        else { return }
        change {
            let segment = $0.segments.remove(at: index)
            $0.segments.insert(segment, at: destination)
            $0.selectedID = id
        }
    }

    /// Callers present the token to coalesce edits.
    func beginInteraction() -> EditorInteraction {
        let token = EditorInteraction()
        guard !editingLocked else { return token }
        activeInteraction = token
        pause()
        return token
    }

    func beginPointerDrag() -> EditorInteraction {
        let token = beginInteraction()
        pointerDrag = token
        historyBeforeDrag = (values, undoValues, redoValues)
        return token
    }

    /// Restores the values from before the drag.
    @discardableResult
    func cancelPointerDrag() -> Bool {
        guard !editingLocked, let token = pointerDrag, isActiveInteraction(token), let history = historyBeforeDrag
        else { return false }
        values = history.values
        undoValues = history.undo
        redoValues = history.redo
        pointerDrag = nil
        historyBeforeDrag = nil
        cancelledDrag = token
        activeInteraction = nil
        recordedInteraction = nil
        refresh()
        return true
    }

    func isActiveInteraction(_ token: EditorInteraction?) -> Bool {
        token != nil && activeInteraction == token
    }

    func endInteraction(_ token: EditorInteraction) {
        if pointerDrag == token {
            pointerDrag = nil
            historyBeforeDrag = nil
        }
        guard !editingLocked, activeInteraction == token else { return }
        activeInteraction = nil
        if !hasPendingBoundaryInput { recordedInteraction = nil }
        if !isVideo { refresh() }
    }

    func closeInteraction(refreshPhoto: Bool = true) {
        let hadInteraction = activeInteraction != nil
        activeInteraction = nil
        recordedInteraction = nil
        if refreshPhoto, hadInteraction, !isVideo { refresh() }
    }

    private func endPendingInteraction() {
        trimTask?.cancel()
        trimRevision += 1
        trimSegment = nil
        trimBaseline = nil
        trimInteraction = nil
        requestedTrim = nil
        splitTask?.cancel()
        overlayBoundaryTask?.cancel()
        boundaryInputEpoch += 1
        for task in boundaryInputTasks.values { task.cancel() }
        boundaryInputTasks.removeAll()
        activeInteraction = nil
        recordedInteraction = nil
    }

    private func remember(_ previous: EditorValues) {
        undoValues.append(previous)
        if undoValues.count > 100 { undoValues.removeFirst() }
        redoValues.removeAll()
    }

    func undo() {
        guard !editingLocked else { return }
        endPendingInteraction()
        guard let previous = undoValues.popLast() else { return }
        redoValues.append(values)
        values = previous
        restore()
    }

    func redo() {
        guard !editingLocked else { return }
        endPendingInteraction()
        guard let next = redoValues.popLast() else { return }
        undoValues.append(values)
        values = next
        restore()
    }

    private func restore() {
        invalidFields.removeAll()
        if isVideo {
            containsHDR = values.sources.contains { videoDetails[$0.url]?.containsHDR == true }
            hasAudio = values.sources.contains { videoDetails[$0.url]?.hasAudio == true }
        }
        synchronizeCropAspect()
        if !isVideo, let selected = values.selectedPhoto {
            if !selectedPhotos.contains(selected) { selectedPhotos = [selected] }
            selectPhoto(selected, force: true)
        }
        position = min(position, lastPlayablePosition)
        pause()
        failure = nil
        refresh()
    }

    func reset() {
        guard !editingLocked else { return }
        endPendingInteraction()
        change { $0 = baseline }
        restore()
        cropAspect = 0
    }

    func seek(_ seconds: Double) {
        guard !editingLocked else { return }
        pause()
        hoverPosition = nil
        player?.isMuted = muted
        position = min(max(0, seconds), lastPlayablePosition)
        playheadRevealRequest = UUID()
        requestSeek()
    }

    func skim(_ seconds: Double?) {
        guard !editingLocked, !playing, !trimming else { return }
        hoverPosition = seconds.map { min(max(0, $0), lastPlayablePosition) }
        player?.isMuted = hoverPosition != nil || muted
        requestSeek(to: hoverPosition ?? position)
    }

    func requestSeek(to seconds: Double? = nil) {
        desiredSeek = seconds ?? position
        guard seekTask == nil, let player, !preparingPlayback else { return }
        seekTask = Task {
            defer { seekTask = nil }
            while let destination = desiredSeek, !closed, !Task.isCancelled {
                desiredSeek = nil
                let target = CMTime(seconds: destination, preferredTimescale: Self.previewTimescale)
                let current = player.currentTime().convertScale(Self.previewTimescale, method: .roundHalfAwayFromZero)
                if current == target { continue }
                await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }

    func stepFrame(_ count: Int) {
        guard !editingLocked else { return }
        pause()
        guard let timeline, !values.segments.isEmpty else { return }
        let segment = timeline.segment(at: position)
        guard let videoSource = source(for: segment) else { return }
        let seconds = timeline.sourceTime(at: position)
        let forward = count > 0
        playbackTask = Task {
            do {
                let timestamp = try await videoSource.adjacentFrameTime(to: seconds, forward: forward)
                let timestampTolerance = 1e-9
                let progresses =
                    forward ? timestamp > seconds + timestampTolerance : timestamp < seconds - timestampTolerance
                let output: Double?
                if progresses, timestamp >= segment.start, timestamp < segment.end {
                    output = timeline.outputTime(for: timestamp, segmentID: segment.id)
                } else if let index = timeline.segments.firstIndex(where: { $0.id == segment.id }),
                    timeline.segments.indices.contains(index + (forward ? 1 : -1))
                {
                    let adjacent = timeline.segments[index + (forward ? 1 : -1)]
                    guard let adjacentSource = source(for: adjacent) else { return }
                    var boundary = try await adjacentSource.adjacentFrameTime(
                        to: forward ? adjacent.start : adjacent.end, forward: false)
                    if forward, boundary < adjacent.start {
                        boundary = try await adjacentSource.adjacentFrameTime(to: boundary, forward: true)
                    }
                    output =
                        boundary >= adjacent.start && boundary < adjacent.end
                        ? timeline.outputTime(for: boundary, segmentID: adjacent.id) : nil
                } else {
                    output = nil
                }
                try Task.checkCancellation()
                guard !closed, let output else { return }
                seek(output)
            } catch is CancellationError { return } catch { if !closed { report(error) } }
        }
    }

    /// Up and Down keys.
    func jumpToSegmentBoundary(forward: Bool) {
        guard !editingLocked else { return }
        guard let timeline, !timeline.segments.isEmpty else { return }
        let boundaries = timeline.segments.reduce(into: [0.0]) { ends, segment in
            ends.append(ends[ends.count - 1] + segment.outputDuration)
        }
        let tolerance = 1e-6
        let target =
            forward
            ? boundaries.first { $0 > position + tolerance }
            : boundaries.last { $0 < position - tolerance }
        guard let target, target < outputDuration || position < lastPlayablePosition else { return }
        seek(target)
    }

    /// Styles copy only the look.
    func canApplyToAllSegments(styleOnly: Bool) -> Bool {
        guard !editingLocked, values.segments.count > 1, hasSelection else { return false }
        let selected = values.videoAdjustments
        return values.segments.contains {
            Self.adjustments(selected, onto: $0.adjustments, styleOnly: styleOnly) != $0.adjustments
        }
    }

    func applyToAllSegments(styleOnly: Bool) {
        guard canApplyToAllSegments(styleOnly: styleOnly) else { return }
        let selected = values.videoAdjustments
        change {
            for index in $0.segments.indices {
                $0.segments[index].adjustments = Self.adjustments(
                    selected, onto: $0.segments[index].adjustments, styleOnly: styleOnly)
            }
        }
    }

    private static func adjustments(
        _ source: MediaAdjustments, onto target: MediaAdjustments, styleOnly: Bool
    ) -> MediaAdjustments {
        var result = styleOnly ? target : source
        result.style = styleOnly ? source.style : target.style
        result.styleIntensity = styleOnly ? source.styleIntensity : target.styleIntensity
        return result
    }

    func pause() {
        playbackTask?.cancel()
        player?.pause()
        playing = false
        playbackRate = 1
    }

    func toggleMute() {
        guard !editingLocked else { return }
        muted.toggle()
        player?.isMuted = muted || playing && abs(playbackRate) > Self.audibleShuttleRate
    }

    func play() {
        if playing { pause(); return }
        start(rate: 1, reveal: false, revealOnWrap: true)
    }

    /// J/K/L; repeated presses double the rate.
    func shuttle(_ direction: Int) {
        guard !editingLocked else { return }
        guard direction != 0 else { pause(); return }
        let continuing = playing && (playbackRate > 0) == (direction > 0)
        let magnitude = continuing ? min(Self.maximumShuttleRate, abs(playbackRate) * 2) : 1
        let playerItem = player?.currentItem
        let fastest =
            direction > 0
            ? (playerItem?.canPlayFastForward == true ? Self.maximumShuttleRate : Self.audibleShuttleRate)
            : (playerItem?.canPlayFastReverse == true ? Self.maximumShuttleRate : 1)
        let rate = (direction > 0 ? 1 : -1) * min(magnitude, fastest)
        if rate < 0, playerItem?.canPlayReverse != true {
            stepFrame(-1)
            return
        }
        start(rate: rate, reveal: true, revealOnWrap: true)
    }

    private static let maximumShuttleRate: Float = 8
    private static let audibleShuttleRate: Float = 2

    private func start(rate: Float, reveal: Bool, revealOnWrap: Bool) {
        guard canPlay, let player else { return }
        hoverPosition = nil
        player.isMuted = muted || abs(rate) > Self.audibleShuttleRate
        if !playing { requestSeek() }
        if rate > 0, position >= lastPlayablePosition {
            position = 0
            if revealOnWrap { playheadRevealRequest = UUID() }
            requestSeek()
        }
        if rate < 0, position <= 0 { return }
        if reveal { playheadRevealRequest = UUID() }
        playing = true
        playbackRate = rate
        playbackTask?.cancel()
        playbackTask = Task {
            await seekTask?.value
            guard !Task.isCancelled, !closed else { return }
            player.playImmediately(atRate: rate)
        }
    }

    private func finishPlayback() {
        let reverse = playbackRate < 0
        pause()
        if loops, !reverse { start(rate: 1, reveal: false, revealOnWrap: false) }
    }

    func refresh() {
        guard ready, !closed else { return }
        revision += 1
        if isVideo { preparingPlayback = !values.segments.isEmpty }
        guard previewTask == nil else { return }
        previewTask = Task {
            defer { previewTask = nil }
            while !closed, !Task.isCancelled {
                let generation = revision
                do {
                    try await Task.sleep(for: .milliseconds(25))
                    if generation != revision { continue }
                    if isVideo {
                        try await renderVideo(generation: generation)
                    } else if let photoSource {
                        let edit = original ? ImageEdit() : values.photo
                        let maximum = activeInteraction == nil ? photoRenderDimension : 960
                        let cropPreview = category == .crop
                        let rendered = try await photoSource.render(
                            edit, maximumDimension: maximum, cropPreview: cropPreview,
                            allowsSDR: requiresNewFile || convertsToSDR)
                        if generation == revision, !closed { image = rendered }
                    }
                    guard !closed else { return }
                    if generation == revision { renderedRevision = generation; return }
                } catch is CancellationError { return } catch {
                    if generation == revision, !closed { report(error); return }
                }
            }
        }
    }

    private func renderVideo(generation: Int) async throws {
        guard let videoSource else { return }
        guard !values.segments.isEmpty else {
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            playerReady = false
            preparedEdit = nil
            preparingPlayback = false
            return
        }
        let edit = previewVideoEdit()
        if preparedEdit != edit {
            let playback = try await videoSource.playback(edit: edit, omissions: consents)
            try Task.checkCancellation()
            guard generation == revision, !closed else { return }
            installPlayback(playback, for: edit)
        }
        guard generation == revision, !closed else { return }
        preparingPlayback = false
        requestSeek()
        loadWaveforms()
        await seekTask?.value
        loadThumbnails()
    }

    private func previewVideoEdit() -> VideoEdit {
        var edit = values.video
        if original {
            edit.geometry = EditGeometry()
            edit.overlays = []
            edit.segments = edit.segments?.map { segment in
                var segment = segment
                segment.adjustments = MediaAdjustments()
                segment.fadeIn = 0
                segment.fadeOut = 0
                return segment
            }
        } else if category == .crop {
            edit.geometry.crop = EditCrop()
        }
        return edit
    }

    private func installPlayback(_ playback: VideoEditorPlayback, for edit: VideoEdit) {
        let playerItem = AVPlayerItem(asset: playback.asset)
        playerItem.videoComposition = playback.videoComposition
        playerItem.audioMix = playback.audioMix
        playerItem.audioTimePitchAlgorithm = .timeDomain
        if player == nil {
            let player = AVPlayer()
            player.automaticallyWaitsToMinimizeStalling = false
            self.player = player
            timeObserver = player.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 1.0 / 30, preferredTimescale: 600), queue: .main
            ) { [weak self] time in
                MainActor.assumeIsolated { self?.playbackAdvanced(time) }
            }
        }
        playerReady = false
        if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
        let identifier = ObjectIdentifier(playerItem)
        playbackEndObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.player?.currentItem, ObjectIdentifier(current) == identifier
                else { return }
                self.position = self.outputDuration
                self.finishPlayback()
            }
        }
        player?.replaceCurrentItem(with: playerItem)
        player?.isMuted = muted
        preparedEdit = edit
        desiredSeek = position
    }

    private func loadThumbnails() {
        guard thumbnailTask == nil else { return }
        let selectedSource = values.selectedIndex.map { values.segments[$0].sourceIndex } ?? 0
        let indices = [selectedSource] + Array(values.sources.indices)
        var scheduled = Set<URL>()
        let prioritized = indices.compactMap { index -> VideoEditSource? in
            guard values.sources.indices.contains(index) else { return nil }
            let source = values.sources[index]
            return scheduled.insert(source.url).inserted ? source : nil
        }.prefix(Self.maximumCachedVideoSources)
        let missing = prioritized.filter { sourceThumbnails[$0.url] == nil }
        guard !missing.isEmpty else { return }
        thumbnailTask = Task {
            defer { thumbnailTask = nil }
            do {
                for source in missing {
                    guard let actor = videoSources[source.url] else { continue }
                    let times = (0..<20).map { source.duration * (Double($0) + 0.5) / 20 }
                    let frames = try await actor.frames(at: times, width: 96)
                    try Task.checkCancellation()
                    guard !closed else { return }
                    sourceThumbnails[source.url] = frames
                    thumbnailOrder.removeAll { $0 == source.url }
                    thumbnailOrder.append(source.url)
                    while thumbnailOrder.count > Self.maximumCachedVideoSources {
                        sourceThumbnails.removeValue(forKey: thumbnailOrder.removeFirst())
                    }
                    if source.url == initialURLs[0] { thumbnails = frames }
                }
            } catch is CancellationError { return } catch { if !closed { report(error) } }
        }
    }

    /// Segment peaks in timeline seconds.
    func waveform(for segment: VideoSegment, in range: ClosedRange<Double>) -> AudioWaveformSnapshot? {
        guard !segment.isFreeze, values.sources.indices.contains(segment.sourceIndex),
            let source = sourceWaveforms[values.sources[segment.sourceIndex].url], source.duration > 0,
            range.upperBound > range.lowerBound
        else { return nil }
        let count = Double(source.peaks.count)
        let first = max(0, min(source.peaks.count - 1, Int(segment.start / source.duration * count)))
        let last = max(first + 1, min(source.peaks.count, Int((segment.end / source.duration * count).rounded(.up))))
        return AudioWaveformSnapshot(
            peaks: Array(source.peaks[first..<last]), start: range.lowerBound,
            duration: range.upperBound - range.lowerBound, sampleRate: source.sampleRate)
    }

    private func loadWaveforms() {
        guard waveformTask == nil else { return }
        let missing = values.sources.filter {
            sourceWaveforms[$0.url] == nil && !waveformsUnavailable.contains($0.url)
                && videoDetails[$0.url]?.hasAudio != false
        }
        guard !missing.isEmpty else { return }
        waveformTask = Task {
            defer { waveformTask = nil }
            for source in missing {
                do {
                    let waveform = try await AudioWaveform.load(videoURL: source.url)
                    try Task.checkCancellation()
                    guard !closed else { return }
                    if let waveform {
                        sourceWaveforms[source.url] = waveform
                    } else {
                        waveformsUnavailable.insert(source.url)
                    }
                } catch is CancellationError { return } catch {
                    waveformsUnavailable.insert(source.url)
                    Logger(category: "editor").error(
                        "Waveform unavailable: \(error.localizedDescription, privacy: .private)")
                }
            }
        }
    }

    func thumbnails(for segment: VideoSegment) -> [CGImage] {
        guard values.sources.indices.contains(segment.sourceIndex) else { return thumbnails }
        return sourceThumbnails[values.sources[segment.sourceIndex].url] ?? []
    }

    private func playbackAdvanced(_ time: CMTime) {
        guard playing, time.seconds.isFinite else { return }
        guard player?.rate != 0 else {
            if playbackRate < 0, time.seconds <= frameDuration { position = 0; pause() }
            return
        }
        position = min(max(0, time.seconds), outputDuration)
        if playbackRate > 0, position >= lastPlayablePosition { finishPlayback() }
        if playbackRate < 0, position <= 0 { pause() }
    }

    func validateForSave(includingAudio: Bool = true) throws {
        if isVideo {
            for source in values.sources { try source.stamp.validate(source.url) }
        } else {
            for (url, edit) in values.photoEdits {
                try edit.sourceStamp?.validate(url)
                try edit.validate()
            }
        }
        try values.photo.sourceStamp?.validate(url)
        try values.photo.validate()
        if isVideo { _ = try VideoTimeline(edit: values.video, sourceDuration: duration) }
        if includingAudio { try values.music?.validateSource() }
    }

    func makeSave(replacingOriginal: Bool) throws -> (batch: Batch, settings: Engine.Settings) {
        if replacingOriginal, let reason = newFileReason {
            throw EngineError.invalidInput(.malformed(reason))
        }
        try validateForSave()
        var settings = settings
        settings.outputMode = replacingOriginal ? .replace : .newFile
        let batch: Batch
        if isVideo {
            batch = MediaEditing.video(
                url: initialURLs[0], edit: values.video, settings: settings,
                omissions: consents)
        } else {
            batch = MediaEditing.photos(
                photoURLs.compactMap { url in
                    guard let edit = values.photoEdits[url], !edit.isIdentity else { return nil }
                    return PhotoEditInput(url: url, edit: edit)
                }, settings: settings)
        }
        return (batch, settings)
    }

    /// The toolbar's Save; closing uses it too.
    func saveEdits(
        replacingOriginal: Bool, run: (Batch, Engine.Settings) -> Task<BatchOutcome?, Never>
    ) async -> Bool {
        preparingSave = true
        await finishBoundaryInput()
        await endTimelineTrim()
        while let snap = overlayBoundaryTask { await snap.value }
        await musicTask?.value
        await previewTask?.value
        preparingSave = false
        guard canSave else {
            // Nothing to write.
            guard needsSaving else { return true }
            saveFailure = saveUnavailableReason
            return false
        }
        return await save(replacingOriginal: replacingOriginal, run: run)
    }

    /// `true` once every planned item was saved.
    func save(
        replacingOriginal: Bool, run: (Batch, Engine.Settings) -> Task<BatchOutcome?, Never>
    ) async -> Bool {
        guard !editingLocked else { return false }
        let planned: (batch: Batch, settings: Engine.Settings)
        do {
            planned = try makeSave(replacingOriginal: replacingOriginal)
        } catch {
            report(error)
            return false
        }
        saveFailure = nil
        pause()
        savingBatchID = planned.batch.id
        let task = run(planned.batch, planned.settings)
        saveTask = task
        let result = await task.value
        saveTask = nil
        savingBatchID = nil
        guard let outcome = result else { return false }
        if outcome.outcomes.contains(where: {
            if case .succeeded = $0 { return false }
            return true
        }) {
            finishSavedPhotos(outcome)
        }
        guard !outcome.wasCancelled else { return false }
        saveFailure =
            zip(outcome.inputs, outcome.outcomes).lazy.compactMap { inputs, result -> String? in
                let file = inputs.first?.lastPathComponent ?? self.url.lastPathComponent
                switch result {
                case .succeeded: return nil
                case .skipped(let reason): return UserMessages.describe(reason, file: file)
                case .failed(let error): return UserMessages.describeResult(error, file: file)
                }
            }.first
        guard saveFailure == nil else { return false }
        savedValues = values
        wroteOutput = true
        return true
    }

    private func finishSavedPhotos(_ outcome: BatchOutcome) {
        guard !isVideo else { return }
        let saved = Set(
            zip(outcome.inputs, outcome.outcomes).flatMap { inputs, result -> [URL] in
                if case .succeeded = result { return inputs }
                return []
            })
        guard !saved.isEmpty else { return }
        openingURLs = photoURLs.filter { !saved.contains($0) }
        let remaining = openingURLs.first
        let selectionWasSaved = values.selectedPhoto.map(saved.contains) == true
        func removingSavedPhotos(_ snapshot: EditorValues) -> EditorValues {
            var snapshot = snapshot
            snapshot.photoEdits = snapshot.photoEdits.filter { !saved.contains($0.key) }
            if snapshot.selectedPhoto.map(saved.contains) == true { snapshot.selectedPhoto = remaining }
            return snapshot
        }
        values = removingSavedPhotos(values)
        baseline = removingSavedPhotos(baseline)
        savedValues = removingSavedPhotos(savedValues)
        undoValues = undoValues.map(removingSavedPhotos)
        redoValues = redoValues.map(removingSavedPhotos)
        selectedPhotos.subtract(saved)
        photoCache = photoCache.filter { !saved.contains($0.key) }
        photoCacheOrder.removeAll { saved.contains($0) }
        photoDetails = photoDetails.filter { !saved.contains($0.key) }
        if selectionWasSaved, let remaining, !closed {
            selectedPhotos.insert(remaining)
            selectPhoto(remaining, force: true)
        }
    }

    func selectPhoto(_ url: URL, force: Bool = false) {
        guard !editingLocked, !isVideo, force || values.selectedPhoto != url else { return }
        closeInteraction(refreshPhoto: false)
        if !force, let image, let previous = values.selectedPhoto {
            if max(image.width, image.height) <= Self.maximumCachedPhotoDimension { photoCache[previous] = image }
            photoCacheOrder.removeAll { $0 == previous }
            photoCacheOrder.append(previous)
            while photoCacheOrder.count > Self.maximumCachedPhotos {
                photoCache.removeValue(forKey: photoCacheOrder.removeFirst())
            }
        }
        revision += 1
        loadingPhoto = true
        if values.selectedPhoto != url { values.selectedOverlayID = nil }
        values.selectedPhoto = url
        invalidFields.removeAll()
        photoSource = nil
        image = photoCache[url]
        selectionTask?.cancel()
        selectionTask = Task {
            defer { if values.selectedPhoto == url { loadingPhoto = false } }
            do {
                let source = try await PhotoEditorSource.open(url)
                let details = await source.details
                try Task.checkCancellation()
                guard !closed, values.selectedPhoto == url else { return }
                photoSource = source
                photoDetails[url] = details
                sourceSize = details.size
                containsHDR = details.containsHDR
                requiresNewFile = details.requiresNewFile
                requiresSDRForGeometry = details.requiresSDRForGeometry
                synchronizeCropAspect()
                failure = nil
                refresh()
            } catch is CancellationError { return } catch { if values.selectedPhoto == url { report(error) } }
        }
    }

    func applyPhotoEdits(toAll: Bool) {
        guard !editingLocked else { return }
        let selected = toAll ? Set(photoURLs) : selectedPhotos
        let edit = values.photo
        change { values in
            for url in selected {
                guard let stamp = values.photoEdits[url]?.sourceStamp else { continue }
                var copy = edit
                copy.sourceStamp = stamp
                values.photoEdits[url] = copy
            }
        }
        photoCache.removeAll()
        photoCacheOrder.removeAll()
    }

    /// Returns the videos that need consent first.
    private func openVideoSources(_ urls: [URL]) async throws -> [StreamConsentRequest.File] {
        var blocked: [StreamConsentRequest.File] = []
        for url in urls where videoSources[url] == nil && !blocked.contains(where: { $0.url == url }) {
            let stamp = try MediaSourceStamp(url: url)
            do {
                let source = try await VideoEditorSource.open(url, staging: staging, omission: consents[url])
                guard !closed else { await source.close(); throw CancellationError() }
                videoSources[url] = source
            } catch {
                guard let file = StreamConsentRequest.blockedFile(by: error, at: url, stamp: stamp) else { throw error }
                blocked.append(file)
            }
        }
        return blocked
    }

    func continueWithoutStreams(_ request: StreamConsentRequest) {
        guard !editingLocked else { return }
        for file in request.files {
            let earlier = consents[file.url]?.streams(covering: file.omission.stamp) ?? []
            consents[file.url] = StreamOmission(
                stamp: file.omission.stamp, streams: earlier.union(file.omission.streams))
        }
        streamConsent = nil
        switch request.purpose {
        case .open, .proceed: load()
        case .add(let urls): importVideos(urls)
        }
    }

    /// Opening already refused unconsented kinds per source.
    private var omittedSourceStreams: [UnpreservedStream] {
        let omitted = Set(
            values.sources.flatMap { source in
                consents[source.url]?.streams(covering: source.stamp) ?? []
            })
        return UnpreservedStream.allCases.filter(omitted.contains)
    }

    var omittedStreamsNote: String? {
        omittedSourceStreams.isEmpty
            ? nil
            : String(
                localized: "The saved file won’t include \(UserMessages.unpreservedStreams(omittedSourceStreams)).")
    }

    private func appendVideo(_ url: URL, recordingUndo: Bool) async throws {
        let source: VideoEditorSource
        if let existing = videoSources[url] {
            source = existing
        } else {
            source = try await VideoEditorSource.open(url, staging: staging, omission: consents[url])
        }
        let details = await source.details
        try Task.checkCancellation()
        guard !closed else { await source.close(); throw CancellationError() }
        let index = values.sources.count
        videoSources[url] = source
        videoDetails[url] = details
        let mutate: (inout EditorValues) -> Void = { values in
            values.sources.append(VideoEditSource(url: url, duration: details.duration, stamp: details.stamp))
            let segment = VideoSegment(start: 0, end: details.duration, sourceIndex: index)
            values.segments.append(segment)
            values.selectedID = segment.id
        }
        if recordingUndo { change(mutate) } else { mutate(&values) }
        hasAudio = hasAudio || details.hasAudio
        containsHDR = containsHDR || details.containsHDR
    }

    func importVideos(_ urls: [URL]) {
        guard !editingLocked, !importing else { return }
        importing = true
        selectionTask = Task {
            defer { importing = false }
            do {
                let blocked = try await openVideoSources(urls)
                guard blocked.isEmpty else {
                    streamConsent = StreamConsentRequest(purpose: .add(urls), files: blocked)
                    return
                }
                for url in urls { try await appendVideo(url, recordingUndo: true) }
            } catch is CancellationError { return } catch { report(error) }
        }
    }

    func report(_ error: Error) {
        preparingPlayback = false
        failure =
            musicChanged
            ? BackgroundMusic.changedErrorMessage
            : UserMessages.describe(EngineError.wrapping(error, path: url.path), file: url.lastPathComponent)
    }

    func close() async {
        closed = true
        endPendingInteraction()
        loadTask?.cancel()
        reverseTask?.cancel()
        overlayBoundaryTask?.cancel()
        silenceTask?.cancel()
        musicTask?.cancel()
        previewTask?.cancel()
        playbackTask?.cancel()
        splitTask?.cancel()
        thumbnailTask?.cancel()
        waveformTask?.cancel()
        seekTask?.cancel()
        trimTask?.cancel()
        for task in boundaryInputTasks.values { task.cancel() }
        player?.pause()
        player?.currentItem?.cancelPendingSeeks()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let playbackEndObserver { NotificationCenter.default.removeObserver(playbackEndObserver) }
        playbackEndObserver = nil
        self.timeObserver = nil
        player?.replaceCurrentItem(with: nil)
        player = nil
        await loadTask?.value
        await reverseTask?.value
        await overlayBoundaryTask?.value
        await silenceTask?.value
        await musicTask?.value
        await previewTask?.value
        await playbackTask?.value
        await splitTask?.value
        await thumbnailTask?.value
        await waveformTask?.value
        await seekTask?.value
        await trimTask?.value
        await finishBoundaryInput()
        selectionTask?.cancel()
        await selectionTask?.value
        _ = await saveTask?.value
        _ = await frameTask?.value
        for source in videoSources.values { await source.close() }
        videoSources.removeAll()
        photoCache.removeAll()
        photoSource = nil
        videoSource = nil
        image = nil
        thumbnails.removeAll()
        sourceThumbnails.removeAll()
        thumbnailOrder.removeAll()
        sourceWaveforms.removeAll()
        silenceLevels.removeAll()
    }
}
