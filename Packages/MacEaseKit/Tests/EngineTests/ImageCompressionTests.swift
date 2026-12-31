import CoreGraphics
import Formats
import Foundation
import ImageIO
import MenuCatalog
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import Engine

private typealias Fixture = ImageFixtures

/// SPEC 8.10 lower bound.
private let acceptedShare = 0.92

private func compression(_ goal: CompressionGoal, downscale: Bool = true) -> ImageOperation {
    .compress(
        ImageCompression(goal: goal, allowsDownscale: downscale, allowsFrameRateReduction: true, stripsGPS: false))
}

private func expectTargetHit(for format: ImageFormat, minimumShare: Double = acceptedShare) async throws {
    let folder = try TestVolume.makeFolder()
    let source = try Fixture.write(
        [try Fixture.photo(width: 800, height: 600)], as: .png, to: folder.appending(path: "source.png"))
    let input = try Fixture.output(of: try await Fixture.run(.imageConvert, preset: format.rawValue, inputs: [source]))
    let target = try Fixture.fileSize(input) / 2

    let outcome = try await Fixture.run(.imageCompress, compression(.bytes(target)), inputs: [input])

    let output = try Fixture.output(of: outcome)
    #expect(output.pathExtension == input.pathExtension)
    let size = try Fixture.fileSize(output)
    #expect(size <= target, "\(format) \(size) > \(target)")
    #expect(Double(size) >= Double(target) * minimumShare, "\(format) \(size) under share of \(target)")
    #expect(try Fixture.image(output).width == 800)
}

@Suite(TestTemporaryFolders(), .serialized) struct ImageCompressionTests {
    @Test(arguments: [false, true])
    func jpegPreviewReusesOnlyTheMatchingSearch(downscale: Bool) async throws {
        let folder = try TestVolume.makeFolder()
        let input = try Fixture.write(
            [try Fixture.photo(width: 1024, height: 768)], as: .jpeg, to: folder.appending(path: "photo.jpg"),
            frameProperties: [
                kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.0, kCGImagePropertyGPSLatitudeRef: "N"]
            ], quality: 0.95)
        let original = try Data(contentsOf: input)
        let target = downscale ? 3_200 : Int64(original.count / 2)
        let options = ImageCompression(
            goal: .bytes(target), allowsDownscale: downscale, allowsFrameRateReduction: false, stripsGPS: true)
        let settings = Settings()
        let staging = StagingArea(supportDirectory: folder)
        let preview = try await CompressionPreview.render(
            input, options: .image(.compress(options)), settings: settings, staging: staging)
        let hint = try #require(preview?.imageHint)
        let displayed = try #require(preview?.frames.first?.output)
        #expect((displayed.width < 1024) == downscale)
        #expect(try Fixture.properties(input)[kCGImagePropertyGPSDictionary] != nil)
        let reopened = try await CompressionPreview.render(
            input, options: .image(.compress(options)), settings: settings, staging: staging, imageHint: hint)
        let refreshed = try #require(reopened?.imageHint)
        #expect(reopened?.outputBytes == preview?.outputBytes)
        #expect(reopened?.frames.first?.output.width == displayed.width)

        func encode(_ hint: CompressionPreview.ImageHint?, with settings: Settings) async throws -> (Data, Int) {
            let request = OperationRequest(op: .imageCompress, options: .image(.compress(options)), inputs: [input])
            let batch = OperationPlanner.batch(
                for: request, settings: settings, imagePreviews: hint.map { [input: $0] } ?? [:])
            let work = try #require(batch.items.first)
            let encodes = Mutex(0)
            let context = ItemContext(
                settings: settings, staging: staging,
                phase: { phase in if phase == .encoding { encodes.withLock { $0 += 1 } } },
                progress: { _ in })
            defer { context.removeStaging() }
            guard case .replace(_, let output) = try await work.body(context) else {
                throw EngineError.encodeFailed("missing JPEG")
            }
            let encoded = try Data(contentsOf: output.url)
            #expect(encoded.count <= target)
            #expect(try Fixture.properties(output.url)[kCGImagePropertyGPSDictionary] == nil)
            #expect(context.warnings.contains(.imageDimensionsReduced) == downscale)
            #expect(context.details.image?.outputWidth == displayed.width)
            #expect(context.details.image?.outputHeight == displayed.height)
            return (encoded, encodes.withLock { $0 })
        }

        let (expected, probes) = try await encode(nil, with: settings)
        let (replayed, count) = try await encode(refreshed, with: settings)
        #expect(probes > 1)
        #expect(count == 1)
        #expect(replayed == expected)
        #expect(preview?.outputBytes == Int64(replayed.count))
        #expect(try Data(contentsOf: input) == original)
        if downscale { return }

        var changed = settings
        changed.image.customBackground = .black
        let (_, changedCount) = try await encode(hint, with: changed)
        #expect(changedCount == probes)
        let mismatched = CompressionPreview.ImageHint(
            url: input, stamp: hint.stamp, compression: options, settings: settings.image,
            outputMode: settings.outputMode, quality: hint.quality, bytes: hint.bytes - 1)
        let (recovered, retried) = try await encode(mismatched, with: settings)
        #expect(recovered == expected)
        #expect(retried == probes + 1)
        try original.write(to: input, options: .atomic)
        let (_, replacedCount) = try await encode(hint, with: settings)
        #expect(replacedCount == probes)
    }

    @Test func generatedJPEGTargetsBoundTheWrittenFileOrReportTheMinimum() async throws {
        let seed: UInt64 = 7004
        var random = SeededRandom(seed: seed)
        let root = try TestVolume.makeFolder()
        for index in 0..<6 {
            let label: Comment = "seed \(seed) case \(index)"
            let width = Int.random(in: 64...160, using: &random)
            let source = try Fixture.write(
                [try Fixture.photo(width: width, height: 96)], as: .jpeg, to: root.appending(path: "\(index).jpg"))
            let original = try Data(contentsOf: source)
            let target = index.isMultiple(of: 2) ? 256 : Int64(original.count / 2)
            let result = try await Fixture.run(
                .imageCompress, compression(.bytes(target), downscale: false), inputs: [source], outputMode: .newFile)
            switch try #require(result.outcomes.first, label) {
            case .succeeded(let outputs, _):
                let output = try #require(outputs.first, label)
                #expect(try Fixture.fileSize(output) <= target, label)
                #expect(try Fixture.image(output).width == width, label)
            case .failed(.targetUnreachable(let minimum)): #expect(minimum > target, label)
            default: Issue.record("seed \(seed) case \(index): \(result.outcomes)")
            }
            #expect(try Data(contentsOf: source) == original, label)
        }
    }

    @Test(arguments: [ImageFormat.jpeg, .webp, .jxl])
    func qualityFormatsLandJustUnderTheTarget(format: ImageFormat) async throws {
        try await expectTargetHit(for: format)
    }

    /// libaom exposes only 64 quantizer steps.
    @Test func avifStaysUnderTheTarget() async throws {
        try await expectTargetHit(for: .avif, minimumShare: 0)
    }

    @Test func avifNearMinimumSkipsRepeatedIntegerProbes() async throws {
        let folder = try TestVolume.makeFolder()
        let url = folder.appending(path: "photo.avif")
        let original = try PixelBuffer(cgImage: Fixture.photo(width: 320, height: 240))
        try AVIFEncoder.encode(original, quality: 95).write(to: url)
        let document = try await ImageDocument.load(url)
        let pixels = try PixelBuffer(cgImage: document.first)
        let minimum = try AVIFEncoder.encode(pixels, quality: 1)
        let target = Int64(minimum.count)
        let options = ImageCompression(
            goal: .bytes(target), allowsDownscale: false, allowsFrameRateReduction: false, stripsGPS: false)
        let encodes = Mutex(0)
        let context = ItemContext(
            settings: Settings(), staging: StagingArea(supportDirectory: folder),
            phase: { if $0 == .encoding { encodes.withLock { $0 += 1 } } }, progress: { _ in })
        defer { context.removeStaging() }
        guard case .replace(_, let output) = try await ImageCompressor.compress(document, options, context: context)
        else { Issue.record("Expected an AVIF within the byte budget"); return }
        #expect(try Fixture.fileSize(output.url) <= target)
        // Adjacent levels may share a quantizer.
        let secondFits = try AVIFEncoder.encode(pixels, quality: 2).count <= target
        #expect(encodes.withLock { $0 } <= (secondFits ? 5 : 4))
    }

    /// ImageIO quantizes HEIC quality into coarse steps.
    @Test(.enabled(if: ImageFixtures.canEncodeHEIC)) func heicStaysUnderTheTarget() async throws {
        try await expectTargetHit(for: .heic, minimumShare: 0)
    }

    @Test(arguments: [false, true])
    func pngQuantizesUnderTheTarget(translucent: Bool) async throws {
        let folder = try TestVolume.makeFolder()
        let original = try PixelBuffer(cgImage: Fixture.photo(width: 400, height: 300))
        var rgba = original.rgba
        if translucent {
            for y in 0..<original.height {
                for x in 0..<original.width { rgba[(y * original.width + x) * 4 + 3] = UInt8(x * 255 / 399) }
            }
        }
        let profile = try #require(CGColorSpace(name: translucent ? CGColorSpace.displayP3 : CGColorSpace.sRGB))
        let image = try PixelBuffer(width: 400, height: 300, rgba: rgba, colorSpace: profile).makeCGImage()
        let input = try Fixture.write([image], as: .png, to: folder.appending(path: "shot.png"))
        let saved = try Data(contentsOf: input)
        let target = Int64(saved.count / 2)
        let outcome = try await Fixture.run(
            .imageCompress, compression(.bytes(target)), inputs: [input], outputMode: .newFile)
        let output = try Fixture.output(of: outcome)
        let decoded = try Fixture.image(output)
        #expect(try Fixture.fileSize(output) <= target)
        #expect(try Data(contentsOf: input) == saved)
        #expect(decoded.width > 0 && decoded.width <= 400)
        #expect(decoded.height > 0 && decoded.height <= 300)
        let decodedProfile = decoded.colorSpace?.baseColorSpace ?? decoded.colorSpace
        #expect((decodedProfile?.copyICCData() as Data?) == (image.colorSpace?.copyICCData() as Data?))
        let details = try #require(outcome.details.first?.image)
        #expect(details.originalWidth == 400 && details.outputWidth == decoded.width)
        #expect(details.originalHeight == 300 && details.outputHeight == decoded.height)
        #expect(details.reducedDimensions == (decoded.width < 400 || decoded.height < 300))
        let outputBytes = try Data(contentsOf: output)
        let colorTypeOffset = 25
        let paletteOutput = outputBytes[colorTypeOffset] == 3
        #expect(details.quantized == paletteOutput)
        if translucent { #expect(!paletteOutput) }
        #expect(details.paletteColors == (paletteOutput ? 256 : nil))
        guard case .succeeded(_, let warnings) = try #require(outcome.outcomes.first) else {
            Issue.record("Expected PNG success")
            return
        }
        #expect(warnings.contains(.imagePaletteReduced(colors: 256)) == paletteOutput)
        #expect(warnings.contains(.imageDimensionsReduced) == details.reducedDimensions)
        let referenceContext = try #require(
            CGContext(
                data: nil, width: decoded.width, height: decoded.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: profile, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        referenceContext.interpolationQuality = .high
        referenceContext.draw(image, in: CGRect(x: 0, y: 0, width: decoded.width, height: decoded.height))
        let reference = try PixelBuffer(cgImage: #require(referenceContext.makeImage()))
        let actual = try PixelBuffer(cgImage: decoded)
        var colorError = 0.0
        var alphaError = 0.0
        for pixel in 0..<actual.pixelCount {
            let base = pixel * 4
            let sourceAlpha = Double(reference.rgba[base + 3]) / 255
            let outputAlpha = Double(actual.rgba[base + 3]) / 255
            alphaError += abs(sourceAlpha - outputAlpha)
            for channel in 0..<3 {
                let source = Double(reference.rgba[base + channel]) / 255 * sourceAlpha + 1 - sourceAlpha
                let coded = Double(actual.rgba[base + channel]) / 255 * outputAlpha + 1 - outputAlpha
                colorError += abs(source - coded)
            }
        }
        #expect(colorError / Double(actual.pixelCount * 3) <= 0.05)
        #expect(alphaError / Double(actual.pixelCount) <= 0.02)
    }

    @Test func unsuitablePaletteFallsBackToExactRGBAWithItsProfile() throws {
        let width = 600
        let height = 400
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        var seed: UInt64 = 42
        for y in 0..<height {
            for x in 0..<width {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let base = (y * width + x) * 4
                let noise = Int(seed >> 60)
                rgba[base] = UInt8(clamping: x * 220 / width + noise)
                rgba[base + 1] = UInt8(clamping: y * 220 / height + noise)
                rgba[base + 2] = UInt8(clamping: (x + y) * 200 / (width + height) + noise * 2)
                rgba[base + 3] = UInt8(x * 255 / width)
            }
        }
        let profile = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let original = PixelBuffer(width: width, height: height, rgba: rgba, colorSpace: profile)
        let image = try original.makeCGImage()
        var options = EncodeOptions(quality: ImageEncoder.maximumQuality)
        options.dithering = .none
        let candidate = try ImageEncoder.balancedPNG(
            [ImageFrame(image: image, duration: 0)], colors: 256, options: options, retaining: [])
        #expect(!candidate.usesPalette && !candidate.reducedColors)
        #expect(candidate.encoded[25] == 6)
        let source = try #require(CGImageSourceCreateWithData(candidate.encoded as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == width && decoded.height == height)
        #expect(try PixelBuffer(cgImage: decoded).rgba == original.rgba)
        #expect((decoded.colorSpace?.copyICCData() as Data?) == (profile.copyICCData() as Data?))
    }

    @Test func pngTargetFailuresKeepPixelsAndNeverLowerResolutionWithoutPermission() async throws {
        let folder = try TestVolume.makeFolder()
        let input = try Fixture.write(
            [try Fixture.photo(width: 160, height: 120)], as: .png, to: folder.appending(path: "original.png"))
        let original = try Data(contentsOf: input)
        let roomy = try await Fixture.run(
            .imageCompress, compression(.bytes(10_000_000), downscale: false), inputs: [input])
        #expect(roomy.outcomes == [.skipped(.alreadyDone)])
        #expect(try Data(contentsOf: input) == original)
        let failure = try await Fixture.run(.imageCompress, compression(.bytes(1), downscale: false), inputs: [input])
        #expect(failure.outcomes == [.failed(.pngTargetNotReached)])
        #expect(failure.record == nil)
        let contents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        #expect(contents.map(\.lastPathComponent) == [input.lastPathComponent])
        #expect(try Data(contentsOf: input) == original)
        #expect(try Fixture.image(input).width == 160)
        #expect(try Fixture.image(input).height == 120)
    }

    @Test(arguments: [false, true])
    func paletteCandidatesKeepPriorityPixelsProfileAndMetadata(fewColors: Bool) async throws {
        let width = fewColors ? 2 : 192
        let height = fewColors ? 2 : 128
        let image = try Fixture.photo(width: width, height: height)
        let metadata = CGImageMetadataCreateMutable()
        #expect(
            CGImageMetadataSetValueMatchingImageProperty(
                metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifUserComment,
                "Concurrent palette metadata" as CFString))
        var options = EncodeOptions(quality: ImageEncoder.maximumQuality)
        options.metadata = metadata
        options.pngColors = 256
        options.maximumPNGBytes = 1_000_000
        let frames = [ImageFrame(image: image, duration: 0)]
        let sequential = try ImageEncoder.encode(frames, as: .png, options: options)
        let prepared = try #require(try ImageEncoder.preparePNGTargetPixels(frames, options: options, retaining: []))
        let candidate = try #require(
            await ImageEncoder.quantizedCandidates(
                frames, colors: [256, 128, 64], under: 1_000_000, options: options, preparedPixels: prepared))
        #expect(candidate.colors == 256)
        #expect(candidate.reducedColors == !fewColors)
        #expect(candidate.encoded.count <= 1_000_000)
        let decoder = try #require(CGImageSourceCreateWithData(candidate.encoded as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
        let reference = try #require(CGImageSourceCreateWithData(sequential as CFData, nil))
        let expected = try #require(CGImageSourceCreateImageAtIndex(reference, 0, nil))
        #expect(decoded.width == width && decoded.height == height)
        #expect(try PixelBuffer(cgImage: decoded).rgba == PixelBuffer(cgImage: expected).rgba)
        #expect((decoded.colorSpace?.copyICCData() as Data?) == (expected.colorSpace?.copyICCData() as Data?))
        let sourceProfile = image.colorSpace?.baseColorSpace ?? image.colorSpace
        let decodedProfile = decoded.colorSpace?.baseColorSpace ?? decoded.colorSpace
        #expect((decodedProfile?.copyICCData() as Data?) == (sourceProfile?.copyICCData() as Data?))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(decoder, 0, nil) as? [CFString: Any])
        let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifUserComment] as? String == "Concurrent palette metadata")
    }

    @Test func cancellationStopsConcurrentPaletteCandidates() async throws {
        let image = try Fixture.photo(width: 1024, height: 768)
        let encoding = Task {
            try await ImageEncoder.quantizedCandidates(
                [ImageFrame(image: image, duration: 0)], colors: [256, 128, 64], under: 1_000_000,
                options: EncodeOptions(quality: ImageEncoder.maximumQuality))
        }
        try await Task.sleep(for: .milliseconds(20))
        encoding.cancel()
        do {
            _ = try await encoding.value
            Issue.record("Cancelled palette encoding completed")
        } catch is CancellationError {}
    }

    @Test func pngTargetDownscaleRunsOnlyWhenAllowed() async throws {
        let folder = try TestVolume.makeFolder()
        let input = try Fixture.write(
            [try Fixture.photo(width: 160, height: 120)], as: .png, to: folder.appending(path: "permission.png"))
        let original = try Data(contentsOf: input)
        let target: Int64 = 1_500
        let blocked = try await Fixture.run(
            .imageCompress, compression(.bytes(target), downscale: false), inputs: [input], outputMode: .newFile)
        #expect(blocked.outcomes == [.failed(.pngTargetNotReached)])
        #expect(try Data(contentsOf: input) == original)
        let allowed = try await Fixture.run(
            .imageCompress, compression(.bytes(target), downscale: true), inputs: [input], outputMode: .newFile)
        let output = try Fixture.output(of: allowed)
        let decoded = try Fixture.image(output)
        #expect(try Fixture.fileSize(output) <= target)
        #expect(decoded.width < 160 && decoded.height < 120)
        #expect(allowed.details.first?.image?.reducedDimensions == true)
        #expect(try Data(contentsOf: input) == original)
    }

    @Test func optimizedPNGConversionKeepsPixelsAndProfileAndDropsTags() async throws {
        let folder = try TestVolume.makeFolder()
        let fields: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Source PNG comment"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.0, kCGImagePropertyGPSLatitudeRef: "N"],
        ]
        let input = try Fixture.write(
            [try Fixture.photo(width: 97, height: 63)], as: .tiff,
            to: folder.appending(path: "tagged.tiff"), frameProperties: fields)
        let original = try Fixture.image(input)
        let before = try Fixture.properties(input)
        let comment = (before[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment]
        #expect(comment as? String == "Source PNG comment")
        let location = try #require(before[kCGImagePropertyGPSDictionary] as? [CFString: Any])
        #expect(location[kCGImagePropertyGPSLatitude] as? Double == 35.0)
        let originalPixels = try PixelBuffer(cgImage: original)
        let outcome = try await Fixture.run(.imageConvert, preset: "png", inputs: [input])
        let output = try Fixture.output(of: outcome)
        let decoded = try Fixture.image(output)
        #expect(try PixelBuffer(cgImage: decoded).rgba == originalPixels.rgba)
        #expect((decoded.colorSpace?.copyICCData() as Data?) == (original.colorSpace?.copyICCData() as Data?))
        let properties = try Fixture.properties(output)
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect(outcome.details.first?.image?.quantized == false)
    }

    @Test func optimizedPNGConversionKeepsGrayscaleICCProfile() async throws {
        let folder = try TestVolume.makeFolder()
        let profile = try #require(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))
        let provider = try #require(CGDataProvider(data: Data([32, 192]) as CFData))
        let gray = try #require(
            CGImage(
                width: 2, height: 1, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: 2,
                space: profile, bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent))
        let input = try Fixture.write([gray], as: .tiff, to: folder.appending(path: "gray.tiff"))
        let original = try Fixture.image(input)
        let expectedPixels = try (0..<2).map { try Fixture.pixel(original, x: $0, y: 0) }
        let outcome = try await Fixture.run(.imageConvert, preset: "png", inputs: [input])
        let decoded = try Fixture.image(try Fixture.output(of: outcome))
        #expect(decoded.colorSpace?.model == .monochrome)
        #expect((decoded.colorSpace?.copyICCData() as Data?) == (original.colorSpace?.copyICCData() as Data?))
        #expect(decoded.bitsPerComponent == original.bitsPerComponent)
        for x in 0..<2 {
            let actual = try Fixture.pixel(decoded, x: x, y: 0)
            #expect(actual == expectedPixels[x])
        }
    }

    @Test func animatedGIFsShrinkUnderTheTarget() async throws {
        let folder = try TestVolume.makeFolder()
        let frames = try (0..<6).map { try Fixture.photo(width: 160, height: 120, seed: $0) }
        let delay: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]]
        let input = try Fixture.write(frames, as: .gif, to: folder.appending(path: "clip.gif"), frameProperties: delay)
        let target = try Fixture.fileSize(input) / 2
        let outcome = try await Fixture.run(.imageCompress, compression(.bytes(target)), inputs: [input])
        let output = try Fixture.output(of: outcome)
        #expect(try Fixture.fileSize(output) <= target)
        #expect(CGImageSourceGetCount(try Fixture.source(output)) > 1)
    }

    @Test func instagramCropsToItsAspectAndWritesJPEG() async throws {
        let folder = try TestVolume.makeFolder()
        let input = try Fixture.write(
            [try Fixture.photo(width: 1000, height: 1500)], as: .png, to: folder.appending(path: "tall.png"))
        let outcome = try await Fixture.run(.imageCompress, preset: "instagram", inputs: [input])
        let output = try Fixture.output(of: outcome)
        #expect(output.lastPathComponent == "tall.jpg")
        let image = try Fixture.image(output)
        #expect(image.width == 1000 && image.height == 1250)
        #expect(!FileManager.default.fileExists(atPath: input.path))
    }

    @Test func webPresetConvertsAndLimitsTheLongEdge() async throws {
        let folder = try TestVolume.makeFolder()
        let input = try Fixture.write(
            [try Fixture.photo(width: 2400, height: 1200)], as: .jpeg, to: folder.appending(path: "wide.jpg"))
        let outcome = try await Fixture.run(.imageCompress, preset: "web", inputs: [input])
        let output = try Fixture.output(of: outcome)
        #expect(output.pathExtension == "webp")
        #expect(try Fixture.image(output).width == 1920)
    }

    @Test func qualityPresetsShrinkAndKeepTheFormat() async throws {
        let folder = try TestVolume.makeFolder()
        let jpeg = try Fixture.write(
            [try Fixture.photo()], as: .jpeg, to: folder.appending(path: "q.jpg"),
            frameProperties: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Quality preset"]],
            quality: 0.98)
        let before = try Fixture.fileSize(jpeg)
        let low = try await Fixture.run(.imageCompress, preset: "quality-low", inputs: [jpeg])
        let output = try Fixture.output(of: low)
        #expect(output == jpeg)
        #expect(try Fixture.fileSize(output) < before)
        let exif = try Fixture.properties(output)[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
        #expect(Fixture.warnings(of: low).isEmpty)
        let again = try await Fixture.run(.imageCompress, preset: "quality-high", inputs: [output])
        #expect(again.outcomes == [.skipped(.outputNotSmaller)])

        let png = try Fixture.write([try Fixture.photo()], as: .png, to: folder.appending(path: "q.png"))
        let pngBefore = try Fixture.fileSize(png)
        let quantized = try await Fixture.run(.imageCompress, preset: "quality-medium", inputs: [png])
        #expect(try Fixture.fileSize(try Fixture.output(of: quantized)) < pngBefore / 2)
    }

    @Test func unreachableTargetsFailWithTheSmallestSizeAndKeepTheOriginal() async throws {
        let folder = try TestVolume.makeFolder()
        let input = try Fixture.write([try Fixture.photo()], as: .jpeg, to: folder.appending(path: "big.jpg"))
        let original = try Data(contentsOf: input)
        let outcome = try await Fixture.run(.imageCompress, compression(.bytes(500), downscale: false), inputs: [input])
        guard case .failed(.targetUnreachable(let smallest)) = try #require(outcome.outcomes.first) else {
            Issue.record("expected targetUnreachable, got \(outcome.outcomes)")
            return
        }
        #expect(smallest > 500)
        #expect(try Data(contentsOf: input) == original)

        let roomy = try await Fixture.run(.imageCompress, compression(.bytes(100_000_000)), inputs: [input])
        #expect(roomy.outcomes == [.skipped(.alreadyDone)])
    }

    @Test func platformPresetsRemoveTagsWithoutRecompressingSmallJPEGs() async throws {
        let folder = try TestVolume.makeFolder()
        let fields: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.0, kCGImagePropertyGPSLatitudeRef: "N"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifLensModel: "Trip Lens"],
        ]
        let input = try Fixture.write(
            [try Fixture.photo(width: 1200, height: 900)], as: .jpeg, to: folder.appending(path: "trip.jpg"),
            frameProperties: fields, quality: 0.9)
        let pixels = try Fixture.rawBytes(input)
        let outcome = try await Fixture.run(.imageCompress, preset: "discord", inputs: [input])
        let output = try Fixture.output(of: outcome)
        let properties = try Fixture.properties(output)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect((properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] == nil)
        #expect(try Fixture.rawBytes(output) == pixels)

        let again = try await Fixture.run(.imageCompress, preset: "discord", inputs: [output])
        #expect(again.outcomes == [.skipped(.alreadyDone)])
    }

    @Test func platformPresetsSkipSmallTaggedAppleGainMapJPEGs() async throws {
        let folder = try TestVolume.makeFolder()
        let input = folder.appending(path: "hdr.jpg")
        try ImageGainMapIntegrationTests.fixture(input, variant: .apple, heic: false)
        let exif = try Fixture.properties(input)[kCGImagePropertyExifDictionary] as? [CFString: Any]
        try #require(exif?[kCGImagePropertyExifLensModel] as? String == "Test Lens")
        let original = try Data(contentsOf: input)
        let outcome = try await Fixture.run(.imageCompress, preset: "discord", inputs: [input])
        #expect(outcome.outcomes == [.skipped(.alreadyDone)])
        #expect(try Data(contentsOf: input) == original)
    }

    @Test func platformPresetsRemoveNativePNGTextWithoutChangingPixels() async throws {
        let folder = try TestVolume.makeFolder()
        for key in [kCGImagePropertyPNGTitle, kCGImagePropertyPNGAuthor, kCGImagePropertyPNGCopyright] {
            let input = try Fixture.write(
                [try Fixture.photo(width: 97, height: 63)], as: .png, to: folder.appending(path: "\(key).png"),
                frameProperties: [kCGImagePropertyPNGDictionary: [key: "Private"]])
            let before = try Fixture.properties(input)[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            try #require(before?[key] as? String == "Private")
            let pixels = try Fixture.rawBytes(input)
            let outcome = try await Fixture.run(.imageCompress, preset: "discord", inputs: [input])
            let output = try Fixture.output(of: outcome)
            let after = try Fixture.properties(output)[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            #expect(after?[key] == nil)
            #expect(try Fixture.rawBytes(output) == pixels)
            let again = try await Fixture.run(.imageCompress, preset: "discord", inputs: [output])
            #expect(again.outcomes == [.skipped(.alreadyDone)])
        }
    }

    @Test func instagramCropsSmallPortraitJPEGs() async throws {
        let folder = try TestVolume.makeFolder()
        let input = try Fixture.write(
            [try Fixture.photo(width: 1080, height: 1920)], as: .jpeg, to: folder.appending(path: "story.jpg"))
        let outcome = try await Fixture.run(.imageCompress, preset: "instagram", inputs: [input])
        let image = try Fixture.image(try Fixture.output(of: outcome))
        #expect(image.width == 1080 && image.height == 1350)
    }
}
