import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Engine
@testable import Formats

@Suite(TestTemporaryFolders(), .serialized) struct MaskedOutputCanaryTests {
    private static var maskedEverything: EditOverlay { EditOverlay(mark: .redaction(rect: EditCrop(), style: .solid)) }

    // MARK: Photos

    @Test(arguments: [UTType.jpeg, .png, .tiff, .heic], [Settings.OutputMode.newFile, .replace])
    func photoDropsCanariesAndDescriptiveTags(type: UTType, mode: Settings.OutputMode) async throws {
        let canary = try Canary()
        let started = Date()
        let folder = mode == .replace ? try TestVolume.makeFolder() : try AudioSignals.temporaryFolder()
        let suffix = type.preferredFilenameExtension ?? "img"
        let sources = try (0..<2).map { index in
            try Self.photo(canary, to: folder.appending(path: "canary\(index).\(suffix)"), type: type)
        }
        let originals = try sources.map { try Data(contentsOf: $0) }
        let engine = try ImageFixtures.engine(concurrency: 1)
        var settings = Settings()
        settings.outputMode = mode
        var edit = ImageEdit()
        edit.overlays = [Self.maskedEverything]
        // Copy Edits gives both the same edit.
        let photos = try sources.map { url in
            var copied = edit
            copied.sourceStamp = try MediaSourceStamp(url: url)
            return PhotoEditInput(url: url, edit: copied)
        }
        let outcome = await engine.run(MediaEditing.photos(photos, settings: settings), settings: settings) { _ in }
        let outputs = try Self.outputs(of: outcome, count: 2)
        for (source, output) in zip(sources, outputs) {
            var oracle = CanaryOracle(canary, source: source)
            try oracle.searchImage(output)
            #expect(oracle.findings.isEmpty, "\(suffix) \(mode): \(oracle.findings)")
            try Self.expectNoPhotoTags(output)
            #expect(try Data(contentsOf: output).range(of: Data("Canary Camera".utf8)) == nil)
        }
        for case .succeeded(_, let warnings) in outcome.outcomes {
            #expect(!warnings.contains(.maskedContentDropped))
        }
        try Self.expectNoLeftovers(
            canary, since: started, engine: engine, excluding: sources + outputs, volume: mode == .replace)
        if mode == .replace {
            let record = try #require(outcome.record)
            #expect(try await engine.history.undo(record.id) == [.restored, .restored])
        }
        for (source, original) in zip(sources, originals) {
            #expect(try Data(contentsOf: source) == original)
            #expect(try CanaryOracle.attributes(of: source)["com.macease.canary"] == canary.bytes)
        }
    }

    @Test(arguments: [UTType.jpeg, .heic])
    func hdrPhotoKeepsNoAuxiliaryCanary(type: UTType) async throws {
        let canary = try Canary()
        let started = Date()
        let folder = try AudioSignals.temporaryFolder()
        let source = try Self.photo(
            canary, to: folder.appending(path: "canary.\(type.preferredFilenameExtension ?? "jpg")"), type: type,
            auxiliary: true)
        let engine = try ImageFixtures.engine(concurrency: 1)
        var settings = Settings()
        settings.outputMode = .newFile
        var edit = ImageEdit()
        edit.overlays = [Self.maskedEverything]
        edit.sourceStamp = try MediaSourceStamp(url: source)
        let outcome = await engine.run(
            MediaEditing.photos([PhotoEditInput(url: source, edit: edit)], settings: settings), settings: settings
        ) { _ in }
        let outputs = try Self.outputs(of: outcome, count: 1)
        for output in outputs {
            var oracle = CanaryOracle(canary, source: source)
            try oracle.searchImage(output)
            #expect(try ImageSDR.classification(output) == .sdr)
            try Self.expectNoPhotoTags(output)
            #expect(oracle.findings.isEmpty, "HDR \(type.identifier): \(oracle.findings)")
        }
        #expect(ImageFixtures.warnings(of: outcome).filter { $0 == .maskedContentDropped }.count == 1)
        try Self.expectNoLeftovers(
            canary, since: started, engine: engine, excluding: [source] + outputs, volume: false)
    }

    @Test(arguments: [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998].map { $0 as String })
    func maskedPhotoEmbedsASystemProfileWithTheSameColours(name: String) async throws {
        let space = name as CFString
        let canary = try Canary()
        let folder = try AudioSignals.temporaryFolder()
        let profiled = try canary.profiledSpace(like: space)
        let patches: [[CGFloat]] = [
            [1, 0, 0], [0, 1, 0], [0, 0, 1], [1, 1, 0], [0, 1, 1], [1, 0, 1], [0.5, 0.5, 0.5], [0.9, 0.6, 0.45],
            [0.15, 0.35, 0.8],
        ]
        let side = 8
        let width = side * (patches.count + 1)
        let context = try #require(
            CGContext(
                data: nil, width: width, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: profiled,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (index, patch) in patches.enumerated() {
            context.setFillColor(try #require(CGColor(colorSpace: profiled, components: patch + [1])))
            context.fill(CGRect(x: index * side, y: 0, width: side, height: side))
        }
        let source = folder.appending(path: "colours.tiff")
        let destination = try #require(
            CGImageDestinationCreateWithURL(source as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        // Names a profile the pixels lack.
        let metadata = CGImageMetadataCreateMutable()
        try #require(
            CGImageMetadataSetValueWithPath(
                metadata, nil, "photoshop:ICCProfile" as CFString, "sRGB IEC61966-2.1" as CFString))
        CGImageDestinationAddImageAndMetadata(destination, try #require(context.makeImage()), metadata, nil)
        try #require(CGImageDestinationFinalize(destination))
        let planted = try #require(CGImageSourceCopyMetadataAtIndex(try ImageFixtures.source(source), 0, nil))
        try #require(
            CGImageMetadataCopyStringValueWithPath(planted, nil, "photoshop:ICCProfile" as CFString) as String?
                == "sRGB IEC61966-2.1")
        var edit = ImageEdit()
        // Only the spare last patch is covered.
        let covered = 1 / Double(patches.count + 1)
        edit.overlays = [EditOverlay(mark: .redaction(rect: EditCrop(x: 1 - covered, width: covered), style: .solid))]
        edit.sourceStamp = try MediaSourceStamp(url: source)
        let engine = try ImageFixtures.engine(concurrency: 1)
        let settings = Settings()
        let outcome = await engine.run(
            MediaEditing.photos([PhotoEditInput(url: source, edit: edit)], settings: settings), settings: settings
        ) { _ in }
        let output = try #require(try Self.outputs(of: outcome, count: 1).first)
        let saved = try ImageFixtures.image(output)
        let system = try #require(CGColorSpace(name: space)?.copyICCData() as Data?)
        #expect(saved.colorSpace?.copyICCData() as Data? == system, "\(space) output embeds the system profile")
        let named = CGImageSourceCopyMetadataAtIndex(try ImageFixtures.source(output), 0, nil)
            .flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, "photoshop:ICCProfile" as CFString) }
        #expect(named == nil)
        let original = try ImageFixtures.image(source)
        var largest = 0.0
        for index in patches.indices {
            let x = index * side + side / 2
            let before = try Self.lab(original, x: x, y: side / 2)
            let after = try Self.lab(saved, x: x, y: side / 2)
            largest = max(largest, sqrt(zip(before, after).map { ($0 - $1) * ($0 - $1) }.reduce(0, +)))
        }
        #expect(largest < 1, "\(space) largest ΔE76 \(largest)")
    }

    /// CIELAB as Core Graphics colour-manages it.
    private static func lab(_ image: CGImage, x: Int, y: Int) throws -> [Double] {
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedSRGB))
        var components = [Float](repeating: 0, count: 4)
        let context = try #require(
            CGContext(
                data: &components, width: 1, height: 1, bitsPerComponent: 32, bytesPerRow: 16, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue))
        context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        let color = try #require(CGColor(colorSpace: space, components: components.map { CGFloat($0) }))
        let lab = try #require(CGColorSpace(name: CGColorSpace.genericLab))
        let converted = try #require(color.converted(to: lab, intent: .relativeColorimetric, options: nil))
        return try #require(converted.components).prefix(3).map { Double($0) }
    }

    // MARK: Videos

    @Test(arguments: [Settings.OutputMode.newFile, .replace], ["mp4", "mov"])
    func videoDropsCanariesAndDescriptiveTags(mode: Settings.OutputMode, container: String) async throws {
        let canary = try Canary()
        let started = Date()
        let folder = mode == .replace ? try TestVolume.makeFolder() : try AudioSignals.temporaryFolder()
        let source = try await Self.movie(canary, to: folder.appending(path: "canary.\(container)"))
        let original = try Data(contentsOf: source)
        let engine = try ImageFixtures.engine(concurrency: 1)
        var settings = Settings()
        settings.outputMode = mode
        let edit = try Self.videoEdit(sources: [source])
        let outcome = await engine.run(
            MediaEditing.video(url: source, edit: edit, settings: settings), settings: settings
        ) { _ in }
        let outputs = try Self.outputs(of: outcome, count: 1)
        for output in outputs {
            var oracle = CanaryOracle(canary, source: source)
            try await oracle.searchMovie(output)
            #expect(oracle.findings.isEmpty, "video \(mode) \(container): \(oracle.findings)")
            let asset = AVURLAsset(url: output)
            try await Self.expectNoMovieTags(asset)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.extendedLanguageTag) == nil, "language tags hold free text")
            #expect(try await track.load(.languageCode) == "eng")
            let privateUse = Data(Self.languageTag(canary).dropFirst(5).utf8)
            let bytes = try Data(contentsOf: output)
            #expect(bytes.range(of: privateUse) == nil, "\(container) keeps the language tag")
            if container == "mov" {
                for (identifier, value) in Self.movieTags {
                    #expect(bytes.range(of: Data(value.utf8)) == nil, "\(identifier.rawValue)")
                }
            }
        }
        #expect(!ImageFixtures.warnings(of: outcome).contains(.maskedContentDropped))
        try Self.expectNoLeftovers(
            canary, since: started, engine: engine, excluding: [source] + outputs, volume: mode == .replace)
        if mode == .replace {
            let record = try #require(outcome.record)
            #expect(try await engine.history.undo(record.id) == [.restored])
        }
        #expect(try Data(contentsOf: source) == original)
        #expect(try CanaryOracle.attributes(of: source)["com.macease.canary"] == canary.bytes)
    }

    /// Same fields under other scopes and aliases.
    @Test func videoDropsAllAliasesAcrossFileVideoAndAudio() async throws {
        let canary = try Canary()
        let folder = try AudioSignals.temporaryFolder()
        // Valid names; user data text is single-byte.
        func items(_ pairs: [(AVMetadataIdentifier, Int)]) -> [AVMetadataItem] {
            pairs.map { identifier, index in
                let letter =
                    identifier.rawValue.hasPrefix("udta")
                    ? Unicode.Scalar(UInt8(65 + index)) : Unicode.Scalar(0x1D400 + UInt32(index)) ?? "A"
                return Self.item(identifier, String(repeating: Character(letter), count: 64) as NSString)
            }
        }
        let intent = Self.item(.quickTimeMetadataFullFrameRatePlaybackIntent, NSNumber(value: UInt8(1)))
        intent.dataType = kCMMetadataBaseDataType_UInt8 as String
        let scoped = [
            items([(.quickTimeUserDataMake, 0), (.quickTimeUserDataModel, 1)]) + [intent],
            items([(.quickTimeMetadataMake, 2), (.quickTimeMetadataModel, 3), (.quickTimeUserDataModel, 4)]),
            items([(.quickTimeMetadataMake, 5), (.quickTimeMetadataModel, 6), (.quickTimeUserDataMake, 7)]),
        ]
        let source = try await Self.movie(canary, to: folder.appending(path: "scoped.mov"), scoped: scoped)
        let engine = try ImageFixtures.engine(concurrency: 1)
        let settings = Settings()
        let outcome = await engine.run(
            MediaEditing.video(url: source, edit: try Self.videoEdit(sources: [source]), settings: settings),
            settings: settings
        ) { _ in }
        let output = try #require(try Self.outputs(of: outcome, count: 1).first)
        let asset = AVURLAsset(url: output)
        try await Self.expectNoMovieTags(asset, playbackIntent: 1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
        var oracle = CanaryOracle(canary, source: source)
        try await oracle.searchMovie(output)
        #expect(oracle.findings.isEmpty, "\(oracle.findings)")
    }

    @Test func joinedVideoAndFrameStillKeepNoCanary() async throws {
        let canary = try Canary()
        let started = Date()
        let folder = try AudioSignals.temporaryFolder()
        let sources = try await (0..<2).asyncMap { index in
            try await Self.movie(canary, to: folder.appending(path: "canary\(index).mp4"))
        }
        let engine = try ImageFixtures.engine(concurrency: 1)
        let settings = Settings()
        let joined = try Self.videoEdit(sources: sources)
        let outcome = await engine.run(
            MediaEditing.video(url: sources[0], edit: joined, settings: settings), settings: settings
        ) { _ in }
        var checked = sources
        for output in try Self.outputs(of: outcome, count: 1) {
            var oracle = CanaryOracle(canary, source: sources[0])
            try await oracle.searchMovie(output)
            try await Self.expectNoMovieTags(AVURLAsset(url: output))
            #expect(oracle.findings.isEmpty, "joined video: \(oracle.findings)")
            checked.append(output)
        }
        for edit in [try Self.videoEdit(sources: [sources[0]]), joined] {
            let still = await engine.run(
                MediaEditing.frame(url: sources[0], edit: edit, outputSeconds: 0.1, settings: settings),
                settings: settings
            ) { _ in }
            for output in try Self.outputs(of: still, count: 1) {
                var oracle = CanaryOracle(canary, source: sources[0])
                try oracle.searchImage(output)
                try Self.expectNoPhotoTags(output)
                #expect(oracle.findings.isEmpty, "frame still of \(edit.sources?.count ?? 1): \(oracle.findings)")
                checked.append(output)
            }
        }
        try Self.expectNoLeftovers(canary, since: started, engine: engine, excluding: checked, volume: false)
    }

    @Test(.requiresFallbackMediaTools) func matroskaKeepsNoTagOrAttachmentCanary() async throws {
        let canary = try Canary()
        let started = Date()
        let folder = try AudioSignals.temporaryFolder()
        let (source, inputs) = try await Self.matroska(canary, in: folder)
        let engine = try ImageFixtures.engine(concurrency: 1)
        let settings = Settings()
        let edit = try Self.videoEdit(sources: [source])
        let outcome = await engine.run(
            MediaEditing.video(url: source, edit: edit, settings: settings, omittedStreams: [.attachment]),
            settings: settings
        ) { _ in }
        var checked = [source] + inputs
        for output in try Self.outputs(of: outcome, count: 1) {
            var oracle = CanaryOracle(canary, source: source)
            try oracle.searchFile(output)
            if case .matroska = try ContainerSignature.detect(output) {
                let written = try MatroskaDemuxer(url: output)
                #expect(!written.hasDescriptiveMetadata)
                #expect(!written.hasTrackMetadata)
                #expect(!written.skippedStreams.contains(.attachment))
            } else {
                try await Self.expectNoMovieTags(AVURLAsset(url: output))
            }
            // AVFoundation decodes frames only from QuickTime files.
            let frames = folder.appending(path: "frames.mov")
            try await Self.runFFmpeg(["-i", output.path, "-map", "0:v", "-c", "copy", frames.path], in: folder)
            try await oracle.searchMovie(frames)
            #expect(oracle.findings.isEmpty, "Matroska \(output.pathExtension): \(oracle.findings)")
            checked += [output, frames]
        }
        try Self.expectNoLeftovers(canary, since: started, engine: engine, excluding: checked, volume: false)
    }

    @Test func secondVideoTrackIsRefusedWithoutOutput() async throws {
        let canary = try Canary()
        let started = Date()
        let folder = try AudioSignals.temporaryFolder()
        let source = try await Self.movie(canary, to: folder.appending(path: "canary.mov"), tracks: 2)
        let engine = try ImageFixtures.engine(concurrency: 1)
        let settings = Settings()
        let edit = try Self.videoEdit(sources: [source])
        let outcome = await engine.run(
            MediaEditing.video(url: source, edit: edit, settings: settings, omittedStreams: [.video]),
            settings: settings
        ) { _ in }
        guard case .failed(let error) = try #require(outcome.outcomes.first) else {
            Issue.record("a second video track must be refused, got \(outcome.outcomes)")
            return
        }
        #expect(error == .invalidInput(.multipleTracks))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["canary.mov"])
        try Self.expectNoLeftovers(canary, since: started, engine: engine, excluding: [source], volume: false)
    }

    // MARK: Photo sources

    /// Planted XMP paths with exact values.
    private static func plantedXMP(_ canary: Canary, source url: URL) -> [(path: String, value: String)] {
        [
            ("GImage:Data", canary.pictureText),
            ("canary:Blob", canary.bytes.base64EncodedString()),
            ("xmp:Thumbnails[0].xmpGImg:image", canary.pictureText),
            ("photoshop:UnknownOriginal", canary.pictureText),
            ("photoshop:DocumentAncestors[0]", url.path),
            ("photoshop:DocumentAncestors[1]", url.absoluteString),
            ("exif:UserComment", canary.pictureText),
            ("tiff:Model", url.path),
            ("exifEX:LensModel", url.absoluteString),
            // Larger than one JPEG segment: extended XMP.
            ("canary:Extended", canary.pictureText + Data(count: 72_000).base64EncodedString() + canary.hex),
        ]
    }

    private static func photo(_ canary: Canary, to url: URL, type: UTType = .jpeg, auxiliary: Bool = false) throws
        -> URL
    {
        let packetValues = plantedXMP(canary, source: url)
        func value(_ path: String) -> String { packetValues.first { $0.path == path }?.value ?? "" }
        // Extended XMP displaces JPEG XMP thumbnails.
        let extended = !auxiliary
        let planted = packetValues.filter { entry in
            entry.path == "canary:Extended" ? extended : !(type == .jpeg && extended && entry.path.hasPrefix("xmp:"))
        }
        let packet = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
             xmlns:xmpGImg="http://ns.adobe.com/xap/1.0/g/img/" xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
             xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:exifEX="http://cipa.jp/exif/1.0/"
             xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" xmlns:GImage="http://ns.google.com/photos/1.0/image/"
             xmlns:canary="urn:macease:canary" exif:ExposureTime="1/100" GImage:Mime="image/jpeg" GImage:Data="\(value("GImage:Data"))"
             canary:Blob="\(value("canary:Blob"))" photoshop:UnknownOriginal="\(value("photoshop:UnknownOriginal"))"
             exif:UserComment="\(value("exif:UserComment"))" tiff:Model="\(value("tiff:Model"))"
             exifEX:LensModel="\(value("exifEX:LensModel"))" \(extended ? "canary:Extended=\"\(value("canary:Extended"))\"" : "")>
            <photoshop:DocumentAncestors><rdf:Bag><rdf:li>\(value("photoshop:DocumentAncestors[0]"))</rdf:li>
            <rdf:li>\(value("photoshop:DocumentAncestors[1]"))</rdf:li></rdf:Bag></photoshop:DocumentAncestors>
            <xmp:Thumbnails><rdf:Alt><rdf:li rdf:parseType="Resource"><xmpGImg:format>JPEG</xmpGImg:format>
            <xmpGImg:width>\(Canary.side)</xmpGImg:width><xmpGImg:height>\(Canary.side)</xmpGImg:height>
            <xmpGImg:image>\(value("xmp:Thumbnails[0].xmpGImg:image"))</xmpGImg:image></rdf:li></rdf:Alt>
            </xmp:Thumbnails></rdf:Description></rdf:RDF></x:xmpmeta>
            """
        let metadata = try #require(
            CGImageMetadataCreateFromXMPData(Data(packet.utf8) as CFData).flatMap(CGImageMetadataCreateMutableCopy))
        let properties: [(CFString, CFString, CFTypeRef)] = [
            (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFMake, "Canary Camera" as CFString),
            (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, "2024:05:01 10:00:00" as CFString),
            (kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitude, 35.5 as CFNumber),
            (kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitudeRef, "N" as CFString),
        ]
        for (dictionary, key, value) in properties {
            try #require(CGImageMetadataSetValueMatchingImageProperty(metadata, dictionary, key, value))
        }
        // Apple maker notes keep 36 characters.
        let options: [CFString: Any] = [
            kCGImageDestinationEmbedThumbnail: true,
            kCGImagePropertyMakerAppleDictionary: ["17": canary.shortHex, "11": canary.shortBase64],
        ]
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        // ImageIO can substitute standard sRGB profiles.
        let space = type == .heic || auxiliary ? CGColorSpace.adobeRGB1998 : CGColorSpace.sRGB
        let profiled = try #require(canary.picture.copy(colorSpace: try canary.profiledSpace(like: space)))
        CGImageDestinationAddImageAndMetadata(destination, profiled, metadata, options as CFDictionary)
        if auxiliary { try addAuxiliaryImages(canary, to: destination, type: type) }
        try #require(CGImageDestinationFinalize(destination))
        if type == .png { try addPNGChunks(canary, xmp: metadata, to: url) }
        try requirePlanted(canary, at: url, type: type, xmp: planted, auxiliary: auxiliary)
        try canary.plantFileSystemChannels(on: url)
        return url
    }

    private static func addAuxiliaryImages(_ canary: Canary, to destination: CGImageDestination, type: UTType) throws {
        let gainMetadata = CGImageMetadataCreateMutable()
        try #require(
            CGImageMetadataRegisterNamespaceForPrefix(
                gainMetadata, "http://ns.apple.com/HDRGainMap/1.0/" as CFString, "HDRGainMap" as CFString, nil))
        try #require(
            CGImageMetadataSetValueWithPath(
                gainMetadata, nil, "HDRGainMap:HDRGainMapVersion" as CFString, "65536" as CFString))
        var types = [(kCGImageAuxiliaryDataTypeHDRGainMap, gainMetadata as CGImageMetadata?)]
        if type == .heic { types.append((kCGImageAuxiliaryDataTypePortraitEffectsMatte, nil)) }
        for (auxiliary, auxiliaryMetadata) in types {
            var info: [CFString: Any] = [
                kCGImageAuxiliaryDataInfoData: canary.auxiliaryPixels,
                kCGImageAuxiliaryDataInfoDataDescription: [
                    kCGImagePropertyWidth: Canary.side, kCGImagePropertyHeight: Canary.side,
                    kCGImagePropertyBytesPerRow: Canary.side,
                    kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8,
                ],
            ]
            if let auxiliaryMetadata { info[kCGImageAuxiliaryDataInfoMetadata] = auxiliaryMetadata }
            CGImageDestinationAddAuxiliaryDataInfo(destination, auxiliary, info as CFDictionary)
        }
    }

    /// Chunks other PNG writers produce.
    private static func addPNGChunks(_ canary: Canary, xmp metadata: CGImageMetadata, to url: URL) throws {
        let xmp = try #require(CGImageMetadataCreateXMPData(metadata, nil) as Data?)
        // Other writers compress XMP; ImageIO does not.
        let chunks = try PNGFile.chunks(in: try Data(contentsOf: url)).filter { $0.type != "iTXt" }
        let planted = [
            PNGChunk(type: "tEXt", payload: Data("Comment".utf8) + [0] + Data(canary.hex.utf8)),
            PNGChunk(
                type: "zTXt",
                payload: Data("Description".utf8) + [0, 0]
                    + (try PNGFile.compress(Data(canary.pictureText.utf8), level: 6))),
            PNGChunk(
                type: "iTXt",
                payload: Data("XML:com.adobe.xmp".utf8) + [0, 1, 0, 0, 0] + (try PNGFile.compress(xmp, level: 6))),
            PNGChunk(type: "caNy", payload: canary.bytes + canary.jpeg),
        ]
        var file = Data(PNGFile.signature)
        // Readers take metadata before image data.
        for chunk in chunks.prefix(1) + planted + chunks.dropFirst() { file += PNGFile.serialized(chunk) }
        try file.write(to: url)
    }

    /// Proves each channel was really planted.
    private static func requirePlanted(
        _ canary: Canary, at url: URL, type: UTType, xmp planted: [(path: String, value: String)], auxiliary: Bool
    ) throws {
        let source = try ImageFixtures.source(url)
        let metadata = try #require(CGImageSourceCopyMetadataAtIndex(source, 0, nil))
        for (path, value) in planted {
            let tag = CGImageMetadataCopyTagWithPath(metadata, nil, path as CFString)
            let read = tag.flatMap(CGImageMetadataTagCopyValue) as? String
            try #require(read == value, "planted \(path): \(read?.prefix(40) ?? "missing")")
        }
        if type != .png {
            let profile = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)?.colorSpace?.copyICCData())
            try #require((profile as Data).range(of: canary.jpeg) != nil, "colour profile")
        }
        let properties = try ImageFixtures.properties(url)
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        try #require(exif?[kCGImagePropertyExifUserComment] as? String == canary.pictureText, "EXIF user comment")
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        try #require(tiff?[kCGImagePropertyTIFFMake] as? String == "Canary Camera")
        try #require(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:01 10:00:00")
        try #require(exif?[kCGImagePropertyExifExposureTime] as? Double == 0.01)
        try #require(gps?[kCGImagePropertyGPSLatitude] as? Double == 35.5)
        if type != .tiff {
            let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
            try #require((maker?["17"] as? String)?.hasPrefix(canary.shortHex) == true, "maker note")
            try #require((maker?["11"] as? String)?.hasPrefix(canary.shortBase64) == true, "maker note")
        }
        let bytes = try Data(contentsOf: url)
        if type == .jpeg, planted.contains(where: { $0.path == "canary:Extended" }) {
            try #require(bytes.range(of: Data("http://ns.adobe.com/xmp/extension/".utf8)) != nil, "extended XMP")
        }
        if type == .png {
            let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            try #require(png?[kCGImagePropertyPNGComment] as? String == canary.hex, "tEXt")
            try #require(png?[kCGImagePropertyPNGDescription] as? String == canary.pictureText, "zTXt")
            let chunks = try PNGFile.chunks(in: bytes)
            try #require(
                chunks.contains { $0.type == "iTXt" && $0.payload.dropFirst(18).first == 1 }, "compressed iTXt")
            try #require(chunks.contains { $0.type == "caNy" && Data($0.payload) == canary.bytes + canary.jpeg })
        } else {
            try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, nil) != nil, "embedded thumbnail")
        }
        if auxiliary {
            try #require(
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil,
                "gain map")
            if type == .heic {
                try #require(
                    CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypePortraitEffectsMatte)
                        != nil, "matte")
            }
        }
        for (name, image) in try CanaryOracle.decodedImages(of: url) {
            let correlation = try canary.correlation(image)
            try #require(correlation > 0.7, "the oracle must see the planted \(name): \(correlation)")
        }
        // Proves the oracle sees each channel.
        var oracle = CanaryOracle(canary, source: url)
        try oracle.searchImage(url)
        var places = planted.map { "XMP \($0.path.prefix { $0 != "[" && $0 != "." })" }
        if type != .tiff { places.append("properties 0.{MakerApple}") }
        if type == .png { places += ["PNG tEXt", "PNG zTXt inflated", "PNG iTXt inflated", "PNG caNy"] }
        for place in places {
            try #require(oracle.findings.contains { $0.hasPrefix(place) }, "oracle misses \(place)")
        }
    }

    // MARK: Video sources

    private static let movieTags: [(AVMetadataIdentifier, String)] = [
        (.quickTimeMetadataMake, "Canary Camera"),
        (.quickTimeMetadataCreationDate, "2024-05-01T10:00:00+0900"),
        (.quickTimeMetadataLocationISO6709, "+35.5000+139.7000/"),
    ]

    static func item(_ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol)
        -> AVMutableMetadataItem
    {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value
        return item
    }

    static func unknownItem(_ key: String, _ value: String) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = key as NSString
        item.value = value as NSString
        return item
    }

    /// A private-use tag holding the canary bytes.
    static func languageTag(_ canary: Canary) -> String {
        let hex = Array(canary.hex)
        return "en-x-"
            + stride(from: 0, to: hex.count, by: 8).map { String(hex[$0..<min($0 + 8, hex.count)]) }
            .joined(separator: "-")
    }

    /// `scoped` adds file, video and audio-track items.
    static func movie(_ canary: Canary, to url: URL, tracks: Int = 1, scoped: [[AVMetadataItem]] = [])
        async throws -> URL
    {
        let quickTime = url.pathExtension == "mov"
        // Older MP4 writers omit iTunes metadata.
        let fileType: AVFileType
        if #available(macOS 27, *) {
            fileType = quickTime ? .mov : .mp4
        } else {
            fileType = quickTime ? .mov : .m4v
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: fileType)
        let artwork = item(quickTime ? .quickTimeMetadataArtwork : .iTunesMetadataCoverArt, canary.jpeg as NSData)
        artwork.dataType = kCMMetadataBaseDataType_JPEG as String
        var planted: [AVMutableMetadataItem] = [
            artwork, item(quickTime ? .quickTimeMetadataTitle : .iTunesMetadataSongName, "Canary title" as NSString),
        ]
        if quickTime {
            planted += [
                // Links the clip to an unmasked still.
                item(.quickTimeMetadataContentIdentifier, canary.hex as NSString),
                unknownItem("com.macease.canary", canary.pictureText),
                item(.quickTimeUserDataComment, canary.hex as NSString),
                item(.quickTimeMetadataAuthor, url.path as NSString),
                item(.quickTimeMetadataModel, url.absoluteString as NSString),
            ]
            planted += movieTags.map { item($0.0, $0.1 as NSString) }
        } else {
            planted += [
                item(.iTunesMetadataUserComment, canary.pictureText as NSString),
                item(.iTunesMetadataDescription, canary.hex as NSString),
                item(.iTunesMetadataArtist, url.path as NSString),
                item(.iTunesMetadataComposer, url.absoluteString as NSString),
            ]
        }
        let trackItems =
            (quickTime ? [unknownItem("com.macease.canary-track", canary.pictureText)] : [])
            + scoped.dropFirst().prefix(1)
            .flatMap { $0 }
        writer.metadata = tracks == 1 ? planted + (scoped.first ?? []) : []
        let inputs = (0..<tracks).map { _ in
            AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Canary.side,
                    AVVideoHeightKey: Canary.side,
                ])
        }
        if tracks == 1 {
            inputs[0].metadata = trackItems
            inputs[0].languageCode = "eng"
            inputs[0].extendedLanguageTag = languageTag(canary)
        }
        let adaptors = inputs.map {
            AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: $0, sourcePixelBufferAttributes: nil)
        }
        for input in inputs { writer.add(input) }
        let audio = try await scoped.count == 3 ? audioTrack(items: scoped[2], to: writer) : nil
        try #require(writer.startWriting())
        if let audio { try #require(audio.reader.startReading()) }
        writer.startSession(atSourceTime: .zero)
        let frame = try Self.pixelBuffer(canary.picture)
        let profile = try #require(try canary.profiledSpace().copyICCData())
        CVBufferSetAttachment(frame, kCVImageBufferICCProfileKey, profile, .shouldPropagate)
        let frames = Int((Canary.clipSeconds * 30).rounded())
        for index in 0..<frames {
            for (input, adaptor) in zip(inputs, adaptors) {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                try #require(
                    adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
            }
        }
        for input in inputs { input.markAsFinished() }
        if let audio {
            while let sample = audio.output.copyNextSampleBuffer() {
                while !audio.input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                try #require(audio.input.append(sample))
            }
            audio.input.markAsFinished()
        }
        await writer.finishWriting()
        try #require(writer.status == .completed, "\(String(describing: writer.error))")
        if fileType == .m4v {
            // Keep MP4 branding and chunk offsets.
            var bytes = try Data(contentsOf: url)
            try #require(bytes.count >= 32 && bytes[4..<12] == Data("ftypM4V ".utf8))
            try #require(bytes[16..<32] == Data("M4V M4A isommp42".utf8))
            bytes.replaceSubrange(8..<12, with: "mp42".utf8)
            bytes.replaceSubrange(28..<32, with: "M4V ".utf8)
            try bytes.write(to: url)
        }
        if tracks == 1 {
            let asset = AVURLAsset(url: url)
            try await requirePlanted(planted + (scoped.first ?? []), in: asset.load(.metadata), at: "file")
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            try await requirePlanted(trackItems, in: track.load(.metadata), at: "track")
            try #require(try await track.load(.extendedLanguageTag) == languageTag(canary), "language tag")
            if scoped.count == 3 {
                let sound = try #require(try await asset.loadTracks(withMediaType: .audio).first)
                try await requirePlanted(scoped[2], in: sound.load(.metadata), at: "audio track")
            }
            let format = try #require(try await track.load(.formatDescriptions).first)
            let embedded = CMFormatDescriptionGetExtension(
                format, extensionKey: kCMFormatDescriptionExtension_ICCProfile)
            try #require((embedded as? Data)?.range(of: canary.jpeg) != nil, "video colour profile")
        }
        try canary.plantFileSystemChannels(on: url)
        return url
    }

    /// Copies the fixture's AAC packets.
    private static func audioTrack(items: [AVMetadataItem], to writer: AVAssetWriter) async throws
        -> (input: AVAssetWriterInput, output: AVAssetReaderTrackOutput, reader: AVAssetReader)
    {
        let fixture = AVURLAsset(
            url: try #require(
                Bundle.module.url(forResource: "ffmpeg-h264-aac", withExtension: "mp4", subdirectory: "Resources")))
        let track = try #require(try await fixture.loadTracks(withMediaType: .audio).first)
        let reader = try AVAssetReader(asset: fixture)
        reader.timeRange = CMTimeRange(
            start: .zero, duration: CMTime(seconds: Canary.clipSeconds, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        let input = AVAssetWriterInput(
            mediaType: .audio, outputSettings: nil, sourceFormatHint: try await track.load(.formatDescriptions).first)
        input.metadata = items
        writer.add(input)
        return (input, output, reader)
    }

    private static func requirePlanted(_ planted: [AVMetadataItem], in read: [AVMetadataItem], at place: String)
        async throws
    {
        for item in planted {
            let identifier = try #require(item.identifier)
            let found = try #require(read.first { $0.identifier == identifier }, "\(place) \(identifier.rawValue)")
            let wanted = try await item.load(.value)
            let value = try await found.load(.value)
            try #require(value?.isEqual(wanted) == true, "\(place) \(identifier.rawValue) holds another value")
        }
    }

    /// Tags and an attachment, written by ffmpeg.
    private static func matroska(_ canary: Canary, in folder: URL) async throws -> (URL, [URL]) {
        let picture = folder.appending(path: "canary-frame.png")
        let destination = try #require(
            CGImageDestinationCreateWithURL(picture as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, canary.picture, nil)
        try #require(CGImageDestinationFinalize(destination))
        let attachment = folder.appending(path: "canary-attachment.jpg")
        try canary.jpeg.write(to: attachment)
        let url = folder.appending(path: "canary.mkv")
        try await runFFmpeg(
            [
                "-loop", "1", "-framerate", "30", "-t", "\(Canary.clipSeconds)", "-i", picture.path,
                "-vf", "scale=128:128:flags=neighbor,format=yuv420p", "-c:v", "h264_videotoolbox", "-b:v", "2M",
                "-attach", attachment.path, "-metadata:s:t:0", "mimetype=image/jpeg",
                "-metadata", "comment=\(canary.pictureText)", "-metadata", "description=\(url.path)",
                "-metadata:s:v:0", "title=\(canary.hex)", "-metadata:s:v:0", "location=\(url.absoluteString)",
                url.path,
            ], in: folder)
        let input = try MatroskaDemuxer(url: url)
        try #require(input.skippedStreams.contains(.attachment), "attachment")
        try #require(input.hasDescriptiveMetadata, "file tags")
        try #require(input.hasTrackMetadata, "track tags")
        var oracle = CanaryOracle(canary, source: url)
        try oracle.searchFile(url)
        for needle in ["canary JPEG", "canary JPEG in base64", "random bytes in hex", "source path", "source URL"] {
            try #require(oracle.findings.contains { $0.hasSuffix("holds \(needle)") }, "oracle misses \(needle)")
        }
        try canary.plantFileSystemChannels(on: url)
        return (url, [picture, attachment])
    }

    private static func runFFmpeg(_ arguments: [String], in folder: URL) async throws {
        let tools = try mediaFixtureTools()
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg, arguments: ["-v", "error", "-nostdin", "-y"] + arguments, directory: folder,
            tools: tools, captureOutput: false)
    }

    private static func pixelBuffer(_ image: CGImage) throws -> CVPixelBuffer {
        var created: CVPixelBuffer?
        try #require(
            CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, nil, &created)
                == kCVReturnSuccess)
        let buffer = try #require(created)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = try #require(
            CGContext(
                data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: ImageFixtures.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    static func videoEdit(sources: [URL]) throws -> VideoEdit {
        var edit = VideoEdit()
        edit.sourceStamp = try MediaSourceStamp(url: sources[0])
        if sources.count > 1 {
            edit.sources = try sources.map {
                VideoEditSource(url: $0, duration: Canary.editSeconds, stamp: try MediaSourceStamp(url: $0))
            }
        }
        edit.segments = sources.indices.map { VideoSegment(start: 0, end: Canary.editSeconds, sourceIndex: $0) }
        edit.overlays = sources.indices.map {
            TimedOverlay(overlay: Self.maskedEverything, sourceIndex: $0, start: 0, end: Canary.editSeconds)
        }
        return edit
    }

    // MARK: Outcomes

    static func expectNoPhotoTags(_ output: URL) throws {
        let source = try ImageFixtures.source(output)
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(tiff?[kCGImagePropertyTIFFMake] == nil)
        #expect(tiff?[kCGImagePropertyTIFFModel] == nil)
        #expect(exif?[kCGImagePropertyExifLensModel] == nil)
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] == nil)
        #expect(exif?[kCGImagePropertyExifExposureTime] == nil)
        #expect(exif?[kCGImagePropertyExifUserComment] == nil)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        #expect(properties[kCGImagePropertyMakerAppleDictionary] == nil)
        #expect(properties[kCGImagePropertyIPTCDictionary] == nil)
        if let orientation = properties[kCGImagePropertyOrientation] { #expect(orientation as? Int == 1) }
        guard let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return }
        var tags: [(String, CGImageMetadataTag)] = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, tag in
            if CGImageMetadataTagCopyPrefix(tag) as String? != "iio" { tags.append((path as String, tag)) }
            return true
        }
        let rasterKeys = [
            "tiff:Compression": kCGImagePropertyTIFFCompression,
            "tiff:PhotometricInterpretation": kCGImagePropertyTIFFPhotometricInterpretation,
            "tiff:TileWidth": kCGImagePropertyTIFFTileWidth,
            "tiff:TileLength": kCGImagePropertyTIFFTileLength,
        ]
        // ImageIO synthesizes raster description tags.
        for (path, tag) in tags {
            let value = try #require(CGImageMetadataTagCopyValue(tag) as? String, "\(output.lastPathComponent) \(path)")
            switch path {
            case "tiff:Orientation": #expect(value == "1")
            case "tiff:ImageWidth", "exif:PixelXDimension":
                let width = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
                #expect(value == String(width))
            case "tiff:ImageLength", "exif:PixelYDimension":
                let height = try #require(properties[kCGImagePropertyPixelHeight] as? Int)
                #expect(value == String(height))
            case "tiff:ResolutionUnit": #expect(["1", "2", "3"].contains(value))
            case "tiff:XResolution", "tiff:YResolution":
                #expect(value.wholeMatch(of: #/[0-9]{1,10}(\.[0-9]{1,10}|/[1-9][0-9]{0,9})?/#) != nil)
            case "exif:ColorSpace": #expect(["1", "2", "65535"].contains(value))
            default:
                let key = try #require(rasterKeys[path], "\(output.lastPathComponent) contains \(path)")
                let actual = try #require(tiff?[key] as? Int)
                #expect(actual > 0 && value == String(actual))
            }
        }
        let size = (CGImageMetadataCreateXMPData(metadata, nil) as Data?)?.count ?? 0
        #expect(size < 8_192, "\(size) bytes of XMP")
    }

    static func expectNoMovieTags(_ asset: AVURLAsset, playbackIntent: UInt8? = nil) async throws {
        let fields = try await asset.load(.metadata)
        if let playbackIntent {
            let intent = try #require(fields.first)
            #expect(fields.count == 1)
            #expect(intent.identifier == .quickTimeMetadataFullFrameRatePlaybackIntent)
            #expect(try await intent.load(.value) as? NSNumber == NSNumber(value: playbackIntent))
        } else {
            #expect(fields.isEmpty, "\(fields.map(\.identifier))")
        }
        let tracks = try await asset.load(.tracks)
        try #require(tracks.contains { $0.mediaType == .video })
        for track in tracks {
            let tags = try await track.load(.metadata)
            #expect(tags.isEmpty, "track \(track.trackID) contains \(tags.map(\.identifier))")
        }
    }

    private static func outputs(of outcome: BatchOutcome, count: Int) throws -> [URL] {
        let urls = outcome.outcomes.flatMap { item -> [URL] in
            guard case .succeeded(let outputs, _) = item else {
                Issue.record("expected a saved file, got \(item)")
                return []
            }
            return outputs
        }
        try #require(urls.count == count)
        return urls
    }

    /// Scratch, staging and history files since `started`.
    private static func expectNoLeftovers(
        _ canary: Canary, since started: Date, engine: JobEngine, excluding checked: [URL], volume: Bool
    ) throws {
        var roots = [engine.staging.supportDirectory, FileManager.default.temporaryDirectory]
        if volume { roots.append(TestVolume.root) }
        let excluded = Set(checked.map { $0.resolvingSymlinksInPath().path })
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        for root in roots {
            guard
                let walker = FileManager.default.enumerator(
                    at: root, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true })
            else { continue }
            for case let file as URL in walker {
                // Its mount is scanned instead.
                if file.lastPathComponent == ".Trashes" || file.pathExtension == "sparseimage" {
                    walker.skipDescendants()
                    continue
                }
                guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                    let modified = values.contentModificationDate, modified >= started.addingTimeInterval(-1),
                    (values.fileSize ?? 0) <= 64_000_000, !excluded.contains(file.resolvingSymlinksInPath().path),
                    let contents = try? Data(contentsOf: file)
                else { continue }
                for needle in canary.needles where contents.range(of: needle.bytes) != nil {
                    Issue.record("leftover \(file.path) holds \(needle.name)")
                }
            }
        }
    }
}

extension Sequence {
    fileprivate func asyncMap<T>(_ transform: (Element) async throws -> T) async rethrows -> [T] {
        var values: [T] = []
        for element in self { values.append(try await transform(element)) }
        return values
    }
}
