import Formats
import Foundation
import MenuCatalog
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct U2SettingsPlannerTests {
    @Test func gifDitheringDoesNotChangePNGCompression() async throws {
        let folder = try TestVolume.makeFolder()
        let input = try ImageFixtures.write(
            [try ImageFixtures.photo(width: 320, height: 240)], as: .png,
            to: folder.appending(path: "source.png"))
        let original = try Data(contentsOf: input)
        var pngPixels: [[UInt8]] = []
        var gifPixels: [[UInt8]] = []
        for dithering in [Dithering.none, .floydSteinberg] {
            var settings = Settings()
            settings.image.gifDithering = dithering
            let compressed = try await ImageFixtures.run(
                .imageCompress, preset: "quality-high", inputs: [input], settings: settings, outputMode: .newFile)
            let png = try ImageFixtures.image(ImageFixtures.output(of: compressed))
            #expect(png.width == 320 && png.height == 240)
            pngPixels.append(try PixelBuffer(cgImage: png).rgba)
            let converted = try await ImageFixtures.run(
                .imageConvert, preset: "gif", inputs: [input], settings: settings, outputMode: .newFile)
            let gif = try ImageFixtures.image(ImageFixtures.output(of: converted))
            gifPixels.append(try PixelBuffer(cgImage: gif).rgba)
        }
        #expect(pngPixels[0] == pngPixels[1])
        #expect(gifPixels[0] != gifPixels[1])
        #expect(try Data(contentsOf: input) == original)
    }

    @Test func metadataSelectionsEncodeInCanonicalOrder() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var first = Settings()
        first.image.strippedMetadata = Set(MetadataField.allCases)
        var second = first
        second.image.strippedMetadata = Set(MetadataField.allCases.reversed())
        let encoded = try encoder.encode(first)
        #expect(encoded == (try encoder.encode(second)))
        let object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let image = try #require(object["image"] as? [String: Any])
        #expect(image["strippedMetadata"] as? [String] == ["comments", "exif", "gps", "iptc", "makerNotes", "xmp"])
        second.image.strippedMetadata.remove(.gps)
        #expect(encoded != (try encoder.encode(second)))
    }

    @Test func imageSettingsPreserveEverySavedOption() throws {
        var image = ImageSettings()
        image.jpegQuality = 41
        image.heicQuality = 42
        image.webpQuality = 43
        image.avifQuality = 44
        image.jxlQuality = 45
        image.optimizePNGOnConvert = false
        image.allowDownscale = false
        image.allowFrameRateReduction = false
        image.gifDithering = .none
        image.strippedMetadata = [.xmp, .gps]
        image.keepGPSOnPlatformPresets = true
        image.colorKey = .black
        image.colorKeyTolerance = 0.34
        image.greenBackground = .white
        image.blueBackground = .black
        image.customBackground = .chromaBlue
        image.backgroundMask = .person
        image.backgroundBlurRadius = 31
        image.rotationFillsWithColor = true
        image.rotationFill = .chromaGreen
        image.svgColors = 4
        image.svgMode = .embeddedPNG
        let encoded = try JSONEncoder().encode(image)
        #expect(try JSONDecoder().decode(ImageSettings.self, from: encoded) == image)
        let legacy = Data(#"{"image":{"strippedMetadata":["xmp","gps"]}}"#.utf8)
        #expect(try Settings.decode(legacy).image.strippedMetadata == [.gps, .xmp])
    }

    @Test func savedSettingsMigrateAndRoundTrip() throws {
        let legacy = Data(#"{"image":{"jpegQuality":42},"video":{"gifWidth":600,"gifStartSeconds":2}}"#.utf8)
        var settings = try Settings.decode(legacy)
        #expect(settings.image.jpegQuality == 42)
        #expect(settings.video.gifWidth == 600)
        #expect(settings.image.backgroundMask == .subject)
        #expect(settings.video.backgroundMask == .person)
        #expect(settings.image.svgColors == 8)
        #expect(settings.text.pdfImageDPI == 144)
        #expect(settings.audio.extractedAudioBitrate == nil)
        #expect(settings.audio.mp3Bitrate == 320)
        #expect(settings.audio.mp3VBRQuality == 0)
        #expect(settings.audio.aacBitrate == 256)
        #expect(settings.audio.opusBitrate == 192)
        #expect(settings.audio.vorbisBitrate == 256)
        #expect(settings.video.frameRateFilm == 24)
        #expect(settings.video.frameRateStandard == 30)
        #expect(settings.video.frameRateSmooth == 60)
        #expect(settings.audio.loudnessTarget == -14)
        #expect(settings.audio.loudnessStreaming == -16)
        #expect(settings.audio.loudnessBroadcast == -23)
        #expect(settings.video.gifStartSeconds == 2)
        #expect(settings.video.gifEndSeconds == 0)
        settings.image.backgroundMask = .person
        settings.image.svgColors = 4
        settings.image.gifDithering = .floydSteinberg
        settings.video.gifStartSeconds = 2.125
        settings.video.gifEndSeconds = 5.75
        settings.video.frameRateFilm = 25
        settings.audio.loudnessStreaming = -17.5
        settings.audio.extractedAudioBitrate = 160
        settings.text.pdfImageDPI = 300
        #expect(try Settings.decode(JSONEncoder().encode(settings)) == settings)
    }

    @Test func imageCompressionMigratesVideoPoliciesAndThenStaysIndependent() throws {
        let legacy = Data(#"{"video":{"allowDownscale":false,"allowFrameRateReduction":false}}"#.utf8)
        var settings = try Settings.decode(legacy)
        #expect(!settings.image.allowDownscale)
        #expect(!settings.image.allowFrameRateReduction)
        settings.image.allowDownscale = true
        settings.image.allowFrameRateReduction = true
        let decoded = try Settings.decode(JSONEncoder().encode(settings))
        #expect(decoded.image.allowDownscale)
        #expect(decoded.image.allowFrameRateReduction)
        #expect(!decoded.video.allowDownscale)
        #expect(!decoded.video.allowFrameRateReduction)
        guard
            case .compress(let compression) = ImagePlanner.operation(
                for: .imageCompress, preset: "discord", settings: decoded)
        else {
            Issue.record("Expected image compression")
            return
        }
        #expect(compression.allowsDownscale)
        #expect(compression.allowsFrameRateReduction)
    }

    @Test func imageLeavesUseSavedFillMaskAndSVGColors() throws {
        var settings = Settings()
        settings.image.rotationFillsWithColor = true
        settings.image.rotationFill = .chromaBlue
        settings.image.backgroundMask = .person
        settings.image.backgroundBlurRadius = 31
        settings.image.svgColors = 3

        let rotate = try #require(ImagePlanner.operation(for: .imageRotate, preset: "right-90", settings: settings))
        let blur = try #require(ImagePlanner.operation(for: .imageBackground, preset: "blur", settings: settings))
        let svg = try #require(ImagePlanner.operation(for: .imageConvert, preset: "svg", settings: settings))
        #expect(rotate == .rotate(degrees: 90, fill: .chromaBlue))
        #expect(blur == .background(BackgroundOptions(mask: .person, fill: .blur(radius: 31))))
        #expect(svg == .convert(ImageConversion(format: .svg, svgColors: 3)))

        settings.image.rotationFillsWithColor = false
        #expect(
            ImagePlanner.operation(for: .imageRotate, preset: "right-90", settings: settings)
                == .rotate(degrees: 90, fill: nil))
    }

    @Test func videoLeavesUseSavedAnimationBackgroundAndExtractRate() throws {
        var settings = Settings()
        settings.video.gifWidth = 640
        settings.video.gifFrameRate = 20
        settings.video.gifColors = 96
        settings.image.gifDithering = .none
        settings.video.gifLoops = false
        settings.video.gifStartSeconds = 2.125
        settings.video.gifEndSeconds = 8.75
        settings.video.backgroundMask = .subject
        settings.image.backgroundBlurRadius = 40
        settings.audio.extractedAudioBitrate = 192

        var animation = AnimationRendering(width: 640, framesPerSecond: 20)
        animation.colors = 96
        animation.dithering = .none
        animation.loops = false
        animation.start = 2.125
        animation.end = 8.75
        #expect(VideoPlanner.options(for: .videoToGIF, preset: "settings", settings: settings) == .gif(animation))
        #expect(
            VideoPlanner.options(for: .videoToAnimatedWebP, preset: "settings", settings: settings) == .webP(animation))
        #expect(VideoPlanner.options(for: .videoToAPNG, preset: "settings", settings: settings) == .apng(animation))
        #expect(
            VideoPlanner.options(for: .videoBackground, preset: "blur", settings: settings)
                == .background(
                    VideoBackgroundRequest(
                        mask: .subject, fill: .blur(radius: 40),
                        transparentFormat: .hevcAlpha)))
        #expect(
            VideoPlanner.options(for: .videoExtractAudio, preset: "m4a", settings: settings)
                == .extractAudio(.m4aAAC, kilobits: 192))
        #expect(
            VideoPlanner.options(for: .videoExtractAudio, preset: "flac", settings: settings)
                == .extractAudio(.flac))

        settings.video.gifEndSeconds = 2.125
        #expect(VideoPlanner.options(for: .videoToGIF, preset: "settings", settings: settings) == nil)
    }

    @Test func frameRateAndLoudnessMenuSlotsUseSavedValues() {
        var settings = Settings()
        settings.video.frameRateFilm = 23
        settings.video.frameRateStandard = 48
        settings.video.frameRateSmooth = 100
        settings.audio.loudnessTarget = -12.5
        settings.audio.loudnessStreaming = -18
        settings.audio.loudnessBroadcast = -24.25

        #expect(OperationPlanner.options(for: .videoFPS, preset: "24", settings: settings) == .video(.frameRate(23)))
        #expect(OperationPlanner.options(for: .videoFPS, preset: "30", settings: settings) == .video(.frameRate(48)))
        #expect(OperationPlanner.options(for: .videoFPS, preset: "60", settings: settings) == .video(.frameRate(100)))
        #expect(
            OperationPlanner.options(for: .audioNormalize, preset: "lufs-14", settings: settings)
                == .audio(.normalize(targetLoudness: -12.5)))
        #expect(
            OperationPlanner.options(for: .audioNormalize, preset: "lufs-16", settings: settings)
                == .audio(.normalize(targetLoudness: -18)))
        #expect(
            OperationPlanner.options(for: .audioNormalize, preset: "lufs-23", settings: settings)
                == .audio(.normalize(targetLoudness: -24.25)))

        settings.video.frameRateFilm = 0
        settings.video.frameRateStandard = 121
        settings.audio.loudnessTarget = -4
        settings.audio.loudnessStreaming = -41
        #expect(OperationPlanner.options(for: .videoFPS, preset: "24", settings: settings) == nil)
        #expect(OperationPlanner.options(for: .videoFPS, preset: "30", settings: settings) == nil)
        #expect(OperationPlanner.options(for: .audioNormalize, preset: "lufs-14", settings: settings) == nil)
        #expect(OperationPlanner.options(for: .audioNormalize, preset: "lufs-16", settings: settings) == nil)
    }

    @Test func pdfAndExtraRotationLeavesUseSavedValues() throws {
        var settings = Settings()
        settings.text.pdfImageDPI = 300
        settings.extraRotationDegrees = 37.5

        #expect(
            OperationPlanner.options(for: .pdfToImages, preset: "png", settings: settings)
                == .pdf(.toImages(.png, dpi: 300)))
        #expect(
            ImagePlanner.operation(for: .imageRotate, preset: "extra-angle", settings: settings)
                == .rotate(degrees: 37.5, fill: nil))
        #expect(
            VideoPlanner.options(for: .videoRotate, preset: "extra-angle", settings: settings)
                == .rotate(degrees: 37.5, fill: .black))
        settings.extraRotationDegrees = -37.5
        #expect(
            VideoPlanner.options(for: .videoRotate, preset: "extra-angle", settings: settings)
                == .rotate(degrees: 322.5, fill: .black))
    }
}
