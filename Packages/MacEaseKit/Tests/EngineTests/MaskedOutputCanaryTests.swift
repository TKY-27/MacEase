import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Engine

/// Masked content leaves no trace anywhere.
@Suite(.serialized) struct MaskedOutputCanaryTests {
    /// Random data planted in every channel.
    struct Canary {
        static let side = 64
        static let grid = 8
        static let clipSeconds = 0.2
        /// Shorter than the written clip's decoded duration.
        static let editSeconds = 0.15
        static let finderComment = "com.apple.metadata:kMDItemFinderComment"

        let bytes: Data
        /// Block levels, top row first.
        let levels: [UInt8]
        let picture: CGImage
        let jpeg: Data

        init() throws {
            var random = SystemRandomNumberGenerator()
            bytes = Data((0..<96).map { _ in UInt8.random(in: 0...255, using: &random) })
            levels = (0..<Self.grid * Self.grid).map { _ in UInt8.random(in: 16...239, using: &random) }
            let context = try #require(
                CGContext(
                    data: nil, width: Self.side, height: Self.side, bitsPerComponent: 8, bytesPerRow: Self.side * 4,
                    space: ImageFixtures.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            let block = Self.side / Self.grid
            for row in 0..<Self.side {
                for column in 0..<Self.side {
                    let level = Int(levels[(row / block) * Self.grid + column / block])
                    for channel in 0..<3 {
                        let grain = Int.random(in: -12...12, using: &random)
                        pixels[(row * Self.side + column) * 4 + channel] = UInt8(clamping: level + grain)
                    }
                }
            }
            picture = try #require(context.makeImage())
            let encoded = NSMutableData()
            let destination = try #require(
                CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, picture, nil)
            try #require(CGImageDestinationFinalize(destination))
            jpeg = encoded as Data
        }

        var hex: String { bytes.map { String(format: "%02x", $0) }.joined() }

        /// Byte patterns no clean output may contain.
        var needles: [(name: String, bytes: Data)] {
            let middle = jpeg.count / 2
            let pictureText = jpeg.base64EncodedString()
            // JPEG headers repeat; scan data does not.
            let start = pictureText.index(pictureText.startIndex, offsetBy: pictureText.count / 2)
            return [
                ("random bytes", bytes),
                ("random bytes in base64", Data(bytes.base64EncodedString().prefix(64).utf8)),
                ("random bytes in hex", Data(hex.prefix(64).utf8)),
                ("canary JPEG", jpeg[middle..<middle + 48]),
                ("canary JPEG in base64", Data(pictureText[start..<pictureText.index(start, offsetBy: 64)].utf8)),
            ]
        }

        /// Correlation of block means with the canary.
        func correlation(_ image: CGImage) throws -> Double {
            let context = try #require(
                CGContext(
                    data: nil, width: Self.grid, height: Self.grid, bitsPerComponent: 8, bytesPerRow: Self.grid,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.grid, height: Self.grid))
            let drawn = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            let observed = (0..<Self.grid * Self.grid).map { Double(drawn[$0]) }
            let expected = levels.map(Double.init)
            let observedMean = observed.reduce(0, +) / Double(observed.count)
            let expectedMean = expected.reduce(0, +) / Double(expected.count)
            var product = 0.0
            var observedSquares = 0.0
            var expectedSquares = 0.0
            for (seen, wanted) in zip(observed, expected) {
                product += (seen - observedMean) * (wanted - expectedMean)
                observedSquares += (seen - observedMean) * (seen - observedMean)
                expectedSquares += (wanted - expectedMean) * (wanted - expectedMean)
            }
            guard observedSquares > 0 else { return 0 }
            return product / (observedSquares * expectedSquares).squareRoot()
        }

        /// One-component map of the block pattern.
        var auxiliaryPixels: Data {
            var map = Data(count: Self.side * Self.side)
            let block = Self.side / Self.grid
            for row in 0..<Self.side {
                for column in 0..<Self.side {
                    map[row * Self.side + column] = levels[(row / block) * Self.grid + column / block]
                }
            }
            return map
        }

        func plantFileSystemChannels(on url: URL) throws {
            try Self.setAttribute("com.macease.canary", bytes, on: url)
            try Self.setAttribute("com.macease.canary-picture", jpeg, on: url)
            try Self.setAttribute(XATTR_RESOURCEFORK_NAME, jpeg + bytes, on: url)
            let comment = try PropertyListSerialization.data(fromPropertyList: hex, format: .binary, options: 0)
            try Self.setAttribute(Self.finderComment, comment, on: url)
        }

        static func setAttribute(_ name: String, _ value: Data, on url: URL) throws {
            let status = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, value.count, 0, 0) }
            try #require(status == 0, "setxattr \(name): \(String(cString: strerror(errno)))")
        }
    }

    private static var maskedEverything: EditOverlay { EditOverlay(mark: .redaction(rect: EditCrop(), style: .solid)) }
    private static var auxiliaryTypes: [CFString] {
        [
            kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap, kCGImageAuxiliaryDataTypeDepth,
            kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypePortraitEffectsMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte,
        ]
    }

    // MARK: Photos

    @Test(arguments: [Settings.OutputMode.newFile, .replace])
    func photoKeepsNoCanaryAndKeepsSafeMetadata(mode: Settings.OutputMode) async throws {
        let canary = try Canary()
        let started = Date()
        let folder = mode == .replace ? try TestVolume.makeFolder() : try AudioSignals.temporaryFolder()
        let sources = try (0..<2).map { index in
            try Self.photo(canary, to: folder.appending(path: "canary\(index).jpg"))
        }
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
        for output in outputs {
            try Self.expectClean(output, canary: canary, label: "photo \(mode)")
            let properties = try ImageFixtures.properties(output)
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            #expect(tiff?[kCGImagePropertyTIFFMake] as? String == "Canary Camera")
            #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:01 10:00:00")
            #expect(try output.resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Canary"])
        }
        #expect(ImageFixtures.warnings(of: outcome).contains(.maskedContentDropped))
        try Self.expectNoLeftovers(
            canary, since: started, engine: engine, excluding: sources + outputs, volume: mode == .replace)
        if mode == .replace {
            let record = try #require(outcome.record)
            #expect(try await engine.history.undo(record.id) == [.restored, .restored])
            for source in sources {
                #expect(try Self.attributes(of: source)["com.macease.canary"] == canary.bytes)
            }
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
            try Self.expectClean(output, canary: canary, label: "HDR \(type.identifier)")
        }
        try Self.expectNoLeftovers(
            canary, since: started, engine: engine, excluding: [source] + outputs, volume: false)
    }

    // MARK: Videos

    @Test(arguments: [Settings.OutputMode.newFile, .replace], ["mp4", "mov"])
    func videoKeepsNoCanary(mode: Settings.OutputMode, container: String) async throws {
        let canary = try Canary()
        let started = Date()
        let folder = mode == .replace ? try TestVolume.makeFolder() : try AudioSignals.temporaryFolder()
        let source = try await Self.movie(canary, to: folder.appending(path: "canary.\(container)"))
        let engine = try ImageFixtures.engine(concurrency: 1)
        var settings = Settings()
        settings.outputMode = mode
        let edit = try Self.videoEdit(sources: [source])
        let outcome = await engine.run(
            MediaEditing.video(url: source, edit: edit, settings: settings), settings: settings
        ) { _ in }
        let outputs = try Self.outputs(of: outcome, count: 1)
        for output in outputs {
            try await Self.expectCleanMovie(output, canary: canary, label: "video \(mode) \(container)")
            #expect(try await Self.title(of: output) == "Canary title")
        }
        #expect(ImageFixtures.warnings(of: outcome).contains(.maskedContentDropped))
        try Self.expectNoLeftovers(
            canary, since: started, engine: engine, excluding: [source] + outputs, volume: mode == .replace)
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
            try await Self.expectCleanMovie(output, canary: canary, label: "joined video")
            checked.append(output)
        }
        for edit in [try Self.videoEdit(sources: [sources[0]]), joined] {
            let still = await engine.run(
                MediaEditing.frame(url: sources[0], edit: edit, outputSeconds: 0.1, settings: settings),
                settings: settings
            ) { _ in }
            for output in try Self.outputs(of: still, count: 1) {
                try Self.expectClean(output, canary: canary, label: "frame still of \(edit.sources?.count ?? 1)")
                checked.append(output)
            }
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

    // MARK: Sources

    private static func photo(_ canary: Canary, to url: URL, type: UTType = .jpeg, auxiliary: Bool = false) throws
        -> URL
    {
        let pictureText = canary.jpeg.base64EncodedString()
        let packet = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"
             xmlns:xmpGImg="http://ns.adobe.com/xap/1.0/g/img/" xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
             xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:GImage="http://ns.google.com/photos/1.0/image/"
             xmlns:canary="urn:macease:canary" GImage:Mime="image/jpeg" GImage:Data="\(pictureText)"
             canary:Blob="\(canary.bytes.base64EncodedString())">
            <xmp:Thumbnails><rdf:Alt><rdf:li rdf:parseType="Resource"><xmpGImg:format>JPEG</xmpGImg:format>
            <xmpGImg:width>\(Canary.side)</xmpGImg:width><xmpGImg:height>\(Canary.side)</xmpGImg:height>
            <xmpGImg:image>\(pictureText)</xmpGImg:image></rdf:li></rdf:Alt></xmp:Thumbnails>
            </rdf:Description></rdf:RDF></x:xmpmeta>
            """
        let metadata = try #require(
            CGImageMetadataCreateFromXMPData(Data(packet.utf8) as CFData).flatMap(CGImageMetadataCreateMutableCopy))
        for (dictionary, key, value) in [
            (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFMake, "Canary Camera"),
            (kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, "2024:05:01 10:00:00"),
        ] {
            try #require(CGImageMetadataSetValueMatchingImageProperty(metadata, dictionary, key, value as CFString))
        }
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImageAndMetadata(
            destination, canary.picture, metadata, [kCGImageDestinationEmbedThumbnail: true] as CFDictionary)
        if auxiliary {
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
        try #require(CGImageDestinationFinalize(destination))
        // Every planted channel must really be there.
        let planted = try ImageFixtures.source(url)
        try #require(CGImageSourceCreateThumbnailAtIndex(planted, 0, nil) != nil, "embedded thumbnail")
        try #require(try Data(contentsOf: url).range(of: canary.needles[4].bytes) != nil, "XMP")
        if auxiliary {
            try #require(
                CGImageSourceCopyAuxiliaryDataInfoAtIndex(planted, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil,
                "gain map")
            if type == .heic {
                try #require(
                    CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                        planted, 0, kCGImageAuxiliaryDataTypePortraitEffectsMatte) != nil, "matte")
            }
        }
        for (name, image) in try Self.decodedImages(of: url) {
            let correlation = try canary.correlation(image)
            try #require(correlation > 0.7, "the oracle must see the planted \(name): \(correlation)")
        }
        try canary.plantFileSystemChannels(on: url)
        try (url as NSURL).setResourceValue(["Canary"], forKey: .tagNamesKey)
        return url
    }

    static func movie(_ canary: Canary, to url: URL, tracks: Int = 1) async throws -> URL {
        let quickTime = url.pathExtension == "mov"
        let writer = try AVAssetWriter(outputURL: url, fileType: quickTime ? .mov : .mp4)
        let artwork = AVMutableMetadataItem()
        artwork.identifier = quickTime ? .quickTimeMetadataArtwork : .iTunesMetadataCoverArt
        artwork.dataType = kCMMetadataBaseDataType_JPEG as String
        artwork.value = canary.jpeg as NSData
        let title = AVMutableMetadataItem()
        title.identifier = quickTime ? .quickTimeMetadataTitle : .iTunesMetadataSongName
        title.value = "Canary title" as NSString
        // Links the clip to an unmasked still.
        let pairing = AVMutableMetadataItem()
        pairing.identifier = .quickTimeMetadataContentIdentifier
        pairing.value = canary.hex as NSString
        writer.metadata = tracks == 1 ? [artwork, title] + (quickTime ? [pairing] : []) : []
        let inputs = (0..<tracks).map { _ in
            AVAssetWriterInput(
                mediaType: .video,
                outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Canary.side,
                    AVVideoHeightKey: Canary.side,
                ])
        }
        let adaptors = inputs.map {
            AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: $0, sourcePixelBufferAttributes: nil)
        }
        for input in inputs { writer.add(input) }
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let frame = try Self.pixelBuffer(canary.picture)
        let frames = Int((Canary.clipSeconds * 30).rounded())
        for index in 0..<frames {
            for (input, adaptor) in zip(inputs, adaptors) {
                while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
                try #require(
                    adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
            }
        }
        for input in inputs { input.markAsFinished() }
        await writer.finishWriting()
        try #require(writer.status == .completed, "\(String(describing: writer.error))")
        if tracks == 1 {
            let items = try await AVURLAsset(url: url).load(.metadata)
            try #require(items.contains { $0.identifier == artwork.identifier }, "cover art")
            if quickTime {
                try #require(items.contains { $0.identifier == pairing.identifier }, "Live Photo pairing")
            }
        }
        try canary.plantFileSystemChannels(on: url)
        return url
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

    private static func videoEdit(sources: [URL]) throws -> VideoEdit {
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

    // MARK: Oracle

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

    /// File bytes, decodable images and attributes.
    private static func expectClean(_ url: URL, canary: Canary, label: String) throws {
        let bytes = try Data(contentsOf: url)
        for needle in canary.needles {
            #expect(bytes.range(of: needle.bytes) == nil, "\(label): file holds \(needle.name)")
        }
        for (name, image) in try decodedImages(of: url) {
            let correlation = try canary.correlation(image)
            #expect(correlation < 0.5, "\(label): \(name) correlates \(correlation)")
        }
        try expectCleanAttributes(url, canary: canary, label: label)
    }

    private static func expectCleanMovie(_ url: URL, canary: Canary, label: String) async throws {
        let bytes = try Data(contentsOf: url)
        for needle in canary.needles {
            #expect(bytes.range(of: needle.bytes) == nil, "\(label): file holds \(needle.name)")
        }
        let asset = AVURLAsset(url: url)
        var items = try await asset.load(.metadata)
        let tracks = try await asset.load(.tracks)
        for track in tracks { items += try await track.load(.metadata) }
        for item in items {
            guard let value = try await item.load(.dataValue),
                let source = CGImageSourceCreateWithData(value as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { continue }
            let correlation = try canary.correlation(image)
            #expect(correlation < 0.5, "\(label): metadata picture correlates \(correlation)")
        }
        for track in tracks where track.mediaType == .video {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(
                track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            try #require(reader.startReading())
            var frames = 0
            while let sample = output.copyNextSampleBuffer() {
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let image = try #require(
                    CIContext().createCGImage(
                        CIImage(cvPixelBuffer: buffer), from: CIImage(cvPixelBuffer: buffer).extent))
                let correlation = try canary.correlation(image)
                #expect(correlation < 0.5, "\(label): track \(track.trackID) frame \(frames) correlates \(correlation)")
                frames += 1
            }
            #expect(frames > 0, "\(label): track \(track.trackID) decoded no frames")
        }
        try expectCleanAttributes(url, canary: canary, label: label)
    }

    private static func expectCleanAttributes(_ url: URL, canary: Canary, label: String) throws {
        for (name, value) in try attributes(of: url) {
            for needle in canary.needles {
                #expect(value.range(of: needle.bytes) == nil, "\(label): attribute \(name) holds \(needle.name)")
            }
        }
        #expect(try attributes(of: url)[Canary.finderComment] == nil, "\(label): Finder comment")
    }

    /// Every image, thumbnail and auxiliary image.
    static func decodedImages(of url: URL) throws -> [(name: String, image: CGImage)] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        var images: [(String, CGImage)] = []
        for index in 0..<CGImageSourceGetCount(source) {
            if let image = CGImageSourceCreateImageAtIndex(source, index, nil) {
                images.append(("image \(index)", image))
            }
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, index, nil) {
                images.append(("thumbnail \(index)", thumbnail))
            }
            for type in auxiliaryTypes {
                guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, type) as? [CFString: Any]
                else { continue }
                let pixels = try #require(info[kCGImageAuxiliaryDataInfoData] as? Data)
                let description = try #require(info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any])
                let width = try #require(description[kCGImagePropertyWidth] as? Int)
                let height = try #require(description[kCGImagePropertyHeight] as? Int)
                let rowBytes = try #require(description[kCGImagePropertyBytesPerRow] as? Int)
                let format = description[kCGImagePropertyPixelFormat] as? OSType
                // Rows may be padded; one byte suffices.
                let step = format == kCVPixelFormatType_OneComponent8 ? 1 : max(1, rowBytes / width)
                var gray = Data(count: width * height)
                for row in 0..<height {
                    for column in 0..<width { gray[row * width + column] = pixels[row * rowBytes + column * step] }
                }
                let provider = try #require(CGDataProvider(data: gray as CFData))
                let image = try #require(
                    CGImage(
                        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
                images.append(("\(type) \(index)", image))
            }
        }
        return images
    }

    static func attributes(of url: URL) throws -> [String: Data] {
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        try #require(size >= 0)
        var names = [CChar](repeating: 0, count: size)
        try #require(listxattr(url.path, &names, size, XATTR_NOFOLLOW) == size)
        var result: [String: Data] = [:]
        for name in names.split(separator: 0).map({ String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) })
        {
            let length = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            try #require(length >= 0)
            var value = Data(count: length)
            let read = value.withUnsafeMutableBytes {
                getxattr(url.path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW)
            }
            try #require(read == length)
            result[name] = value
        }
        return result
    }

    private static func title(of url: URL) async throws -> String? {
        let items = try await AVURLAsset(url: url).load(.metadata)
        guard let item = items.first(where: { $0.commonKey == .commonKeyTitle }) else { return nil }
        return try await item.load(.stringValue)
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
