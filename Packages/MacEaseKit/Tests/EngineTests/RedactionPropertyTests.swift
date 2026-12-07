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
@Suite(TestTemporaryFolders(), .serialized) struct RedactionPropertyTests {
    /// Sources a photo edit can start from.
    enum Depth: CaseIterable {
        case eight, sixteen, float, gray

        var type: UTType { self == .float ? .tiff : .png }
    }

    struct Region {
        let crop: EditCrop
        let style: RedactionStyle
        /// Columns and top-down rows it covers.
        let columns: Range<Int>
        let rows: Range<Int>
    }

    // MARK: Photos

    @Test func fullFrameMaskRespectsTheRasterBudget() throws {
        for (width, height, fits) in [(9_600, 9_600, false), (83_333_072, 1, true), (83_333_088, 1, false)] {
            let region = CGRect(x: 0, y: 0, width: width, height: height)
            let check = {
                try ImagePixels.checkMaskBudget(
                    sourceRowBytes: width * 4, convertedRowBytes: nil, height: height,
                    renderedPixelBytes: 4, regions: [region])
            }
            if fits {
                try check()
            } else {
                #expect(throws: FrameMemoryBudget.exceeded, performing: check)
            }
        }
    }

    @Test func maskBudgetIncludesConversionAndExpandedRGBScratch() throws {
        let full = CGRect(x: 0, y: 0, width: 10_000, height: 10_000)
        for (rowBytes, conversion) in [(10_000, 40_000 as Int?), (30_000, nil)] {
            #expect(throws: FrameMemoryBudget.exceeded) {
                try ImagePixels.checkMaskBudget(
                    sourceRowBytes: rowBytes, convertedRowBytes: conversion, height: 10_000,
                    renderedPixelBytes: 4, regions: [full])
            }
        }
    }

    @Test func fullFrameMaskSavesBlackPixels() async throws {
        let folder = try AudioSignals.temporaryFolder()
        let source = try ImageFixtures.write(
            [ImageFixtures.photo(width: 8, height: 8)], as: .png, to: folder.appending(path: "photo.png"))
        var edit = ImageEdit()
        edit.sourceStamp = try MediaSourceStamp(url: source)
        edit.overlays = [EditOverlay(mark: .redaction(rect: EditCrop(), style: .solid))]
        let outputs = try await Self.export([PhotoEditInput(url: source, edit: edit)])
        let image = try ImageFixtures.image(#require(outputs.first))
        for y in 0..<8 {
            for x in 0..<8 { #expect(try ImageFixtures.pixel(image, x: x, y: y) == [0, 0, 0, 255]) }
        }
    }

    @Test(arguments: Depth.allCases)
    func photoOutputIgnoresEverythingUnderSolidMasksAndPixelOrderInMosaicBlocks(depth: Depth) async throws {
        let seed: UInt64 = 10_101
        var random = SeededRandom(seed: seed)
        let folder = try AudioSignals.temporaryFolder()
        var photos: [PhotoEditInput] = []
        var labels: [String] = []
        var previews: [(edit: ImageEdit, urls: [URL], label: String)] = []
        for index in 0..<10 {
            let width = Int.random(in: 40...72, using: &random)
            let height = Int.random(in: 40...72, using: &random)
            let regions = Self.regions(width: width, height: height, using: &random)
            var edit = Self.edit(regions: regions, using: &random)
            edit.autoEnhance = index.isMultiple(of: 3)
            let original = Self.noise(width * height, using: &random)
            let altered = Self.altered(original, width: width, height: height, regions: regions, using: &random)
            let label =
                "seed \(seed) \(depth) case \(index) \(width)x\(height) \(regions.map(\.style)) auto \(edit.autoEnhance)"
            var urls: [URL] = []
            for (name, levels) in [("a", original), ("b", altered)] {
                let url = try Self.write(
                    levels, width: width, height: height, depth: depth,
                    to: folder.appending(path: "\(index)\(name).\(depth.type.preferredFilenameExtension ?? "png")"))
                var stamped = edit
                stamped.sourceStamp = try MediaSourceStamp(url: url)
                photos.append(PhotoEditInput(url: url, edit: stamped))
                urls.append(url)
            }
            labels.append(label)
            previews.append((edit, urls, label))
        }
        for (edit, urls, label) in previews {
            let left = try await ImageDocument.load(urls[0]).masked(by: edit.overlays)
            let right = try await ImageDocument.load(urls[1]).masked(by: edit.overlays)
            #expect(try Self.pixels(left.first) == Self.pixels(right.first), "masked source \(label)")
        }
        // Compare saves with equally warm shaders.
        _ = try await Self.export(stride(from: 0, to: photos.count, by: 2).map { photos[$0] })
        let outputs = try await Self.export(photos)
        for (pair, label) in zip(stride(from: 0, to: outputs.count, by: 2), labels) {
            #expect(try Self.pixels(outputs[pair]) == Self.pixels(outputs[pair + 1]), "export \(label)")
        }
        for (edit, urls, label) in previews {
            for dimension in [1600, 33] {
                var rendered: [Data] = []
                for url in urls {
                    let source = try await PhotoEditorSource.open(url)
                    rendered.append(try Self.pixels(await source.render(edit, maximumDimension: dimension)))
                }
                #expect(rendered[0] == rendered[1], "preview \(dimension) \(label)")
            }
        }
    }

    @Test(arguments: Depth.allCases)
    func masksPreserveDistantSamplesAtExportPrecision(depth: Depth) async throws {
        let seed: UInt64 = 10_102
        var random = SeededRandom(seed: seed)
        let folder = try AudioSignals.temporaryFolder()
        var photos: [PhotoEditInput] = []
        var cases: [(edit: ImageEdit, regions: [Region], size: CGSize, label: String)] = []
        for index in 0..<8 {
            let width = Int.random(in: 64...96, using: &random)
            let height = Int.random(in: 64...96, using: &random)
            let regions = Self.regions(width: width, height: height, using: &random)
            var masked = Self.edit(regions: regions, using: &random)
            // Local filters read masked pixels by design.
            for adjustment in [MediaAdjustment.highlights, .shadows, .noiseReduction, .sharpness] {
                masked.adjustments[adjustment] = 0
            }
            masked.adjustments[.exposure] = Double.random(in: -1...1, using: &random)
            var plain = masked
            plain.overlays.removeAll { !$0.isAnnotation }
            let levels = Self.noise(width * height, using: &random)
            for (name, edit) in [("masked", masked), ("plain", plain)] {
                let url = try Self.write(
                    levels, width: width, height: height, depth: depth,
                    to: folder.appending(path: "\(index)\(name).\(depth.type.preferredFilenameExtension ?? "png")"))
                var stamped = edit
                stamped.sourceStamp = try MediaSourceStamp(url: url)
                photos.append(PhotoEditInput(url: url, edit: stamped))
            }
            cases.append(
                (
                    masked, regions, CGSize(width: width, height: height),
                    "seed \(seed) \(depth) case \(index) \(width)x\(height) \(regions.map(\.style))"
                ))
        }
        let outputs = try await Self.export(photos)
        for (pair, item) in zip(stride(from: 0, to: outputs.count, by: 2), cases) {
            let images = try [outputs[pair], outputs[pair + 1]].map { try ImageFixtures.image($0) }
            try #require(images[0].width == images[1].width && images[0].height == images[1].height)
            let highPrecision = depth == .sixteen || depth == .float
            if highPrecision {
                for image in images {
                    try #require(image.bitsPerComponent == 16 && image.bitsPerPixel == 64)
                    try #require(image.bitmapInfo.contains(.floatComponents) == (depth == .float))
                    try #require([CGImageAlphaInfo.last, .premultipliedLast].contains(image.alphaInfo))
                }
            }
            try #require(images[0].bitmapInfo == images[1].bitmapInfo)
            let bytes = try images.map { try #require($0.dataProvider?.data as Data?) }
            let pixelBytes = images[0].bitsPerPixel / 8
            var compared = 0
            var differing = 0
            for row in 0..<images[0].height {
                for column in 0..<images[0].width
                where Self.isFar(
                    column: column, row: row, output: images[0], edit: item.edit, regions: item.regions,
                    canvas: item.size)
                {
                    let ranges = (0..<2).map { image in
                        let start = row * images[image].bytesPerRow + column * pixelBytes
                        return bytes[image][start..<start + pixelBytes]
                    }
                    compared += 1
                    if ranges[0] != ranges[1],
                        !highPrecision
                            || !Self.neighboringRGB(
                                ranges[0], ranges[1], floats: depth == .float,
                                littleEndian: images[0].bitmapInfo.contains(.byteOrder16Little))
                    {
                        differing += 1
                    }
                }
            }
            #expect(compared > 0, "\(item.label)")
            #expect(differing == 0, "\(item.label): \(differing) of \(compared) far pixels differ")
        }
    }

    @Test func distantSampleComparisonRejectsTwoStepsAndAnyAlphaChange() {
        for floats in [false, true] {
            for littleEndian in [false, true] {
                func pixel(_ red: UInt16, alpha: UInt16 = 0x3c00) -> Data {
                    [red, 0, 0, alpha].map { littleEndian ? $0.littleEndian : $0.bigEndian }
                        .withUnsafeBytes { Data($0) }
                }
                let sample: UInt16 = floats ? Float16(-1).bitPattern : 0x00ff
                let original = pixel(sample)
                #expect(Self.neighboringRGB(original, pixel(sample + 1), floats: floats, littleEndian: littleEndian))
                #expect(!Self.neighboringRGB(original, pixel(sample + 2), floats: floats, littleEndian: littleEndian))
                #expect(
                    !Self.neighboringRGB(
                        original, pixel(sample, alpha: 0x3c01), floats: floats, littleEndian: littleEndian))
            }
        }
    }

    private static func neighboringRGB(_ lhs: Data, _ rhs: Data, floats: Bool, littleEndian: Bool) -> Bool {
        lhs.withUnsafeBytes { (left: UnsafeRawBufferPointer) in
            rhs.withUnsafeBytes { (right: UnsafeRawBufferPointer) in
                for channel in 0..<4 {
                    let offset = channel * MemoryLayout<UInt16>.size
                    let a = left.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                    let b = right.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
                    if a == b { continue }
                    guard channel < 3 else { return false }
                    let x = littleEndian ? UInt16(littleEndian: a) : UInt16(bigEndian: a)
                    let y = littleEndian ? UInt16(littleEndian: b) : UInt16(bigEndian: b)
                    if floats {
                        let first = Float16(bitPattern: x)
                        let second = Float16(bitPattern: y)
                        guard first.isFinite, second.isFinite,
                            first == second || first.nextUp == second || first.nextDown == second
                        else { return false }
                    } else if abs(Int(x) - Int(y)) > 1 {
                        return false
                    }
                }
                return true
            }
        }
    }

    @Test func hdrPhotosDifferingOnlyUnderSolidMasksSaveIdenticalSDR() async throws {
        let seed: UInt64 = 10_105
        var random = SeededRandom(seed: seed)
        let folder = try AudioSignals.temporaryFolder()
        var photos: [PhotoEditInput] = []
        var labels: [String] = []
        for index in 0..<4 {
            let width = Int.random(in: 48...128, using: &random)
            let height = Int.random(in: 48...128, using: &random)
            let coveredColumns = Int.random(in: width / 4...width * 3 / 4, using: &random)
            var edit = ImageEdit()
            edit.overlays = [
                EditOverlay(
                    mark: .redaction(
                        rect: EditCrop(width: Double(coveredColumns) / Double(width)), style: .solid))
            ]
            // One variant alone peaks under the mask.
            let outside = (0..<width * height * 3).map { _ in UInt16.random(in: 8_000...45_000, using: &random) }
            for variant in 0..<2 {
                var levels = outside
                for row in 0..<height {
                    for column in 0..<coveredColumns {
                        for channel in 0..<3 {
                            levels[(row * width + column) * 3 + channel] =
                                variant == 0 ? UInt16.max : UInt16.random(in: 0...45_000, using: &random)
                        }
                    }
                }
                let url = try Self.writePQ(
                    levels, width: width, height: height, to: folder.appending(path: "\(index)\(variant).tiff"))
                var stamped = edit
                stamped.sourceStamp = try MediaSourceStamp(url: url)
                photos.append(PhotoEditInput(url: url, edit: stamped))
            }
            labels.append("seed \(seed) case \(index) \(width)x\(height) covering \(coveredColumns) columns")
        }
        let outputs = try await Self.export(photos)
        for (pair, label) in zip(stride(from: 0, to: outputs.count, by: 2), labels) {
            #expect(try ImageSDR.classification(outputs[pair]) == .sdr, "\(label)")
            #expect(try Data(contentsOf: outputs[pair]) == Data(contentsOf: outputs[pair + 1]), "\(label)")
        }
    }

    // MARK: Video frames

    @Test func videoFramesIgnoreEverythingUnderSolidMasks() throws {
        let seed: UInt64 = 10_103
        var random = SeededRandom(seed: seed)
        let formats: [(OSType, String)] = [
            (kCVPixelFormatType_32BGRA, "BGRA"), (kCVPixelFormatType_422YpCbCr8, "4:2:2"),
            (kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, "4:2:0"),
        ]
        var comparisons: [(FrameProcessor, [CVPixelBuffer], [EditOverlay], Comment)] = []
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
            var frames: [CVPixelBuffer] = []
            for _ in 0..<2 {
                frames.append(try Self.frame(format: format, width: width, height: height, samples: samples))
                samples = Self.reshuffled(
                    samples, format: format, width: width, height: height, covered: covered, using: &random)
            }
            // Compare frames with equally warm shaders.
            _ = try CGImage.make(from: processor.process(frames[0], overlays: imageEdit.overlays))
            comparisons.append((processor, frames, imageEdit.overlays, label))
        }
        for (processor, frames, overlays, label) in comparisons {
            let outputs = try frames.map { frame in
                try PixelBuffer(cgImage: CGImage.make(from: processor.process(frame, overlays: overlays))).rgba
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

    /// Changes solid-covered pixels and shuffles mosaic blocks.
    static func altered(
        _ levels: [UInt8], width: Int, height: Int, regions: [Region], using random: inout SeededRandom
    ) -> [UInt8] {
        var altered = levels
        let block = max(1, Double(min(width, height)) * EditOverlay.mosaicBlockFraction)
        var groups: [[Int]: [Int]] = [:]
        for row in 0..<height {
            for column in 0..<width {
                let inside = regions.filter { $0.columns.contains(column) && $0.rows.contains(row) }
                let pixel = row * width + column
                if inside.contains(where: { $0.style == .solid }) {
                    for channel in 0..<3 { altered[pixel * 3 + channel] = UInt8.random(in: 0...255, using: &random) }
                    continue
                }
                guard !inside.isEmpty, inside.allSatisfy({ $0.style == .mosaic }) else { continue }
                // Blocks count from each region's bottom-left corner.
                let key = inside.flatMap { region -> [Int] in
                    let across = Double(column - region.columns.lowerBound) + 0.5
                    let up = Double(region.rows.upperBound - 1 - row) + 0.5
                    return [
                        Int(floor(across / block)), Int(floor(up / block)), region.columns.lowerBound,
                        region.rows.upperBound,
                    ]
                }
                groups[key, default: []].append(pixel)
            }
        }
        for pixels in groups.values {
            for (target, source) in zip(pixels, pixels.shuffled(using: &random)) {
                for channel in 0..<3 { altered[target * 3 + channel] = levels[source * 3 + channel] }
            }
        }
        return altered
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

    static func write(_ levels: [UInt8], width: Int, height: Int, depth: Depth, to url: URL) throws -> URL {
        let space: CGColorSpace
        let bits: Int
        var info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        switch depth {
        case .eight:
            space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            bits = 8
        case .sixteen:
            space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
            bits = 16
            info.formUnion(.byteOrder16Little)
        case .float:
            space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
            bits = 32
            info.formUnion([.floatComponents, .byteOrder32Little])
        case .gray:
            space = try #require(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))
            bits = 8
            info = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue)
        }
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: bits, bytesPerRow: 0, space: space,
                bitmapInfo: info.rawValue))
        let base = try #require(context.data)
        for row in 0..<height {
            for column in 0..<width {
                let pixel = row * width + column
                let channels =
                    depth == .gray
                    ? [Double(levels[pixel * 3]) / 255] : (0..<3).map { Double(levels[pixel * 3 + $0]) / 255 } + [1]
                let offset = row * context.bytesPerRow + column * (depth == .gray ? 1 : bits / 2)
                for (channel, value) in channels.enumerated() {
                    // Low bits follow the level when shuffled.
                    let detail = channel == 3 ? 0 : Int(levels[pixel * 3 + channel]) &* 37 % 256
                    switch depth {
                    case .eight, .gray:
                        base.storeBytes(of: UInt8(value * 255), toByteOffset: offset + channel, as: UInt8.self)
                    case .sixteen:
                        let level = channel == 3 ? 65_535 : UInt16(value * 255) << 8 | UInt16(detail)
                        base.storeBytes(of: level, toByteOffset: offset + channel * 2, as: UInt16.self)
                    case .float:
                        let level = channel == 3 ? 1 : Float(value * value) + Float(detail) * 1e-6
                        base.storeBytes(of: level, toByteOffset: offset + channel * 4, as: Float.self)
                    }
                }
            }
        }
        let image = try #require(context.makeImage())
        return try ImageFixtures.write([image], as: depth.type, to: url)
    }

    /// 16-bit RGB in the PQ transfer function.
    static func writePQ(_ levels: [UInt16], width: Int, height: Int, to url: URL) throws -> URL {
        let space = try #require(CGColorSpace(name: CGColorSpace.itur_2100_PQ))
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 16, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue))
        let base = try #require(context.data)
        for row in 0..<height {
            for column in 0..<width {
                for channel in 0..<3 {
                    base.storeBytes(
                        of: levels[(row * width + column) * 3 + channel],
                        toByteOffset: row * context.bytesPerRow + column * 8 + channel * 2, as: UInt16.self)
                }
            }
        }
        return try ImageFixtures.write([try #require(context.makeImage())], as: .tiff, to: url)
    }

    static func export(_ photos: [PhotoEditInput]) async throws -> [URL] {
        var settings = Settings()
        settings.outputMode = .newFile
        let engine = try ImageFixtures.engine()
        let result = await engine.run(MediaEditing.photos(photos, settings: settings), settings: settings) { _ in }
        return try result.outcomes.map { outcome in
            guard case .succeeded(let outputs, _) = outcome, let url = outputs.first else {
                Issue.record("expected an edited photo, got \(outcome)")
                throw CocoaError(.fileNoSuchFile)
            }
            return url
        }
    }

    static func pixels(_ url: URL) throws -> Data { try pixels(ImageFixtures.image(url)) }

    static func pixels(_ image: CGImage) throws -> Data { try #require(image.dataProvider?.data as Data?) }

    /// Beyond every mask's resampling reach.
    static func isFar(
        column: Int, row: Int, output: CGImage, edit: ImageEdit, regions: [Region], canvas: CGSize
    ) -> Bool {
        let margin = 6.0
        let point = edit.geometry.canvasPoint(
            CGPoint(
                x: (Double(column) + 0.5) / Double(output.width), y: (Double(row) + 0.5) / Double(output.height)),
            canvas: canvas)
        let x = point.x * canvas.width
        let y = point.y * canvas.height
        guard x >= margin, y >= margin, x <= canvas.width - margin, y <= canvas.height - margin else { return false }
        return regions.allSatisfy { region in
            x < Double(region.columns.lowerBound) - margin || x > Double(region.columns.upperBound) + margin
                || y < Double(region.rows.lowerBound) - margin || y > Double(region.rows.upperBound) + margin
        }
    }
}
