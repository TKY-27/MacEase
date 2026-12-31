import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Metadata filtering, stripping and orientation-only rotation.
enum ImageMetadata {
    private static let iptcPrefixes: Set<String> = ["dc", "photoshop", "Iptc4xmpCore", "Iptc4xmpExt"]
    private static let exifPrefixes: Set<String> = ["exif", "exifEX", "aux", "tiff"]
    /// Layout tags every field selection keeps.
    private static let layoutTags: Set<String> = [
        "tiff:Orientation", "tiff:XResolution", "tiff:YResolution", "tiff:ResolutionUnit",
    ]
    private static let rasterTags: Set<String> = [
        "tiff:ImageWidth", "tiff:ImageLength", "tiff:TileWidth", "tiff:TileLength",
        "tiff:PhotometricInterpretation", "tiff:Compression",
        "exif:PixelXDimension", "exif:PixelYDimension", "exif:ColorSpace",
    ]
    private static var makerDictionaries: [CFString] {
        [
            kCGImagePropertyMakerAppleDictionary, kCGImagePropertyMakerCanonDictionary,
            kCGImagePropertyMakerNikonDictionary, kCGImagePropertyMakerMinoltaDictionary,
            kCGImagePropertyMakerFujiDictionary, kCGImagePropertyMakerOlympusDictionary,
            kCGImagePropertyMakerPentaxDictionary,
        ]
    }
    private static var pngTextKeys: [CFString] {
        [
            kCGImagePropertyPNGTitle, kCGImagePropertyPNGAuthor, kCGImagePropertyPNGCopyright,
            kCGImagePropertyPNGComment, kCGImagePropertyPNGDescription, kCGImagePropertyPNGDisclaimer,
            kCGImagePropertyPNGCreationTime, kCGImagePropertyPNGModificationTime, kCGImagePropertyPNGSoftware,
            kCGImagePropertyPNGSource, kCGImagePropertyPNGWarning,
        ]
    }

    /// `nil` for tags no field selection removes.
    static func field(ofTagAt path: String) -> MetadataField? {
        guard !layoutTags.contains(path) else { return nil }
        let prefix = String(path.prefix { $0 != ":" })
        if prefix == "iio" { return nil }
        if path.hasPrefix("exif:GPS") { return .gps }
        if path == "exif:UserComment" { return .comments }
        if exifPrefixes.contains(prefix) { return .exif }
        if iptcPrefixes.contains(prefix) { return .iptc }
        return .xmp
    }

    static func filtered(_ metadata: CGImageMetadata?, removing fields: Set<MetadataField>) -> CGImageMetadata? {
        guard let metadata else { return nil }
        let tags = topLevelTags(of: metadata)
        func remove(_ path: String) -> Bool { field(ofTagAt: path).map(fields.contains) ?? false }
        // Copies keep maker notes, which lack tags.
        if !fields.contains(.makerNotes), let copy = CGImageMetadataCreateMutableCopy(metadata) {
            for (path, _) in tags where remove(path) { CGImageMetadataRemoveTagWithPath(copy, nil, path as CFString) }
            return copy
        }
        let result = CGImageMetadataCreateMutable()
        for (path, tag) in tags where !remove(path) {
            CGImageMetadataSetTagWithPath(result, nil, path as CFString, tag)
        }
        return result
    }

    static func appleCalibration(in source: CGImageSource, at index: Int) -> [String: NSNumber] {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        return appleCalibration(in: properties)
    }

    static func appleCalibration(in properties: [CFString: Any]) -> [String: NSNumber] {
        guard let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any] else { return [:] }
        // Apple gain and headroom calibrate HDR.
        var calibration: [String: NSNumber] = [:]
        for key in ["33", "48"] {
            if let value = maker[key] as? NSNumber, value.doubleValue.isFinite { calibration[key] = value }
        }
        return calibration
    }

    static func presentFields(_ metadata: CGImageMetadata?, properties: [CFString: Any] = [:]) -> Set<MetadataField> {
        var fields = Set<MetadataField>()
        let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any] ?? [:]
        let calibrationOnly = !maker.isEmpty && maker.count == appleCalibration(in: properties).count
        if let metadata {
            for (path, tag) in topLevelTags(of: metadata) {
                // ImageIO synthesizes raster description tags.
                guard !rasterTags.contains(path),
                    !(calibrationOnly && path == "exif:MakerNote"),
                    let field = field(ofTagAt: path), let value = CGImageMetadataTagCopyValue(tag),
                    hasContent(value)
                else { continue }
                switch field {
                case .gps, .comments, .makerNotes, .exif: fields.insert(.exif)
                case .iptc, .xmp: fields.insert(field)
                }
            }
        }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let descriptiveExif = exif.filter {
            ![kCGImagePropertyExifPixelXDimension, kCGImagePropertyExifPixelYDimension, kCGImagePropertyExifColorSpace]
                .contains($0.key) && !(calibrationOnly && $0.key == kCGImagePropertyExifMakerNote)
        }
        if hasContent(descriptiveExif) { fields.insert(.exif) }
        let exifDictionaries = [kCGImagePropertyGPSDictionary] + makerDictionaries
        for key in exifDictionaries where !(calibrationOnly && key == kCGImagePropertyMakerAppleDictionary) {
            if properties[key].map(hasContent) == true { fields.insert(.exif) }
        }
        if let png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any],
            pngTextKeys.contains(where: { png[$0].map(hasContent) == true })
        {
            fields.insert(.comments)
        }
        if properties[kCGImagePropertyIPTCDictionary].map(hasContent) == true { fields.insert(.iptc) }
        return fields
    }

    private static func hasContent(_ value: Any) -> Bool {
        if CFGetTypeID(value as CFTypeRef) == CGImageMetadataTagGetTypeID(),
            case let tag as CGImageMetadataTag = value
        {
            return CGImageMetadataTagCopyValue(tag).map(hasContent) == true
        }
        if let text = value as? String { return !text.isEmpty }
        if let values = value as? [Any] { return values.contains(where: hasContent) }
        if let values = value as? [String: Any] { return values.values.contains(where: hasContent) }
        return value is NSNumber || (value as? Data)?.isEmpty == false
    }

    private static func topLevelTags(of metadata: CGImageMetadata) -> [(String, CGImageMetadataTag)] {
        var tags: [(String, CGImageMetadataTag)] = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, tag in
            tags.append((path as String, tag))
            return true
        }
        return tags
    }

    /// Compression supplies no explicit field selection.
    static func strip(
        _ url: URL, fields selection: Set<MetadataField>?, context: ItemContext, copyIfClean: Bool = false
    ) async throws
        -> ItemResult
    {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
            let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else {
            let reader = try FileHandle(forReadingFrom: url)
            defer { try? reader.close() }
            guard SVGRenderer.isSVG(try reader.read(upToCount: SVGRenderer.sniffLength) ?? Data()) else {
                throw EngineError.decodeFailed(url.lastPathComponent)
            }
            return .skipped(.nothingToRemove)
        }
        let count = CGImageSourceGetCount(source)
        let primary = CGImageSourceGetPrimaryImageIndex(source)
        let metadata = CGImageSourceCopyMetadataAtIndex(source, primary, nil)
        let fields = selection ?? Set(MetadataField.allCases)
        let removable = try (0..<count).contains { index in
            try Task.checkCancellation()
            let pageMetadata = CGImageSourceCopyMetadataAtIndex(source, index, nil)
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            if selection == nil { return !presentFields(pageMetadata, properties: properties).isEmpty }
            let hasMakerNotes = makerDictionaries.contains { properties[$0] != nil }
            let hasSelectedTags = pageMetadata.map { topLevelTags(of: $0) }?.contains { path, _ in
                field(ofTagAt: path).map(fields.contains) ?? false
            }
            return hasSelectedTags == true || (fields.contains(.makerNotes) && hasMakerNotes)
        }
        guard removable else {
            guard copyIfClean else { return .skipped(.nothingToRemove) }
            let staged = try context.stagingURL(for: url, name: url.lastPathComponent)
            try FileManager.default.copyItem(at: url, to: staged)
            return .replace(original: url, output: StagedFile(url: staged, name: url.lastPathComponent, check: .image))
        }
        let gainMaps = try ImageGainMap.read(source, at: primary)
        let hasAppleMap = gainMaps.contains { $0.type == kCGImageAuxiliaryDataTypeHDRGainMap }
        let losesCalibration = hasAppleMap && fields.contains(.makerNotes)
        let copiesJPEG = type.conforms(to: .jpeg) && !losesCalibration
        let rewritesPixels =
            (count == 1 && type.conforms(to: .png))
            || (type.conforms(to: .tiff) && !type.conforms(to: .rawImage))
        guard selection != nil || copiesJPEG || rewritesPixels else { return .skipped(.nothingToRemove) }
        if losesCalibration, context.settings.outputMode == .replace { throw EngineError.imageHDRUnsupported }
        let staged = try context.stagingURL(for: url, name: url.lastPathComponent)
        var output = StagedFile(url: staged, name: url.lastPathComponent, check: .image)
        if copiesJPEG {
            try copy(source, to: staged, type: type, metadata: filtered(metadata, removing: fields))
            guard let written = CGImageSourceCreateWithURL(staged as CFURL, nil) else {
                throw EngineError.imageGainMapUnsupported
            }
            try ImageGainMap.verify(
                gainMaps, in: written, appleCalibration: hasAppleMap ? appleCalibration(in: source, at: primary) : [:])
        } else if rewritesPixels {
            try rewrite(source, to: staged, type: type, removing: fields)
        } else {
            let loaded = try await ImageDocument.load(url)
            guard let format = loaded.format else { return .skipped(.nothingToRemove) }
            let document = try ImageOutput.prepared(
                loaded, as: format, context: context, preservesGainMaps: !losesCalibration)
            if document.toneMapsHDR {
                output = StagedFile(url: staged, name: url.lastPathComponent, check: .sdrImage)
            }
            var options = ImageOutput.defaultOptions(for: document, format: format, settings: context.settings.image)
            let adjusted =
                document.toneMapsHDR ? try ImageSDR.metadataForSDR(metadata, image: document.first) : metadata
            options.metadata = filtered(adjusted, removing: fields)
            let keptCount = try ImageOutput.keptFrameCount(of: document, for: format)
            if document.isAnimated, keptCount > 1 {
                try await ImageEncoder.encodeStreaming(
                    frameCount: keptCount, as: format, options: options, to: staged
                ) { index in try document.frame(at: index) }
            } else {
                let frames = Array(document.frames.prefix(keptCount))
                try ImageEncoder.encode(frames, as: format, options: options).write(to: staged)
            }
        }
        return .replace(original: url, output: output)
    }

    /// Copies compressed JPEG data untouched.
    private static func copy(_ source: CGImageSource, to url: URL, type: UTType, metadata: CGImageMetadata?) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw EngineError.encodeFailed(type.identifier) }
        var options: [CFString: Any] = [kCGImageDestinationMergeMetadata: false]
        options[kCGImageDestinationMetadata] = metadata ?? CGImageMetadataCreateMutable()
        var error: Unmanaged<CFError>?
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
            throw EngineError.encodeFailed(error.map { "\($0.takeRetainedValue())" } ?? "metadata copy")
        }
    }

    private static func rewrite(
        _ source: CGImageSource, to url: URL, type: UTType, removing fields: Set<MetadataField>
    ) throws {
        let count = CGImageSourceGetCount(source)
        var budget = count == 1 ? FrameMemoryBudget.renderedPage : .retainedImages
        for index in 0..<count {
            try Task.checkCancellation()
            try budget.reserve(source: source, index: index)
        }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, count, nil)
        else { throw EngineError.encodeFailed(type.identifier) }
        var actualBudget = count == 1 ? FrameMemoryBudget.renderedPage : .retainedImages
        for index in 0..<count {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
                    throw EngineError.decodeFailed(type.identifier)
                }
                try actualBudget.reserve(image)
                let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil)
                CGImageDestinationAddImageAndMetadata(destination, image, filtered(metadata, removing: fields), nil)
            }
        }
        guard CGImageDestinationFinalize(destination) else { throw EngineError.encodeFailed(type.identifier) }
    }

    static func rotateLosslessly(_ url: URL, quarterTurns: Int, context: ItemContext) throws -> ItemResult? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .jpeg),
            CGImageSourceGetCount(source) == 1
        else { return nil }
        guard try ImageGainMap.read(source, at: 0).isEmpty else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let current = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let rotated = Orientation.rotating(current, clockwiseQuarterTurns: quarterTurns)
        let metadata = CGImageMetadataCreateMutable()
        guard
            CGImageMetadataSetValueMatchingImageProperty(
                metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, rotated as CFNumber)
        else { throw EngineError.encodeFailed("JPEG orientation") }
        let staged = try context.stagingURL(for: url, name: url.lastPathComponent)
        try copy(source, to: staged, type: type, metadata: metadata)
        return .replace(original: url, output: StagedFile(url: staged, name: url.lastPathComponent, check: .image))
    }
}

/// EXIF orientations as stored-to-displayed matrices.
enum Orientation {
    /// Indexed by EXIF value minus one.
    private static let matrices: [[Int]] = [
        [1, 0, 0, 1], [-1, 0, 0, 1], [-1, 0, 0, -1], [1, 0, 0, -1],
        [0, 1, 1, 0], [0, -1, 1, 0], [0, -1, -1, 0], [0, 1, -1, 0],
    ]
    private static let quarterTurn = [0, -1, 1, 0]

    static func rotating(_ orientation: UInt32, clockwiseQuarterTurns turns: Int) -> UInt32 {
        let start = (1...8).contains(orientation) ? Int(orientation) - 1 : 0
        var matrix = matrices[start]
        for _ in 0..<(((turns % 4) + 4) % 4) { matrix = multiply(quarterTurn, matrix) }
        return UInt32((matrices.firstIndex(of: matrix) ?? 0) + 1)
    }

    private static func multiply(_ left: [Int], _ right: [Int]) -> [Int] {
        [
            left[0] * right[0] + left[1] * right[2], left[0] * right[1] + left[1] * right[3],
            left[2] * right[0] + left[3] * right[2], left[2] * right[1] + left[3] * right[3],
        ]
    }
}
