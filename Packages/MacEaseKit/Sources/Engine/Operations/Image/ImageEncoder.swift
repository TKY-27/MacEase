import CoreGraphics
import Formats
import Foundation
import ImageIO

struct EncodeOptions {
    var quality: Double
    var opaqueBackground = RGBColor.white
    var loopCount: Int? = 0
    var metadata: CGImageMetadata?
    var appleCalibration: [String: NSNumber] = [:]
    var gainMaps: [ImageGainMap] = []
    var optimizesPNG = false
    /// `nil` keeps PNG lossless.
    var pngColors: Int?
    var maximumPNGBytes: Int64?
    var pngMaximumCompression = true
    var gifColors = 256
    var reportGIFReduction: ((Bool) -> Void)?
    var dithering = Dithering.ordered
    var svgColors = SVGColors.default
    var svgMode = SVGMode.trace
    var pixelsPerInch = ImageDocument.defaultPixelsPerInch
}

/// Callers pass only frames the format keeps.
enum ImageEncoder {
    static let maximumQuality = 100.0
    static let maximumICOEdge = 256
    private static let maximumTracingBytes: Int64 = 100_000_000
    private static let pointsPerInch = 72.0
    private static let maximumPaletteWorkers = 3
    private static let paletteWorkerAuxiliaryBytes = 32_000_000
    private static let opaquePaletteWorkerAuxiliaryBytes = 16_000_000
    private static let balancedPNGWorkingBytesPerPixel = 5
    private static let pngChunkOverhead = 12

    private struct PaletteCandidate: Sendable {
        var colors: Int
        var result: Result<Data, Error>
    }

    static func encode(
        _ frames: [ImageFrame], as format: ImageFormat, options: EncodeOptions,
        retaining retained: [CGImage] = [], preparedPixels: PixelBuffer? = nil
    ) throws -> Data {
        guard let first = frames.first else { throw EngineError.encodeFailed("no frames") }
        try validateWorkspace(frames, format: format, options: options, retaining: retained)
        if format == .heic, frames.count > 1 { throw EngineError.unsupportedCodec("HEICS") }
        switch format {
        case .gif:
            let gifFrames = try frames.map {
                try gifFrame($0, options: options, animated: frames.count > 1)
            }
            let gifOptions = GIFOptions(
                colors: options.gifColors, dithering: options.dithering, loopCount: try gifRepeatCount(options))
            return try GIFEncoder.encode(gifFrames, options: gifOptions)
        case .webp where frames.count > 1:
            let encoder = try WebPAnimationEncoder(
                width: first.image.width, height: first.image.height, quality: options.quality,
                loopCount: try shortLoopCount(options) ?? 1,
                xmp: xmp(options.metadata))
            for frame in frames { try encoder.add(frame.image, duration: frame.duration) }
            return try encoder.finish()
        case .webp:
            return try WebPEncoder.encode(
                preparedPixels ?? PixelBuffer(cgImage: first.image), quality: options.quality,
                xmp: xmp(options.metadata))
        case .avif:
            return try AVIFEncoder.encode(
                preparedPixels ?? PixelBuffer(cgImage: first.image), quality: options.quality,
                xmp: xmp(options.metadata))
        case .jxl:
            return try JXLEncoder.encode(
                preparedPixels ?? PixelBuffer(cgImage: first.image), quality: options.quality,
                xmp: xmp(options.metadata))
        case .png where frames.count == 1:
            if let colors = options.pngColors { return try quantized(first.image, colors: colors, options: options) }
            if options.optimizesPNG, first.image.colorSpace?.model == .rgb,
                let pixels = preparedPixels ?? PixelBuffer(exactly: first.image)
            {
                let profile = pixels.colorSpace.copyICCData() as Data?
                let chunks = try PNGFile.metadataChunks(iccProfile: profile, xmp: xmp(options.metadata))
                return try PNGOptimizer.encodeLossless(
                    pixels, ancillary: chunks, allowsGray: profile == nil,
                    maximumBytes: options.maximumPNGBytes,
                    maximumCompression: options.maximumPNGBytes != nil && options.pngMaximumCompression,
                    cancelled: { Task.isCancelled })
            }
            let encoded = try imageIO(frames, as: format, options: options)
            return options.optimizesPNG
                ? try PNGOptimizer.optimize(
                    encoded, maximumBytes: options.maximumPNGBytes,
                    maximumCompression: options.maximumPNGBytes != nil && options.pngMaximumCompression,
                    cancelled: { Task.isCancelled }) : encoded
        case .ico:
            return try ico(first.image)
        case .icns:
            return try icns(first.image)
        case .svg:
            if options.svgMode == .embeddedPNG {
                let png = try png(first.image)
                let svg = """
                    <svg xmlns="http://www.w3.org/2000/svg" width="\(first.image.width)" height="\(first.image.height)" viewBox="0 0 \(first.image.width) \(first.image.height)"><image width="\(first.image.width)" height="\(first.image.height)" href="data:image/png;base64,\(png.base64EncodedString())"/></svg>
                    """
                return Data(svg.utf8)
            }
            let pixels = try binaryAlphaPixels(first.image, options: options)
            let layers = SVGTracer.trace(pixels, colors: options.svgColors)
            return Data(SVGTracer.svg(layers, width: pixels.width, height: pixels.height).utf8)
        case .pdf:
            return try pdf(frames.map { ($0.image, options.pixelsPerInch) })
        case .png, .jpeg, .heic, .tiff, .bmp, .tga:
            return try imageIO(frames, as: format, options: options)
        }
    }

    static func encodeStreaming(
        frameCount: Int, as format: ImageFormat, options: EncodeOptions, to url: URL,
        frameAt: (Int) async throws -> ImageFrame
    ) async throws {
        guard frameCount > 0 else { throw EngineError.encodeFailed("no frames") }
        if format == .heic, frameCount > 1 { throw EngineError.unsupportedCodec("HEICS") }
        let first = try await frameAt(0)
        if frameCount == 1 {
            try encode([first], as: format, options: options).write(to: url)
            return
        }
        var options = options
        if format == .png {
            options.optimizesPNG = false
            options.pngColors = nil
        }
        try validateWorkspace([first], format: format, options: options, streaming: true)
        switch format {
        case .gif:
            let gifOptions = GIFOptions(
                colors: options.gifColors, dithering: options.dithering,
                loopCount: try gifRepeatCount(options), paletteScope: .perFrame)
            let encoder = try GIFEncoder.Stream(
                width: first.image.width, height: first.image.height, options: gifOptions, to: url)
            try encoder.add(
                gifFrame(first, options: options, animated: true))
            for index in 1..<frameCount {
                try Task.checkCancellation()
                try await autoreleasepoolFrame(index, frameAt: frameAt) { frame in
                    try validateWorkspace(
                        [frame], format: format, options: options, retaining: [first.image], streaming: true)
                    try encoder.add(
                        gifFrame(frame, options: options, animated: true))
                }
            }
            try encoder.finish()
        case .webp:
            do {
                let encoder = try WebPAnimationEncoder.Stream(
                    width: first.image.width, height: first.image.height, quality: options.quality,
                    loopCount: try shortLoopCount(options) ?? 1,
                    maximumEncodedBytes: Int(ImageMemoryLimits.encodedBytes),
                    xmp: xmp(options.metadata))
                try encoder.add(first.image, duration: first.duration)
                for index in 1..<frameCount {
                    try Task.checkCancellation()
                    try await autoreleasepoolFrame(index, frameAt: frameAt) { frame in
                        try validateWorkspace(
                            [frame], format: format, options: options, retaining: [first.image], streaming: true)
                        try encoder.add(frame.image, duration: frame.duration)
                    }
                }
                try encoder.finish(to: url)
            } catch WebPAnimationEncoder.Stream.Error.encodedSizeExceeded {
                throw FrameMemoryBudget.exceeded
            }
        case .png:
            try await imageIOStreaming(
                first: first, frameCount: frameCount, as: format, options: options, to: url, frameAt: frameAt)
        default:
            throw EngineError.unsupportedCodec(format.rawValue)
        }
    }

    private static func autoreleasepoolFrame(
        _ index: Int, frameAt: (Int) async throws -> ImageFrame,
        consume: (ImageFrame) throws -> Void
    ) async throws {
        let frame = try await frameAt(index)
        try autoreleasepool { try consume(frame) }
    }

    private static func imageIOStreaming(
        first: ImageFrame, frameCount: Int, as format: ImageFormat, options: EncodeOptions, to url: URL,
        frameAt: (Int) async throws -> ImageFrame
    ) async throws {
        guard
            let destination = CGImageDestinationCreateWithURL(
                url as CFURL, format.contentType.identifier as CFString, frameCount, nil)
        else { throw EngineError.unsupportedCodec(format.rawValue) }
        let metadata = format.holdsMetadata ? upright(options.metadata) : nil
        let animation = format.holdsAnimation ? AnimationKeys(type: format.contentType) : nil
        if let animation {
            CGImageDestinationSetProperties(
                destination, [animation.dictionary: [animation.loopCount: options.loopCount ?? 1]] as CFDictionary)
        }
        func add(_ frame: ImageFrame) throws {
            try validateWorkspace(
                [frame], format: format, options: options, retaining: [first.image], streaming: true)
            var settings: [CFString: Any] = [:]
            if let animation {
                let duration = try imageIODuration(frame.duration, format: format)
                settings[animation.dictionary] = [
                    animation.delay: duration, animation.unclampedDelay: duration,
                ]
            }
            CGImageDestinationAddImageAndMetadata(destination, frame.image, metadata, settings as CFDictionary)
        }
        try add(first)
        for index in 1..<frameCount {
            try Task.checkCancellation()
            try await autoreleasepoolFrame(index, frameAt: frameAt, consume: add)
        }
        guard CGImageDestinationFinalize(destination) else { throw EngineError.encodeFailed(format.rawValue) }
    }

    private static func imageIODuration(_ duration: Double, format: ImageFormat) throws -> Double {
        guard duration.isFinite, duration >= 0 else { throw EngineError.invalidInput(.invalidNumericParameter) }
        guard format == .png, duration > 0 else { return duration }
        // ImageIO truncates decoded Float delays.
        let rounded = Float(duration).nextUp
        guard rounded.isFinite else { throw EngineError.invalidInput(.invalidNumericParameter) }
        return Double(rounded)
    }

    static func validateWorkspace(
        _ frames: [ImageFrame], format: ImageFormat, options: EncodeOptions, retaining retained: [CGImage] = [],
        streaming: Bool = false
    ) throws {
        if ![.png, .tiff].contains(format), frames.contains(where: { ImageSDR.hasHDRPixels($0.image) }) {
            throw EngineError.imageHDRUnsupported
        }
        if format == .png, let loopCount = options.loopCount, UInt32(exactly: loopCount) == nil {
            throw EngineError.imageLoopCountUnsupported
        }
        if format == .svg, options.svgMode == .trace {
            var tracingBudget = FrameMemoryBudget(limitBytes: maximumTracingBytes)
            for frame in frames {
                try tracingBudget.reserve(width: frame.image.width, height: frame.image.height)
            }
        }
        var pixelCopies: Int64
        switch format {
        case .png where options.optimizesPNG && options.pngColors == nil:
            pixelCopies =
                frames.allSatisfy { $0.image.colorSpace?.model == .rgb && PixelBuffer.canReadExactly($0.image) } ? 4 : 6
        case .avif: pixelCopies = 4
        case .svg where options.svgMode == .embeddedPNG: pixelCopies = 7
        case .webp, .jxl, .svg: pixelCopies = 3
        case .gif: pixelCopies = 3
        case .png where options.pngColors != nil: pixelCopies = 3
        default: pixelCopies = format.holdsAlpha ? 1 : 2
        }
        if [.png, .tiff].contains(format), frames.contains(where: { ImageSDR.hasHDRPixels($0.image) }) {
            let hdrVerificationCopies: Int64 = 3
            pixelCopies = max(pixelCopies, hdrVerificationCopies)
        }
        if format == .gif || format == .svg && options.svgMode == .trace {
            let flatteningCopies: Int64 = 2
            pixelCopies += flatteningCopies
        }
        var budget = FrameMemoryBudget()
        var seen = Set<ObjectIdentifier>()
        for image in retained + frames.map(\.image) where seen.insert(ObjectIdentifier(image)).inserted {
            try budget.reserve(image)
        }
        if [.jpeg, .heic].contains(format) {
            for gainMap in options.gainMaps {
                guard let contents = gainMap.payload as? [CFString: Any],
                    let pixels = contents[kCGImageAuxiliaryDataInfoData] as? Data
                else { throw EngineError.imageGainMapUnsupported }
                try budget.reserve(width: pixels.count, height: 1, bytesPerPixel: 1)
            }
        }
        let streamCopies: Int64 = streaming && format == .gif ? 2 : streaming && format == .webp ? 1 : 0
        for frame in frames {
            try budget.reserve(
                width: frame.image.width, height: frame.image.height,
                bytesPerPixel: frame.image.bitsPerComponent > 8 ? 8 : 4,
                frameCount: pixelCopies + streamCopies)
        }
    }

    private static func gifRepeatCount(_ options: EncodeOptions) throws -> UInt16? {
        guard let plays = options.loopCount, plays != 1 else { return nil }
        guard plays >= 0, let repeats = UInt16(exactly: plays == 0 ? 0 : plays - 1) else {
            throw EngineError.imageLoopCountUnsupported
        }
        return repeats
    }

    private static func shortLoopCount(_ options: EncodeOptions) throws -> UInt16? {
        guard let loopCount = options.loopCount else { return nil }
        guard let count = UInt16(exactly: loopCount) else { throw EngineError.imageLoopCountUnsupported }
        return count
    }

    static func xmp(_ metadata: CGImageMetadata?) -> Data? {
        upright(metadata).flatMap { CGImageMetadataCreateXMPData($0, nil) as Data? }
    }

    static func preparePNGTargetPixels(
        _ frames: [ImageFrame], options: EncodeOptions, retaining retained: [CGImage]
    ) throws -> PixelBuffer? {
        guard frames.count == 1, let first = frames.first,
            first.image.colorSpace?.model == .rgb, first.image.bitsPerComponent == 8
        else { return nil }
        var lossless = options
        lossless.optimizesPNG = true
        lossless.pngColors = nil
        try validateWorkspace(frames, format: .png, options: lossless, retaining: retained)
        return try autoreleasepool {
            if let exact = PixelBuffer(exactly: first.image) { return exact }
            return try PixelBuffer(opaquePremultiplied: first.image, cancelled: { Task.isCancelled })
        }
    }

    static func quantizedCandidates(
        _ frames: [ImageFrame], colors: [Int], under target: Int64, options: EncodeOptions,
        retaining retained: [CGImage] = [], preparedPixels: PixelBuffer? = nil, checkingQuality: Bool = false
    ) async throws -> (encoded: Data, colors: Int, reducedColors: Bool)? {
        try Task.checkCancellation()
        guard let first = frames.first, let firstColors = colors.first else {
            throw EngineError.encodeFailed("no palette candidates")
        }
        var validationOptions = options
        validationOptions.pngColors = firstColors
        try validateWorkspace(frames, format: .png, options: validationOptions, retaining: retained)
        let pixels = try preparedPixels ?? autoreleasepool { try PixelBuffer(cgImage: first.image) }
        let chunks = try paletteChunks(pixels, metadata: options.metadata)
        let metadataBytes = chunks.reduce(0) { $0 + $1.payload.count + 12 }
        let concurrency = try paletteConcurrency(
            first.image, under: target, metadataBytes: metadataBytes, opaque: pixels.isOpaque, retaining: retained)
        let workers = concurrency.workers
        let dithering = options.dithering
        let parallelColors = concurrency.parallelFilters ? colors.last : nil
        for start in stride(from: 0, to: colors.count, by: workers) {
            try Task.checkCancellation()
            let batch = Array(colors[start..<min(start + workers, colors.count)])
            let candidates = await withTaskGroup(of: PaletteCandidate.self) { group in
                for colors in batch {
                    group.addTask {
                        do {
                            let encoded = try await PNGQuantizer.encodeTarget(
                                pixels, colors: colors, dithering: dithering, ancillary: chunks,
                                maximumBytes: target, parallelMaximumFilters: colors == parallelColors,
                                checkingQuality: checkingQuality)
                            return PaletteCandidate(colors: colors, result: .success(encoded))
                        } catch {
                            return PaletteCandidate(colors: colors, result: .failure(error))
                        }
                    }
                }
                var candidates: [PaletteCandidate] = []
                for await candidate in group {
                    candidates.append(candidate)
                    for colors in batch {
                        guard let completed = candidates.first(where: { $0.colors == colors }) else { break }
                        switch completed.result {
                        case .success(let encoded) where Int64(encoded.count) <= target:
                            group.cancelAll()
                            return candidates.sorted { $0.colors > $1.colors }
                        case .failure(let error)
                        where (error as? PNGOutputError) != .sizeLimitExceeded && !(error is PNGQuantizer.QualityError):
                            group.cancelAll()
                            return candidates.sorted { $0.colors > $1.colors }
                        default:
                            continue
                        }
                    }
                }
                return candidates.sorted { $0.colors > $1.colors }
            }
            try Task.checkCancellation()
            for candidate in candidates {
                do {
                    let encoded = try candidate.result.get()
                    if Int64(encoded.count) <= target {
                        let reduced = try PNGQuantizer.reducesColors(
                            pixels, to: candidate.colors, cancelled: { Task.isCancelled })
                        return (encoded, candidate.colors, reduced)
                    }
                } catch PNGOutputError.sizeLimitExceeded {
                    continue
                } catch PNGQuantizer.QualityError.unsuitablePalette {
                    continue
                }
            }
        }
        return nil
    }

    static func balancedPNG(
        _ frames: [ImageFrame], colors: Int, options: EncodeOptions, retaining retained: [CGImage],
        preparedPixels: PixelBuffer? = nil, usesPalette: Bool = true
    ) throws -> (encoded: Data, reducedColors: Bool, fixedBytes: Int, usesPalette: Bool) {
        guard let first = frames.first else { throw EngineError.encodeFailed("no frames") }
        var paletteOptions = options
        paletteOptions.pngColors = colors
        try validateWorkspace(frames, format: .png, options: paletteOptions, retaining: retained)
        return try autoreleasepool {
            let pixels = try preparedPixels ?? PixelBuffer(cgImage: first.image)
            let chunks = try paletteChunks(pixels, metadata: options.metadata)
            let metadataBytes = chunks.reduce(0) { $0 + $1.payload.count + pngChunkOverhead }
            try validateBalancedPNGWorkspace(
                first.image, pixels: pixels, metadataBytes: metadataBytes, retaining: retained, usesPalette: usesPalette
            )
            do {
                var palette: (encoded: Data, fixedBytes: Int)?
                if usesPalette {
                    do {
                        palette = try PNGQuantizer.encodeBalanced(
                            pixels, colors: colors, dithering: options.dithering, ancillary: chunks,
                            maximumBytes: ImageMemoryLimits.encodedBytes, cancelled: { Task.isCancelled })
                    } catch PNGQuantizer.QualityError.unsuitablePalette {
                        palette = nil
                    }
                }
                let candidate: (encoded: Data, fixedBytes: Int)
                if let palette {
                    candidate = palette
                } else {
                    try validateBalancedPNGWorkspace(
                        first.image, pixels: pixels, metadataBytes: metadataBytes, retaining: retained,
                        usesPalette: false)
                    let encoded = try PNGOptimizer.encodeLossless(
                        pixels, ancillary: chunks, allowsGray: pixels.colorSpace.name == PixelBuffer.sRGB.name,
                        maximumBytes: ImageMemoryLimits.encodedBytes, maximumCompression: false,
                        cancelled: { Task.isCancelled })
                    guard encoded.count <= ImageMemoryLimits.encodedBytes else { throw FrameMemoryBudget.exceeded }
                    candidate = (encoded, try PNGFile.fixedBytes(in: encoded))
                }
                let reduced =
                    palette != nil
                    ? try PNGQuantizer.reducesColors(pixels, to: colors, cancelled: { Task.isCancelled }) : false
                return (candidate.encoded, reduced, candidate.fixedBytes, palette != nil)
            } catch PNGOutputError.sizeLimitExceeded {
                throw FrameMemoryBudget.exceeded
            }
        }
    }

    private static func validateBalancedPNGWorkspace(
        _ image: CGImage, pixels: PixelBuffer, metadataBytes: Int, retaining retained: [CGImage], usesPalette: Bool
    ) throws {
        var budget = FrameMemoryBudget()
        var seen = Set<ObjectIdentifier>()
        for image in retained + [image] where seen.insert(ObjectIdentifier(image)).inserted {
            try budget.reserve(image)
        }
        try budget.reserve(width: pixels.width, height: pixels.height)
        let channels = pixels.isOpaque ? 3 : 4
        let workspaceBytes = usesPalette ? balancedPNGWorkingBytesPerPixel : channels * 3
        try budget.reserve(width: pixels.width, height: pixels.height, bytesPerPixel: workspaceBytes)
        try budget.reserve(width: paletteWorkerAuxiliaryBytes, height: 1, bytesPerPixel: 1)
        if metadataBytes > 0 {
            try budget.reserve(width: metadataBytes, height: 1, bytesPerPixel: 1, frameCount: 2)
        }
    }

    private static func paletteConcurrency(
        _ image: CGImage, under target: Int64, metadataBytes: Int, opaque: Bool, retaining retained: [CGImage]
    ) throws -> (workers: Int, parallelFilters: Bool) {
        for parallelFilters in [true, false] {
            for workers in stride(from: maximumPaletteWorkers, through: 1, by: -1) {
                do {
                    var budget = FrameMemoryBudget()
                    var seen = Set<ObjectIdentifier>()
                    for retainedImage in retained + [image] where seen.insert(ObjectIdentifier(retainedImage)).inserted
                    {
                        try budget.reserve(retainedImage)
                    }
                    try budget.reserve(width: image.width, height: image.height)
                    if metadataBytes > 0 { try budget.reserve(width: metadataBytes, height: 1, bytesPerPixel: 1) }
                    try budget.reserve(
                        width: image.width, height: image.height, bytesPerPixel: 3, frameCount: Int64(workers))
                    let outputBound = min(target, Int64(image.width) * Int64(image.height) * 2) + Int64(metadataBytes)
                    let filterWorkers = workers + (parallelFilters ? 1 : 0)
                    try budget.reserve(
                        width: Int(outputBound), height: 1, bytesPerPixel: 1, frameCount: Int64(filterWorkers * 2))
                    let auxiliary = opaque ? opaquePaletteWorkerAuxiliaryBytes : paletteWorkerAuxiliaryBytes
                    try budget.reserve(
                        width: auxiliary, height: 1, bytesPerPixel: 1, frameCount: Int64(workers - 1))
                    try budget.reserve(
                        width: parallelFilters ? paletteWorkerAuxiliaryBytes : auxiliary,
                        height: 1, bytesPerPixel: 1)
                    return (workers, parallelFilters)
                } catch EngineError.invalidInput(.frameMemoryExceeded) {
                    continue
                }
            }
        }
        throw FrameMemoryBudget.exceeded
    }

    private static func paletteChunks(_ pixels: PixelBuffer, metadata: CGImageMetadata?) throws -> [PNGChunk] {
        let standardRGB = pixels.colorSpace.name == PixelBuffer.sRGB.name
        let profile = standardRGB ? nil : pixels.colorSpace.copyICCData() as Data?
        var chunks = try PNGFile.metadataChunks(iccProfile: profile, xmp: xmp(metadata))
        if standardRGB {
            let perceptualIntent: UInt8 = 0
            chunks.append(PNGChunk(type: "sRGB", payload: Data([perceptualIntent])))
        }
        return chunks
    }

    private static func quantized(_ image: CGImage, colors: Int, options: EncodeOptions) throws -> Data {
        let pixels = try PixelBuffer(cgImage: image)
        let chunks = try paletteChunks(pixels, metadata: options.metadata)
        if options.maximumPNGBytes == nil {
            return try PNGQuantizer.encodeBalanced(
                pixels, colors: colors, dithering: options.dithering, ancillary: chunks,
                maximumBytes: ImageMemoryLimits.encodedBytes, checkingQuality: false,
                cancelled: { Task.isCancelled }
            ).encoded
        }
        return try PNGQuantizer.encode(
            pixels, colors: colors, dithering: options.dithering, ancillary: chunks,
            maximumBytes: options.maximumPNGBytes, cancelled: { Task.isCancelled })
    }

    static func hasTransparency(_ image: CGImage, partialOnly: Bool = false) throws -> Bool {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return false }
        var budget = FrameMemoryBudget()
        try budget.reserve(image)
        if image.bitsPerComponent <= 8 {
            try budget.reserve(width: image.width, height: image.height, frameCount: 2)
            let pixels = try PixelBuffer(cgImage: image)
            for offset in stride(from: 3, to: pixels.rgba.count, by: 4) {
                let alpha = pixels.rgba[offset]
                if alpha < UInt8.max, !partialOnly || alpha > 0 { return true }
            }
            return false
        }
        let channels = 4
        let componentBytes = MemoryLayout<Float>.size
        try budget.reserve(width: image.width, height: image.height, bytesPerPixel: channels * componentBytes)
        var samples = [Float](repeating: 0, count: image.width * image.height * channels)
        try samples.withUnsafeMutableBytes { buffer in
            guard
                let canvas = CGContext(
                    data: buffer.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: componentBytes * 8,
                    bytesPerRow: image.width * channels * componentBytes, space: PixelBuffer.sRGB,
                    bitmapInfo: CGBitmapInfo.floatComponents.union(.byteOrder32Little).rawValue
                        | CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw EngineError.encodeFailed("transparency inspection") }
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        for offset in stride(from: channels - 1, to: samples.count, by: channels) {
            if samples[offset] < 1, !partialOnly || samples[offset] > 0 { return true }
        }
        return false
    }

    private static func gifFrame(_ frame: ImageFrame, options: EncodeOptions, animated: Bool) throws -> GIFFrame {
        let pixels = try binaryAlphaPixels(frame.image, options: options)
        if let report = options.reportGIFReduction {
            let colors = options.gifColors - (animated || !pixels.isOpaque ? 1 : 0)
            let reduced: Bool
            if frame.image.bitsPerComponent > 8 {
                reduced = true
            } else {
                reduced = try PNGQuantizer.reducesColors(pixels, to: colors, cancelled: { Task.isCancelled })
            }
            report(reduced)
        }
        return GIFFrame(pixels: pixels, duration: frame.duration)
    }

    private static func binaryAlphaPixels(_ image: CGImage, options: EncodeOptions) throws -> PixelBuffer {
        let output =
            try hasTransparency(image, partialOnly: true)
            ? flattened(image, background: options.opaqueBackground) : image
        return try PixelBuffer(cgImage: output)
    }

    /// ImageIO's own flattening color is undefined.
    static func flattened(_ image: CGImage, background: RGBColor) throws -> CGImage {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        return try ImagePixels.draw(
            width: image.width, height: image.height, like: image, fill: ImagePixels.color(background)
        ) { context in
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
    }

    /// Decoded pixels are already upright.
    static func upright(_ metadata: CGImageMetadata?) -> CGImageMetadata? {
        guard let metadata, let copy = CGImageMetadataCreateMutableCopy(metadata) else { return nil }
        CGImageMetadataSetValueMatchingImageProperty(
            copy, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 1 as CFNumber)
        return copy
    }

    private static func imageIO(_ frames: [ImageFrame], as format: ImageFormat, options: EncodeOptions) throws
        -> Data
    {
        let animated = frames.count > 1 && format.holdsAnimation
        let data = NSMutableData()
        let type = format.contentType.identifier as CFString
        guard let destination = CGImageDestinationCreateWithData(data, type, frames.count, nil)
        else { throw EngineError.unsupportedCodec(format.rawValue) }
        var settings: [CFString: Any] = [:]
        if format.usesQuality {
            settings[kCGImageDestinationLossyCompressionQuality] = options.quality / maximumQuality
        }
        let metadata = format.holdsMetadata ? upright(options.metadata) : nil
        if animated, let keys = AnimationKeys(type: format.contentType) {
            CGImageDestinationSetProperties(
                destination, [keys.dictionary: [keys.loopCount: options.loopCount ?? 1]] as CFDictionary)
            for frame in frames {
                var frameSettings = settings
                let duration = try imageIODuration(frame.duration, format: format)
                frameSettings[keys.dictionary] = [keys.delay: duration, keys.unclampedDelay: duration]
                CGImageDestinationAddImageAndMetadata(destination, frame.image, metadata, frameSettings as CFDictionary)
            }
        } else {
            for frame in frames {
                let image =
                    format.holdsAlpha ? frame.image : try flattened(frame.image, background: options.opaqueBackground)
                if metadata == nil, !options.appleCalibration.isEmpty {
                    settings[kCGImagePropertyMakerAppleDictionary] = options.appleCalibration
                    CGImageDestinationAddImage(destination, image, settings as CFDictionary)
                } else {
                    CGImageDestinationAddImageAndMetadata(destination, image, metadata, settings as CFDictionary)
                }
            }
            if [.jpeg, .heic].contains(format) {
                for gainMap in options.gainMaps {
                    CGImageDestinationAddAuxiliaryDataInfo(destination, gainMap.type, gainMap.payload)
                }
            }
        }
        guard CGImageDestinationFinalize(destination) else { throw EngineError.encodeFailed(format.rawValue) }
        // ImageIO synthesizes EXIF even without metadata.
        if format == .png, metadata == nil {
            try PNGFile.removeMetadata(from: data)
        }
        if [.jpeg, .heic].contains(format), !options.gainMaps.isEmpty {
            guard let source = CGImageSourceCreateWithData(data, nil) else {
                throw EngineError.imageGainMapUnsupported
            }
            try ImageGainMap.verify(options.gainMaps, in: source, appleCalibration: options.appleCalibration)
        }
        if frames.contains(where: { ImageSDR.hasHDRPixels($0.image) }) {
            guard let source = CGImageSourceCreateWithData(data, nil) else {
                throw EngineError.imageHDRUnsupported
            }
            for (index, frame) in frames.enumerated() where ImageSDR.hasHDRPixels(frame.image) {
                guard let written = CGImageSourceCreateImageAtIndex(source, index, nil),
                    ImageSDR.hasHDRPixels(written), written.colorSpace?.name == frame.image.colorSpace?.name,
                    written.bitsPerComponent >= frame.image.bitsPerComponent
                else { throw EngineError.imageHDRUnsupported }
            }
        }
        return data as Data
    }

    static func png(_ image: CGImage) throws -> Data {
        try imageIO([ImageFrame(image: image, duration: 0)], as: .png, options: EncodeOptions(quality: maximumQuality))
    }

    /// Transparent padding makes non-square inputs square.
    static func square(_ image: CGImage) throws -> CGImage {
        guard image.width != image.height else { return image }
        let edge = max(image.width, image.height)
        return try ImagePixels.padded(image, width: edge, height: edge, fill: nil)
    }

    private static func ico(_ image: CGImage) throws -> Data {
        let square = try square(image)
        let edge = min(square.width, maximumICOEdge)
        let sizes = ICOFile.standardSizes.filter { $0 <= edge }
        let entries = try (sizes.isEmpty ? [ICOFile.standardSizes[0]] : sizes).map { size in
            (size: size, png: try png(ImagePixels.scaled(square, width: size, height: size)))
        }
        return try ICOFile.write(entries)
    }

    private static func icns(_ image: CGImage) throws -> Data {
        let square = try square(image)
        var pngBySize: [Int: Data] = [:]
        for size in Set(ICNSFile.pngElements.map(\.size)) {
            pngBySize[size] = try png(ImagePixels.scaled(square, width: size, height: size))
        }
        return try ICNSFile.write(pngBySize: pngBySize)
    }

    static func pdf(_ pages: [(image: CGImage, pixelsPerInch: Double)]) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
            let context = CGContext(consumer: consumer, mediaBox: nil, nil)
        else { throw EngineError.encodeFailed("PDF context") }
        for (page, pixelsPerInch) in pages { addPDFPage(page, pixelsPerInch: pixelsPerInch, to: context) }
        context.closePDF()
        return data as Data
    }

    static func pdfContext(writingTo url: URL) throws -> CGContext {
        guard let context = CGContext(url as CFURL, mediaBox: nil, nil) else {
            throw EngineError.encodeFailed("PDF context")
        }
        return context
    }

    static func addPDFPage(_ page: CGImage, pixelsPerInch: Double, to context: CGContext) {
        let scale = pointsPerInch / max(pixelsPerInch, 1)
        var box = CGRect(x: 0, y: 0, width: Double(page.width) * scale, height: Double(page.height) * scale)
        context.beginPage(mediaBox: &box)
        context.interpolationQuality = .high
        context.draw(page, in: box)
        context.endPage()
    }
}
