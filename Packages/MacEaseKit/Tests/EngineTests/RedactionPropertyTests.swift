import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import Formats
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Engine

/// Covered pixels reach output only as documented.
@Suite(.serialized) struct RedactionPropertyTests {
    struct Region {
        let crop: EditCrop
        let style: RedactionStyle
        /// Columns and top-down rows it covers.
        let columns: Range<Int>
        let rows: Range<Int>
    }

    // MARK: Video frames

    @Test func videoFramesIgnoreEverythingUnderSolidMasks() throws {
        let seed: UInt64 = 10_103
        var random = SeededRandom(seed: seed)
        let formats: [(OSType, String)] = [
            (kCVPixelFormatType_32BGRA, "BGRA"), (kCVPixelFormatType_422YpCbCr8, "4:2:2"),
            (kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, "4:2:0"),
        ]
        for index in 0..<24 {
            let (format, formatName) = formats[index % formats.count]
            let joined = index % 6 >= 3
            let width = Int.random(in: 20...48, using: &random) * 2
            let height = Int.random(in: 20...48, using: &random) * 2
            let canvas =
                joined
                ? PixelSize(
                    width: Int.random(in: 24...96, using: &random) * 2,
                    height: Int.random(in: 24...96, using: &random) * 2)
                : PixelSize(width: width, height: height)
            let regions = Self.regions(width: canvas.width, height: canvas.height, using: &random)
            let imageEdit = Self.edit(regions: regions, using: &random)
            var frameEdit = FrameEdit()
            frameEdit.hasOverlays = true
            frameEdit.editorGeometry = imageEdit.geometry
            frameEdit.adjustments = imageEdit.adjustments
            if joined { frameEdit.fitCanvas = canvas }
            if Bool.random(using: &random) {
                frameEdit.size = PixelSize(
                    width: Int.random(in: 16...80, using: &random) * 2,
                    height: Int.random(in: 16...80, using: &random) * 2)
            }
            let covered = Self.coveredSourcePixels(
                width: width, height: height, canvas: canvas, regions: regions.filter { $0.style == .solid })
            let label: Comment =
                "seed \(seed) case \(index) \(formatName) \(width)x\(height) on \(canvas.width)x\(canvas.height) \(regions.map(\.style))"
            let processor = try FrameProcessor(source: PixelSize(width: width, height: height), edit: frameEdit)
            var samples = Self.noise(width * height, using: &random)
            var outputs: [[UInt8]] = []
            for _ in 0..<2 {
                let frame = try Self.frame(format: format, width: width, height: height, samples: samples)
                outputs.append(
                    try PixelBuffer(
                        cgImage: CGImage.make(from: processor.process(frame, overlays: imageEdit.overlays))
                    ).rgba)
                samples = Self.reshuffled(
                    samples, format: format, width: width, height: height, covered: covered, using: &random)
            }
            #expect(outputs[0] == outputs[1], label)
        }
    }

    @Test func joinedVideoFilesAndPreviewIgnoreEverythingUnderSolidMasks() async throws {
        let seed: UInt64 = 10_104
        var random = SeededRandom(seed: seed)
        for index in 0..<3 {
            let canvas = PixelSize(
                width: Int.random(in: 48...80, using: &random) * 2, height: Int.random(in: 48...80, using: &random) * 2)
            let small = PixelSize(
                width: Int.random(in: 12...32, using: &random) * 2, height: Int.random(in: 12...32, using: &random) * 2)
            let regions = Self.regions(width: canvas.width, height: canvas.height, using: &random)
            var edit = VideoEdit()
            edit.geometry = Self.edit(regions: regions, using: &random).geometry
            let solid = regions.filter { $0.style == .solid }
            let levels = [canvas, small].map { Self.noise($0.width * $0.height, using: &random) }
            let altered = zip([canvas, small], levels).map { size, levels in
                var altered = levels
                let covered = Self.coveredSourcePixels(
                    width: size.width, height: size.height, canvas: canvas, regions: solid)
                for pixel in covered {
                    for channel in 0..<3 { altered[pixel * 3 + channel] = UInt8.random(in: 0...255, using: &random) }
                }
                return altered
            }
            let label: Comment =
                "seed \(seed) case \(index) \(small.width)x\(small.height) on \(canvas.width)x\(canvas.height) \(regions.map(\.style))"
            var saved: [[[UInt8]]] = []
            var shown: [[[UInt8]]] = []
            for variant in [levels, altered] {
                let folder = try AudioSignals.temporaryFolder()
                var urls: [URL] = []
                for (clip, (size, clipLevels)) in zip([canvas, small], variant).enumerated() {
                    urls.append(
                        try await Self.losslessMovie(
                            width: size.width, height: size.height, levels: clipLevels,
                            to: folder.appending(path: "clip\(clip).mov")))
                }
                var joined = edit
                joined.sources = try urls.map {
                    VideoEditSource(url: $0, duration: 0.1, stamp: try MediaSourceStamp(url: $0))
                }
                joined.segments = [VideoSegment(start: 0, end: 0.1), VideoSegment(start: 0, end: 0.1, sourceIndex: 1)]
                joined.overlays = (0..<2).flatMap { source in
                    regions.map {
                        TimedOverlay(
                            overlay: EditOverlay(mark: .redaction(rect: $0.crop, style: $0.style)), sourceIndex: source,
                            start: 0, end: 0.1)
                    }
                }
                let engine = try ImageFixtures.engine(concurrency: 1)
                let outcome = await engine.run(
                    MediaEditing.video(url: urls[0], edit: joined, settings: Settings()), settings: Settings()
                ) { _ in }
                guard case .succeeded(let outputs, _) = outcome.outcomes.first, let output = outputs.first else {
                    Issue.record("expected a joined export, \(label)")
                    return
                }
                let playback = try await VideoEditorPlayback.joined(
                    urls: urls, edit: joined, sourceSize: CGSize(width: canvas.width, height: canvas.height))
                let preview = AVAssetImageGenerator(asset: playback.asset)
                preview.videoComposition = playback.videoComposition
                let file = AVAssetImageGenerator(asset: AVURLAsset(url: output))
                var frames: [[[UInt8]]] = [[], []]
                for (slot, generator) in [file, preview].enumerated() {
                    generator.requestedTimeToleranceBefore = .zero
                    generator.requestedTimeToleranceAfter = .zero
                    for second in [0.05, 0.15] {
                        let image = try await generator.image(at: CMTime(seconds: second, preferredTimescale: 600))
                            .image
                        frames[slot].append(try PixelBuffer(cgImage: image).rgba)
                    }
                }
                saved.append(frames[0])
                shown.append(frames[1])
            }
            #expect(saved[0] == saved[1], "saved \(label)")
            #expect(shown[0] == shown[1], "preview \(label)")
        }
    }

    // MARK: Generators

    static func regions(width: Int, height: Int, using random: inout SeededRandom) -> [Region] {
        let styles: [RedactionStyle] =
            [.solid]
            + (0..<Int.random(in: 1...3, using: &random)).map { _ in
                RedactionStyle.allCases.randomElement(using: &random) ?? .solid
            }
        // Masks often overlap around the middle.
        let overlapping = Bool.random(using: &random)
        return styles.shuffled(using: &random).map { style in
            let range = overlapping ? 0.25...0.45 : 0...0.7
            let x = Double.random(in: range, using: &random)
            let y = Double.random(in: range, using: &random)
            let crop = EditCrop(
                x: x, y: y, width: Double.random(in: 0.08...min(0.45, 1 - x), using: &random),
                height: Double.random(in: 0.08...min(0.45, 1 - y), using: &random))
            let left = Int(floor(crop.x * Double(width)))
            let right = Int(ceil((crop.x + crop.width) * Double(width)))
            let bottom = Int(floor((1 - crop.y - crop.height) * Double(height)))
            let top = Int(ceil((1 - crop.y) * Double(height)))
            return Region(
                crop: crop, style: style, columns: max(0, left)..<min(width, right),
                rows: max(0, height - top)..<min(height, height - bottom))
        }
    }

    static func edit(regions: [Region], using random: inout SeededRandom) -> ImageEdit {
        var edit = ImageEdit()
        edit.geometry.quarterTurns = Int.random(in: 0...3, using: &random)
        edit.geometry.flipHorizontal = Bool.random(using: &random)
        edit.geometry.flipVertical = Bool.random(using: &random)
        edit.geometry.straighten = Bool.random(using: &random) ? Double.random(in: -20...20, using: &random) : 0
        if Bool.random(using: &random) {
            edit.geometry.crop = EditCrop(x: 0.05, y: 0.1, width: 0.9, height: 0.8)
        }
        for adjustment in MediaAdjustment.allCases where Int.random(in: 0..<4, using: &random) == 0 {
            edit.adjustments[adjustment] = Double.random(in: adjustment.range, using: &random)
        }
        edit.adjustments.style = MediaStyle.allCases.randomElement(using: &random) ?? .original
        var overlays = regions.map { EditOverlay(mark: .redaction(rect: $0.crop, style: $0.style)) }
        if let first = regions.first, Bool.random(using: &random) {
            overlays.append(
                EditOverlay(mark: .shape(.rectangle, rect: first.crop, color: .yellow, size: .medium)))
            overlays.append(
                EditOverlay(
                    mark: .stroke(
                        EditStroke(
                            ink: .marker, color: .blue, size: .large, opacity: 0.5,
                            points: [
                                EditPoint(x: first.crop.x, y: first.crop.y),
                                EditPoint(x: first.crop.x + first.crop.width, y: first.crop.y + first.crop.height),
                            ]))))
        }
        edit.overlays = overlays.shuffled(using: &random)
        return edit
    }

    /// RGB levels, three per pixel.
    static func noise(_ count: Int, using random: inout SeededRandom) -> [UInt8] {
        (0..<count * 3).map { _ in UInt8.random(in: 0...255, using: &random) }
    }

    /// Source pixels wholly inside a canvas region.
    static func coveredSourcePixels(width: Int, height: Int, canvas: PixelSize, regions: [Region]) -> Set<Int> {
        let factor = min(Double(canvas.width) / Double(width), Double(canvas.height) / Double(height))
        let left = (Double(canvas.width) - Double(width) * factor) / 2
        let top = (Double(canvas.height) - Double(height) * factor) / 2
        var covered = Set<Int>()
        for row in 0..<height {
            for column in 0..<width {
                let pixel = CGRect(
                    x: left + Double(column) * factor, y: top + Double(row) * factor, width: factor, height: factor
                ).insetBy(dx: 1e-9, dy: 1e-9)
                let inside = regions.contains { region in
                    let bounds = CGRect(
                        x: region.columns.lowerBound, y: region.rows.lowerBound, width: region.columns.count,
                        height: region.rows.count)
                    return bounds.contains(pixel)
                }
                if inside { covered.insert(row * width + column) }
            }
        }
        return covered
    }

    /// Redraws samples decoded only into covered pixels.
    static func reshuffled(
        _ samples: [UInt8], format: OSType, width: Int, height: Int, covered: Set<Int>,
        using random: inout SeededRandom
    ) -> [UInt8] {
        var next = samples
        // Upsampling reaches one pixel (docs/spikes.md).
        let (horizontal, vertical, reach) =
            switch format {
            case kCVPixelFormatType_422YpCbCr8: (2, 1, 1)
            case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: (2, 2, 1)
            default: (1, 1, 0)
            }
        for pixel in covered { next[pixel * 3] = UInt8.random(in: 0...255, using: &random) }
        for row in stride(from: 0, to: height, by: vertical) {
            for column in stride(from: 0, to: width, by: horizontal) {
                let footprint = (row - reach..<row + vertical + reach).flatMap { y in
                    (column - reach..<column + horizontal + reach).map { x in
                        (0..<width).contains(x) && (0..<height).contains(y) ? y * width + x : -1
                    }
                }
                guard footprint.allSatisfy(covered.contains) else { continue }
                for channel in 1...2 {
                    next[(row * width + column) * 3 + channel] = UInt8.random(in: 0...255, using: &random)
                }
            }
        }
        return next
    }

    /// Three samples per pixel, luma first.
    static func frame(format: OSType, width: Int, height: Int, samples: [UInt8]) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, width, height, format, nil, &created) == kCVReturnSuccess)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        func sample(_ x: Int, _ y: Int, _ channel: Int) -> UInt8 { samples[(y * width + x) * 3 + channel] }
        switch format {
        case kCVPixelFormatType_422YpCbCr8:
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                for pair in 0..<width / 2 {
                    let pixel = base + y * rowBytes + pair * 4
                    pixel[0] = sample(pair * 2, y, 1)
                    pixel[1] = sample(pair * 2, y, 0)
                    pixel[2] = sample(pair * 2, y, 2)
                    pixel[3] = sample(pair * 2 + 1, y, 0)
                }
            }
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
            let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            for y in 0..<height {
                for x in 0..<width { luma[y * lumaRow + x] = 16 + sample(x, y, 0) % 220 }
            }
            let chroma = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
                .assumingMemoryBound(to: UInt8.self)
            let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
            for y in 0..<height / 2 {
                for x in 0..<width / 2 {
                    chroma[y * chromaRow + x * 2] = 16 + sample(x * 2, y * 2, 1) % 225
                    chroma[y * chromaRow + x * 2 + 1] = 16 + sample(x * 2, y * 2, 2) % 225
                }
            }
        default:
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<height {
                for x in 0..<width {
                    let pixel = base + y * rowBytes + x * 4
                    pixel[0] = sample(x, y, 2)
                    pixel[1] = sample(x, y, 1)
                    pixel[2] = sample(x, y, 0)
                    pixel[3] = 255
                }
            }
        }
        return buffer
    }

    // MARK: Files

    /// Uncompressed BGRA, so decoded pixels equal `levels`.
    static func losslessMovie(width: Int, height: Int, levels: [UInt8], to url: URL) async throws -> URL {
        let frame = try frame(format: kCVPixelFormatType_32BGRA, width: width, height: height, samples: levels)
        var format: CMVideoFormatDescription?
        try #require(
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: nil, imageBuffer: frame, formatDescriptionOut: &format) == noErr)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: format)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for index in 0..<3 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            try #require(adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
        return url
    }
}
