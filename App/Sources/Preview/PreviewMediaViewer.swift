import AVKit
import Engine
import SwiftUI
import os

enum PreviewMediaAsset {
    enum Playability {
        case playable(AVURLAsset)
        case unplayable
        case forbiddenReference
    }

    static var forbiddenReferenceMessage: String {
        UserMessages.describe(.invalidInput(.externalMediaReference), file: "")
    }

    // Blocks QuickTime reference movies reading other files.
    static func make(_ url: URL) -> AVURLAsset {
        UntrustedMediaAsset.make(url)
    }

    static func checkPlayability(_ url: URL) async throws -> Playability {
        let asset = make(url)
        do {
            let playable = try await withTaskCancellationHandler {
                try await asset.load(.isPlayable)
            } onCancel: {
                asset.cancelLoading()
            }
            return playable ? .playable(asset) : .unplayable
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if isReferenceForbidden(error) { return .forbiddenReference }
            throw error
        }
    }

    static func isReferenceForbidden(_ error: (any Error)?) -> Bool {
        UntrustedMediaAsset.isReferenceForbidden(error)
    }
}

@MainActor
@Observable
final class PreviewPlayback {
    enum Phase: Equatable {
        case loading, playing, convertible
        case converting(Double?)
        case message(String)
        case failed
    }

    private struct FallbackTimeLimitExceeded: Error {}

    private enum Source {
        case video(VideoEditorSource)
        case audio(AudioPreviewSource)
        case fallback(FallbackPreviewSource, audioOnly: Bool)

        /// `nil` until the fallback probes on demand.
        func duration() async -> Double? {
            switch self {
            case .video(let source): await source.details.duration
            case .audio(let source): await source.duration
            case .fallback: nil
            }
        }

        func playbackURL(
            limits: PreviewConversionLimits, progress: @escaping @Sendable (Double) -> Void
        ) async throws -> URL {
            switch self {
            case .video(let source):
                try await source.playbackURL(sdr: false, normalized: source.details.hasAlpha, progress: progress)
            case .audio(let source): try await source.playbackURL()
            case .fallback(let source, let audioOnly):
                try await withThrowingTaskGroup(of: URL?.self) { group in
                    group.addTask {
                        try await source.playbackURL(
                            allowsDuration: { limits.allowsDuration($0, audioOnly: audioOnly) }, progress: progress)
                    }
                    group.addTask {
                        try await Task.sleep(for: limits.maximumFallbackConversionTime)
                        return nil
                    }
                    defer { group.cancelAll() }
                    guard let staged = try await group.next() ?? nil else { throw FallbackTimeLimitExceeded() }
                    return staged
                }
            }
        }

        func close() async {
            switch self {
            case .video(let source): await source.close()
            case .audio(let source): await source.close()
            case .fallback(let source, _): await source.close()
            }
        }
    }

    private(set) var phase = Phase.loading
    private(set) var player: AVPlayer?
    private let limits: PreviewConversionLimits
    private var statusObservation: NSKeyValueObservation?
    private var source: Source?
    private var conversion: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var stopped = false
    private let logger = Logger(category: "finder-preview")

    init(limits: PreviewConversionLimits = .default) {
        self.limits = limits
    }

    // A stopped viewer never starts playing.
    func load(_ url: URL, audioOnly: Bool, detected: DetectedContent?, restricted: Bool, staging: StagingArea) async {
        guard !stopped else { return }
        let opening = Task {
            await open(url, audioOnly: audioOnly, detected: detected, restricted: restricted, staging: staging)
        }
        loading = opening
        await withTaskCancellationHandler {
            await opening.value
        } onCancel: {
            opening.cancel()
        }
    }

    private func open(
        _ url: URL, audioOnly: Bool, detected: DetectedContent?, restricted: Bool, staging: StagingArea
    ) async {
        let playability: PreviewMediaAsset.Playability
        do {
            playability = try await PreviewMediaAsset.checkPlayability(url)
        } catch is CancellationError {
            return
        } catch {
            logger.notice("AVFoundation cannot open the file: \(error.localizedDescription, privacy: .private)")
            playability = .unplayable
        }
        guard !Task.isCancelled else { return }
        if case .forbiddenReference = playability {
            phase = .message(PreviewMediaAsset.forbiddenReferenceMessage)
            return
        }
        let playableAsset: AVURLAsset? =
            if case .playable(let asset) = playability { asset } else { nil }
        guard let detected else {
            return if let playableAsset { play(playableAsset) } else { fail("no detected content") }
        }
        switch PreviewPlaybackDecision.evaluate(
            role: audioOnly ? .audio : .video, isPlayable: playableAsset != nil, detected: detected,
            restricted: restricted)
        {
        case .playable:
            if let playableAsset { play(playableAsset) } else { fail("playable asset missing") }
        case .convertible: await prepareConversion(url, audioOnly: audioOnly, staging: staging)
        case .refused(.restricted):
            phase = .message(
                String(
                    localized:
                        "This file is from the internet, so MacEase doesn’t convert it. Open it in a media player."))
        case .refused(.contentMismatch), .refused(.emptyFile): fail("content does not match the file kind")
        }
    }

    // Surfaces unsupported codecs before offering conversion.
    func prepareConversion(_ url: URL, audioOnly: Bool, staging: StagingArea) async {
        do {
            let fileSize = try await offMain { [url] () -> Int64 in
                try Task.checkCancellation()
                let values = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey])
                guard let size = values.fileSize else { throw CocoaError(.fileReadUnknown) }
                return Int64(size)
            }
            guard !Task.isCancelled else { return }
            guard limits.allowsFileSize(fileSize) else {
                phase = .message(PreviewConversionLimits.fileTooLargeMessage)
                return
            }
            let opened: Source = try await offMain {
                do {
                    return audioOnly
                        ? .audio(try await AudioPreviewSource.openForPreviewPlayback(url, staging: staging))
                        : .video(try await VideoEditorSource.openForPreviewPlayback(url, staging: staging))
                } catch {
                    return .fallback(
                        try FallbackPreviewSource.open(
                            url, audioOnly: audioOnly, staging: staging, nativeError: error),
                        audioOnly: audioOnly)
                }
            }
            guard !Task.isCancelled else { return await opened.close() }
            let duration = await opened.duration()
            guard !Task.isCancelled else { return await opened.close() }
            guard duration.map({ limits.allowsDuration($0, audioOnly: audioOnly) }) ?? true else {
                await opened.close()
                phase = .message(PreviewConversionLimits.fileTooLongMessage)
                return
            }
            source = opened
            phase = .convertible
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            logger.error("Preview conversion unavailable: \(error.localizedDescription, privacy: .private)")
            phase = .message(
                UserMessages.describe(EngineError.wrapping(error, path: url.path), file: url.lastPathComponent))
        }
    }

    func convert(_ url: URL) {
        guard let source, phase == .convertible else { return }
        phase = .converting(nil)
        let report: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in self?.progressed(fraction) }
        }
        let limits = limits
        conversion = Task { [weak self] in
            do {
                let playback = try await source.playbackURL(limits: limits, progress: report)
                try Task.checkCancellation()
                self?.play(PreviewMediaAsset.make(playback))
            } catch is CancellationError {
            } catch is FallbackPreviewSource.DurationRefused {
                self?.phase = .message(PreviewConversionLimits.fileTooLongMessage)
            } catch is FallbackTimeLimitExceeded {
                self?.fail("fallback conversion time limit exceeded")
            } catch {
                guard let self, !Task.isCancelled else { return }
                logger.error("Preview conversion failed: \(error.localizedDescription, privacy: .private)")
                phase = .message(
                    UserMessages.describe(EngineError.wrapping(error, path: url.path), file: url.lastPathComponent))
            }
        }
    }

    private func progressed(_ fraction: Double) {
        guard case .converting = phase else { return }
        phase = .converting(fraction)
    }

    private func play(_ asset: AVURLAsset) {
        let playerItem = AVPlayerItem(asset: asset)
        statusObservation = playerItem.observe(\.status) { [weak self] observed, _ in
            guard observed.status == .failed else { return }
            let error = observed.error
            let reason = error?.localizedDescription ?? ""
            let forbidden = PreviewMediaAsset.isReferenceForbidden(error)
            Task { @MainActor in
                if forbidden {
                    self?.stopPlayer()
                    self?.phase = .message(PreviewMediaAsset.forbiddenReferenceMessage)
                } else {
                    self?.fail(reason)
                }
            }
        }
        player = AVPlayer(playerItem: playerItem)
        phase = .playing
    }

    private func fail(_ reason: String) {
        stopPlayer()
        phase = .failed
        logger.error("Preview media failed: \(reason, privacy: .private)")
    }

    private func stopPlayer() {
        statusObservation = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }

    // The staged copy goes with the selection.
    func stop() {
        stopped = true
        loading?.cancel()
        loading = nil
        let activeConversion = conversion
        conversion = nil
        activeConversion?.cancel()
        stopPlayer()
        let activeSource = source
        source = nil
        guard activeConversion != nil || activeSource != nil else { return }
        Task {
            await activeConversion?.value
            await activeSource?.close()
        }
    }

    func stopAndWait() async {
        let activeConversion = conversion
        conversion = nil
        activeConversion?.cancel()
        stopPlayer()
        let activeSource = source
        source = nil
        await activeConversion?.value
        await activeSource?.close()
    }
}

struct PreviewMediaViewer: View {
    let url: URL
    let audioOnly: Bool
    let detected: DetectedContent?
    let restricted: Bool
    let staging: StagingArea
    @State private var playback = PreviewPlayback()
    @Environment(\.previewSelectionPending) private var selectionPending
    private static let audioControlsWidth: CGFloat = 420
    private static let progressWidth: CGFloat = 200

    var body: some View {
        VStack(spacing: 0) {
            PreviewToolbar {}
            Group {
                switch playback.phase {
                case .loading: ProgressView().controlSize(.small)
                case .playing:
                    if audioOnly { audio } else { video }
                case .convertible: convertible
                case .converting(let fraction): converting(fraction)
                case .message(let message): PreviewFailure(message: Text(message))
                case .failed: PreviewFailure()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: showsVideo ? .underPageBackgroundColor : .windowBackgroundColor))
        }
        .task {
            await playback.load(url, audioOnly: audioOnly, detected: detected, restricted: restricted, staging: staging)
        }
        .onChange(of: selectionPending) { _, pending in
            if pending { playback.stop() }
        }
        .onDisappear { playback.stop() }
    }

    private var showsVideo: Bool { !audioOnly && playback.phase == .playing }

    @ViewBuilder private var video: some View {
        if let player = playback.player { PreviewPlayer(player: player) }
    }

    private var convertible: some View {
        VStack(spacing: 12) {
            Text("This format can’t be played directly.").font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Convert and Play") { playback.convert(url) }
        }
        .padding(PreviewLayout.margin)
    }

    private func converting(_ fraction: Double?) -> some View {
        VStack(spacing: 8) {
            ProgressView(value: fraction).frame(maxWidth: Self.progressWidth)
            Text("Converting…").font(.callout).foregroundStyle(.secondary)
        }
        .padding(PreviewLayout.margin)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var audio: some View {
        if let player = playback.player {
            PreviewAudioControls(player: player, url: url).frame(maxWidth: Self.audioControlsWidth)
                .padding(PreviewLayout.margin)
        }
    }
}

private struct PreviewPlayer: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) { view.player = player }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

// One level for the whole session.
@MainActor
private enum PreviewAudioLevel {
    static var volume: Float = 1
    static var muted = false
}

// AVPlayerView draws a dark backdrop for audio.
struct PreviewAudioControls: View {
    let player: AVPlayer
    let url: URL
    var loadFileIcon: (URL) -> NSImage = { NSWorkspace.shared.icon(forFile: $0.path) }
    @State private var playing = false
    @State private var position = 0.0
    @State private var duration = 0.0
    @State private var scrubbing = false
    @State private var observer: Any?
    @State private var metadata: PreviewAudioMetadata?
    @State private var fileIcon: NSImage?
    @State private var volume = PreviewAudioLevel.volume
    @State private var muted = PreviewAudioLevel.muted
    private static let updateInterval = CMTime(value: 1, timescale: 10)
    private static let hourSeconds = 3600.0
    private static let minimumDuration = 0.01
    static let maximumDisplayDurationSeconds = 365.0 * 24.0 * 3600.0
    private static let seekTimescale: CMTimeScale = 600
    private static let artworkSize: CGFloat = 168
    private static let iconSize: CGFloat = 128
    private static let artworkCornerRadius: CGFloat = 6
    private static let playButtonSize: CGFloat = 40
    private static let volumeWidth: CGFloat = 220
    private static let quietVolume: Float = 0.5

    var body: some View {
        VStack(spacing: 12) {
            artwork
            if metadata?.title != nil || metadata?.artist != nil {
                VStack(spacing: 2) {
                    if let title = metadata?.title {
                        Text(verbatim: title).font(.headline).lineLimit(2)
                    }
                    if let artist = metadata?.artist {
                        Text(verbatim: artist).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .multilineTextAlignment(.center)
                .accessibilityElement(children: .combine)
            }
            VStack(spacing: 2) {
                Slider(value: $position, in: 0...max(duration, Self.minimumDuration)) { editing in
                    scrubbing = editing
                    if !editing { player.seek(to: CMTime(seconds: position, preferredTimescale: Self.seekTimescale)) }
                }
                .controlSize(.small)
                .accessibilityLabel(Text("Position"))
                .accessibilityValue(Text("\(Self.format(position)) of \(Self.format(duration))"))
                HStack {
                    Text(verbatim: Self.format(position))
                    Spacer(minLength: 8)
                    Text(verbatim: Self.format(duration))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
            Button(action: toggle) {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.title).foregroundStyle(.primary)
                    .frame(width: Self.playButtonSize, height: Self.playButtonSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .previewShortcut(.playPause) {
                toggle()
                return true
            }
            .help(playing ? Text("Pause (Space)") : Text("Play (Space)"))
            .accessibilityLabel(playing ? Text("Pause") : Text("Play"))
            volumeControl
        }
        .onAppear {
            applyLevel()
            observe()
        }
        .onDisappear(perform: stopObserving)
        .onChange(of: volume) { applyLevel() }
        .onChange(of: muted) { applyLevel() }
        .task { await loadDetails() }
    }

    // Fixed slot avoids layout shift while loading.
    private var artwork: some View {
        Group {
            if let artwork = metadata?.artwork {
                Image(decorative: artwork, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Self.artworkCornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Self.artworkCornerRadius, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor))
                    }
            } else if let fileIcon {
                Image(nsImage: fileIcon).resizable()
                    .frame(width: Self.iconSize, height: Self.iconSize)
            }
        }
        .frame(width: Self.artworkSize, height: Self.artworkSize)
        .accessibilityHidden(true)
    }

    private var volumeControl: some View {
        HStack(spacing: 6) {
            Button {
                muted.toggle()
            } label: {
                Image(systemName: speakerSymbol).frame(width: 20, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .help(muted ? Text("Unmute") : Text("Mute"))
            .accessibilityLabel(muted ? Text("Unmute") : Text("Mute"))
            Slider(value: $volume, in: 0...1).controlSize(.mini)
                .accessibilityLabel(Text("Volume"))
                .accessibilityValue(Text(Double(volume).formatted(.percent.precision(.fractionLength(0)))))
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: Self.volumeWidth)
    }

    private var speakerSymbol: String {
        if muted || volume == 0 { return "speaker.slash.fill" }
        return volume < Self.quietVolume ? "speaker.wave.1.fill" : "speaker.wave.3.fill"
    }

    private func applyLevel() {
        player.volume = volume
        player.isMuted = muted
        PreviewAudioLevel.volume = volume
        PreviewAudioLevel.muted = muted
    }

    private func toggle() {
        if playing {
            player.pause()
        } else {
            if duration > 0, position >= duration - Self.minimumDuration { player.seek(to: .zero) }
            player.play()
        }
        playing.toggle()
    }

    private func observe() {
        observer = player.addPeriodicTimeObserver(forInterval: Self.updateInterval, queue: .main) { time in
            MainActor.assumeIsolated {
                playing = player.timeControlStatus != .paused
                if !scrubbing, time.seconds.isFinite { position = time.seconds }
            }
        }
    }

    private func stopObserving() {
        guard let observer else { return }
        player.removeTimeObserver(observer)
        self.observer = nil
    }

    private func loadDetails() async {
        guard !Task.isCancelled, let asset = player.currentItem?.asset else { return }
        do {
            let loaded = try await Self.loadDetails(asset: asset)
            guard !Task.isCancelled else { return }
            if let loadedDuration = loaded.duration { duration = loadedDuration }
            if loaded.metadata.artwork == nil { fileIcon = loadFileIcon(url) }
            metadata = loaded.metadata
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            Logger(category: "finder-preview").error(
                "Preview audio details failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    @MainActor
    static func loadDetails(asset: AVAsset) async throws -> (duration: Double?, metadata: PreviewAudioMetadata) {
        try Task.checkCancellation()
        var loadedDuration: Double?
        do {
            let seconds = try await asset.load(.duration).seconds
            try Task.checkCancellation()
            if seconds.isFinite, seconds >= 0 { loadedDuration = clampedDurationSeconds(seconds) }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            Logger(category: "finder-preview").error(
                "Preview audio duration failed: \(error.localizedDescription, privacy: .private)")
        }
        try Task.checkCancellation()
        let loadedMetadata = await PreviewAudioMetadata.load(asset)
        try Task.checkCancellation()
        return (loadedDuration, loadedMetadata)
    }

    static func clampedDurationSeconds(_ seconds: Double) -> Double {
        guard seconds.isFinite, seconds >= 0 else { return 0 }
        return min(seconds, maximumDisplayDurationSeconds)
    }

    static func format(_ seconds: Double) -> String {
        let clamped = clampedDurationSeconds(seconds)
        return Duration.seconds(clamped).formatted(
            .time(pattern: clamped >= hourSeconds ? .hourMinuteSecond : .minuteSecond))
    }
}
