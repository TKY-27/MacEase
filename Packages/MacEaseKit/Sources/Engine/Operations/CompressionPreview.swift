import CoreGraphics
import Formats
import Foundation

public struct CompressionPreview: Sendable {
    public let originalBytes: Int64
    public let outputBytes: Int64
    public let frames: [(original: CGImage, output: CGImage, second: Double)]
    public let sampleDuration: Double?
    public private(set) var imageHint: ImageHint?

    public struct ImageHint: Sendable {
        let url: URL
        let stamp: MediaSourceStamp
        let compression: ImageCompression
        let settings: ImageSettings
        let outputMode: Settings.OutputMode
        let quality: ImageCompressor.Quality
        let bytes: Int

        func matches(_ input: URL, _ options: ImageCompression, _ current: Settings) -> Bool {
            url == input && compression == options && settings == current.image && outputMode == current.outputMode
                && stamp.fileStamp.matchesIdentity(input.path)
        }
    }

    private static let maximumDimension = 1280
    private static let gate = LaneGate(width: 1)

    public static func render(
        _ url: URL, options: OperationOptions, settings: Settings, staging: StagingArea, imageHint: ImageHint? = nil
    ) async throws -> CompressionPreview? {
        try await gate.acquire()
        let context = ItemContext(settings: settings, staging: staging) { _ in }
        context.requirePrivateStaging()
        defer {
            context.removeStaging()
            Task { await gate.release() }
        }
        let stamp = try MediaSourceStamp(url: url)
        guard let originalBytes = stamp.fileStamp.size, originalBytes > 0 else {
            throw EngineError.decodeFailed("empty input")
        }
        let preview: CompressionPreview?
        switch options {
        case .image(.compress(let compression)):
            guard case .bytes(let target) = compression.goal, target > 0 else {
                throw EngineError.invalidInput(.invalidNumericParameter)
            }
            let match = imageHint?.matches(url, compression, settings) == true ? imageHint : nil
            if let trial = try await imageTrial(url, compression, context: context, hint: match) {
                guard let bytes = try trial.output.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
                    throw EngineError.encodeFailed("empty image output")
                }
                try Task.checkCancellation()
                let after = try await image(ImageDocument.load(trial.output))
                let hint = trial.quality.map {
                    ImageHint(
                        url: url, stamp: stamp, compression: compression, settings: settings.image,
                        outputMode: settings.outputMode, quality: $0, bytes: bytes)
                }
                preview = CompressionPreview(
                    originalBytes: originalBytes, outputBytes: Int64(bytes),
                    frames: [(trial.original, after, 0)], sampleDuration: nil, imageHint: hint)
            } else {
                preview = nil
            }
        case .video(.compress(let compression)):
            guard case .bytes(let target) = compression.goal, target > 0 else {
                throw EngineError.invalidInput(.invalidNumericParameter)
            }
            if originalBytes <= target {
                try await StagedMediaFallback.rejectExternalReferencesIfApplicable(url)
                preview = nil
            } else {
                let input = try await MediaInput.open(url, forPreview: true)
                preview = try await video(
                    input, originalBytes: originalBytes, compression: compression, context: context)
            }
        default:
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
        try Task.checkCancellation()
        try stamp.validate(url)
        return preview
    }

    // Release source pixels before decoding output.
    private static func imageTrial(
        _ url: URL, _ compression: ImageCompression, context: ItemContext, hint: ImageHint?
    ) async throws
        -> (original: CGImage, output: URL, quality: ImageCompressor.Quality?)?
    {
        let document = try await ImageDocument.load(url)
        var quality: ImageCompressor.Quality?
        let result = try await ImageCompressor.compress(document, compression, context: context, preview: hint) {
            quality = $0
        }
        try Task.checkCancellation()
        let output: URL
        switch result {
        case .skipped(.alreadyDone): return nil
        case .replace(_, let file): output = file.url
        case .derived(_, let files) where files.count == 1: output = files[0].url
        default: throw EngineError.encodeFailed("unexpected image output")
        }
        return (try image(document), output, quality)
    }

    private static func image(_ document: ImageDocument) throws -> CGImage {
        try Task.checkCancellation()
        let source = document.containsHDRPixels ? try document.toneMappedToSDR().first : document.first
        let scale = min(1, Double(maximumDimension) / Double(max(source.width, source.height)))
        return try ImagePixels.scaled(
            source, width: max(1, Int(Double(source.width) * scale)), height: max(1, Int(Double(source.height) * scale))
        )
    }

    private static func video(
        _ input: MediaInput, originalBytes: Int64, compression: VideoCompression, context: ItemContext
    ) async throws -> CompressionPreview {
        let trial = try await VideoCompressor.trial(compression, input: input, context: context)
        try Task.checkCancellation()
        let duration = Double(trial.duration) / Double(Nanoseconds.perSecond)
        let estimate = Double(trial.bytes) * Double(input.duration) / Double(trial.duration)
        guard let bytes = Int64(exactly: estimate.rounded()) else {
            throw EngineError.encodeFailed("video size out of range")
        }
        let count = min(6, max(1, Int(trial.duration / max(1, input.frameDuration))))
        let times = (0..<count).map { (Double($0) + 0.5) * duration / Double(count) }
        let size = input.displaySize
        let scale = min(1, Double(maximumDimension) / Double(max(size.width, size.height)))
        let width = max(2, Int(Double(size.width) * scale))
        let before: [CGImage]
        let after: [CGImage]
        if canDecodeTogether(input) {
            async let comparison = leadingFrames(MediaInput.open(trial.url), times: times, width: width)
            before = try await leadingFrames(input, times: times, width: width)
            after = try await comparison
        } else {
            before = try await leadingFrames(input, times: times, width: width)
            try Task.checkCancellation()
            after = try await leadingFrames(MediaInput.open(trial.url), times: times, width: width)
        }
        return CompressionPreview(
            originalBytes: originalBytes, outputBytes: bytes,
            frames: times.indices.map { (before[$0], after[$0], times[$0]) }, sampleDuration: duration)
    }

    private static func canDecodeTogether(_ input: MediaInput) -> Bool {
        // Both decoders retain full-resolution reference frames.
        for size in [input.codedSize, input.displaySize] {
            guard max(size.width, size.height) <= 1920, min(size.width, size.height) <= 1080 else { return false }
        }
        var pressure: Int32 = 0
        var length = MemoryLayout.size(ofValue: pressure)
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &length, nil, 0) == 0
            && pressure == DispatchSource.MemoryPressureEvent.normal.rawValue
    }

    static func leadingFrames(_ input: MediaInput, times: [Double], width: Int) async throws -> [CGImage] {
        let size = input.displaySize
        guard size.width > 0, size.height > 0, input.duration > 0, width > 0,
            let height = Int(exactly: (Double(size.height) * Double(width) / Double(size.width)).rounded())
        else { throw EngineError.invalidInput(.invalidNumericParameter) }
        let edit = FrameEdit(
            displayOrientation: try input.displayOrientation,
            size: PixelSize(width: width, height: max(1, height)).evened())
        // Ordered samples need no whole-file index.
        let sampler = try await FrameSampler(
            input: input, frameDuration: 1, edit: edit, start: 0, end: input.duration, holdsLastFrame: true)
        var images: [CGImage] = []
        for second in times {
            let time = min(try Nanoseconds.from(seconds: second), input.duration - 1)
            guard let frame = try await sampler.next(sourceTime: time, timestamp: time) else {
                throw EngineError.decodeFailed("no frame at that time")
            }
            images.append(try CGImage.make(from: frame.image))
        }
        return images
    }
}
