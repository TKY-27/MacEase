import AVFoundation
import ImageIO

/// What masked outputs may inherit (ADR 0103).
enum MaskedOutput {
    /// One schema's listed XMP properties.
    struct Schema {
        let namespace: String
        let prefix: String
        let fields: [String: InheritedValue]
    }

    /// Everything else is dropped.
    static let photoSchemas = [
        Schema(
            namespace: kCGImageMetadataNamespaceTIFF as String, prefix: "tiff",
            fields: [
                "Make": .text, "Model": .text, "Orientation": .whole(1...8), "DateTime": .date,
                "ImageWidth": .whole(1...1_000_000), "ImageLength": .whole(1...1_000_000),
                "XResolution": .ratio, "YResolution": .ratio, "ResolutionUnit": .whole(1...3),
            ]),
        Schema(
            namespace: kCGImageMetadataNamespaceExif as String, prefix: "exif",
            fields: [
                "DateTimeOriginal": .date, "DateTimeDigitized": .date, "OffsetTime": .zone,
                "OffsetTimeOriginal": .zone, "OffsetTimeDigitized": .zone, "SubsecTime": .digits,
                "SubsecTimeOriginal": .digits, "SubsecTimeDigitized": .digits,
                "PixelXDimension": .whole(1...1_000_000), "PixelYDimension": .whole(1...1_000_000),
                "ColorSpace": .whole(0...65_535), "ExposureTime": .ratio, "FNumber": .ratio,
                "ISOSpeedRatings": .wholeList(0...10_000_000), "FocalLength": .ratio,
                "FocalLenIn35mmFilm": .whole(0...65_535), "Flash": .flash, "MeteringMode": .whole(0...255),
                "WhiteBalance": .whole(0...1), "ExposureBiasValue": .signedRatio, "ExposureProgram": .whole(0...8),
                // Unmasked editor saves keep GPS too.
                "GPSLatitude": .coordinate, "GPSLongitude": .coordinate, "GPSLatitudeRef": .choice(["N", "S"]),
                "GPSLongitudeRef": .choice(["E", "W"]), "GPSAltitude": .ratio, "GPSAltitudeRef": .whole(0...1),
                "GPSTimeStamp": .date, "GPSHPositioningError": .ratio,
            ]),
        Schema(
            namespace: kCGImageMetadataNamespaceExifEX as String, prefix: "exifEX",
            fields: ["LensMake": .text, "LensModel": .text, "PhotographicSensitivity": .whole(0...10_000_000)]),
        Schema(
            namespace: kCGImageMetadataNamespaceXMPBasic as String, prefix: "xmp",
            fields: ["CreateDate": .date, "ModifyDate": .date]),
        // ImageIO reads EXIF capture dates as this.
        Schema(
            namespace: kCGImageMetadataNamespacePhotoshop as String, prefix: "photoshop",
            fields: ["DateCreated": .date, "ICCProfile": .choice(Set(ImageSDR.profileNames.values))]),
    ]

    /// One value per field; never encoder identity.
    static let videoFields: [(aliases: [AVMetadataIdentifier], value: InheritedValue)] = [
        ([.commonIdentifierCreationDate, .quickTimeMetadataCreationDate, .quickTimeUserDataCreationDate], .date),
        ([.commonIdentifierMake, .quickTimeMetadataMake, .quickTimeUserDataMake], .text),
        ([.commonIdentifierModel, .quickTimeMetadataModel, .quickTimeUserDataModel], .text),
        (
            [.commonIdentifierLocation, .quickTimeMetadataLocationISO6709, .quickTimeUserDataLocationISO6709],
            .location
        ),
    ]

    /// Shared short-text bytes per output.
    static let textBudget = 256

    /// Narrowest first, with system profiles.
    private static var colorSpaces: [CFString] {
        [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998]
    }

    /// Profiles equal to these hold nothing foreign.
    private static var systemSpaces: [CFString] {
        colorSpaces + [
            CGColorSpace.linearSRGB, CGColorSpace.extendedSRGB, CGColorSpace.extendedLinearSRGB,
            CGColorSpace.linearDisplayP3, CGColorSpace.extendedDisplayP3, CGColorSpace.extendedLinearDisplayP3,
            CGColorSpace.genericGrayGamma2_2, CGColorSpace.linearGray, CGColorSpace.extendedGray,
            CGColorSpace.itur_709, CGColorSpace.itur_2020,
        ]
    }

    /// Replaces profiles the system did not make.
    static func colorSpace(replacing source: CGColorSpace?) throws -> CGColorSpace? {
        guard let source, let profile = source.copyICCData() as Data?,
            !systemSpaces.contains(where: { CGColorSpace(name: $0)?.copyICCData() as Data? == profile })
        else { return nil }
        var name = CGColorSpace.sRGB
        // Other models render as sRGB anyway.
        if source.model == .rgb, let primaries = chromaticities(of: source) {
            name =
                colorSpaces.first { candidate in
                    guard let space = CGColorSpace(name: candidate), let corners = chromaticities(of: space) else {
                        return false
                    }
                    return primaries.allSatisfy { contains(corners, $0) }
                } ?? CGColorSpace.displayP3
        }
        guard let space = CGColorSpace(name: name) else { throw EngineError.encodeFailed("masked colour space") }
        return space
    }

    private static func chromaticities(of space: CGColorSpace) -> [SIMD2<Double>]? {
        guard let xyz = CGColorSpace(name: CGColorSpace.genericXYZ) else { return nil }
        let primaries: [[CGFloat]] = [[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1]]
        let corners = primaries.compactMap { primary -> SIMD2<Double>? in
            guard
                let components = CGColor(colorSpace: space, components: primary)?
                    .converted(to: xyz, intent: .relativeColorimetric, options: nil)?.components,
                components.count >= 3, components[0] + components[1] + components[2] > 0
            else { return nil }
            let sum = components[0] + components[1] + components[2]
            return SIMD2(Double(components[0] / sum), Double(components[1] / sum))
        }
        return corners.count == 3 ? corners : nil
    }

    /// Point in triangle, allowing profile rounding.
    private static func contains(_ corners: [SIMD2<Double>], _ point: SIMD2<Double>) -> Bool {
        let tolerance = 0.002
        func side(_ start: SIMD2<Double>, _ end: SIMD2<Double>) -> Double {
            let edge = end - start
            let offset = point - start
            return (edge.x * offset.y - edge.y * offset.x) / (edge.x * edge.x + edge.y * edge.y).squareRoot()
        }
        let sides = [side(corners[0], corners[1]), side(corners[1], corners[2]), side(corners[2], corners[0])]
        return sides.allSatisfy { $0 >= -tolerance } || sides.allSatisfy { $0 <= tolerance }
    }

    static func hides(_ overlays: some Sequence<EditOverlay>) -> Bool {
        overlays.contains { !$0.isAnnotation }
    }

    /// Rebuilds listed tags from parsed values.
    static func metadata(_ metadata: CGImageMetadata?) -> CGImageMetadata? {
        metadata.map { rebuilt($0).kept }
    }

    static func withholds(_ metadata: CGImageMetadata?) -> Bool {
        metadata.map { rebuilt($0).withheld } ?? false
    }

    private static func rebuilt(_ metadata: CGImageMetadata) -> (kept: CGImageMetadata, withheld: Bool) {
        let kept = CGImageMetadataCreateMutable()
        var withheld = false
        var budget = textBudget
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
            // ImageIO bookkeeping, not inherited content.
            guard CGImageMetadataTagCopyPrefix(tag) as String? != "iio" else { return true }
            if let listed = listed(tag, budget: &budget),
                CGImageMetadataSetTagWithPath(kept, nil, listed.path, listed.tag)
            {
                return true
            }
            withheld = true
            return true
        }
        return (kept, withheld)
    }

    private static func listed(_ tag: CGImageMetadataTag, budget: inout Int)
        -> (path: CFString, tag: CGImageMetadataTag)?
    {
        guard let namespace = CGImageMetadataTagCopyNamespace(tag) as String?,
            let name = CGImageMetadataTagCopyName(tag) as String?,
            let schema = photoSchemas.first(where: { $0.namespace == namespace }),
            let field = schema.fields[name], let value = CGImageMetadataTagCopyValue(tag),
            let (type, rebuilt) = field.rebuilt(value, type: CGImageMetadataTagGetType(tag)),
            let copy = CGImageMetadataTagCreate(
                schema.namespace as CFString, schema.prefix as CFString, name as CFString, type, rebuilt)
        else { return nil }
        if case .text = field, let text = rebuilt as? String {
            guard text.utf8.count <= budget else { return nil }
            budget -= text.utf8.count
        }
        return ("\(schema.prefix):\(name)" as CFString, copy)
    }

    /// Rebuilt scopes of one output, fields once.
    static func items(_ scopes: [[AVMetadataItem]]) async throws -> [[AVMetadataItem]] {
        var inherited: Set<Int> = []
        var budget = textBudget
        var kept: [[AVMetadataItem]] = []
        for items in scopes {
            var scope: [AVMetadataItem] = []
            for entry in items {
                guard let identifier = entry.identifier,
                    let field = videoFields.firstIndex(where: { $0.aliases.contains(identifier) }),
                    !inherited.contains(field), let text = try await entry.load(.value) as? String,
                    let value = videoFields[field].value.text(text)
                else { continue }
                if case .text = videoFields[field].value {
                    guard value.utf8.count <= budget else { continue }
                    budget -= value.utf8.count
                }
                inherited.insert(field)
                let copy = AVMutableMetadataItem()
                copy.identifier = identifier
                copy.dataType = kCMMetadataBaseDataType_UTF8 as String
                copy.value = value as NSString
                scope.append(copy)
            }
            kept.append(scope)
        }
        return kept
    }
}

extension StagedFile {
    var hidingSourceContent: StagedFile {
        StagedFile(url: url, name: name, check: check, hidesSourceContent: true)
    }
}

extension ItemResult {
    /// Commits without the source's file metadata.
    var hidingSourceContent: ItemResult {
        switch self {
        case .replace(let original, let output):
            .replace(original: original, output: output.hidingSourceContent)
        case .derived(let original, let outputs):
            .derived(nextTo: original, outputs: outputs.map(\.hidingSourceContent))
        case .groupedDerived(let destination, let sources, let output):
            .groupedDerived(destination: destination, sources: sources, output: output.hidingSourceContent)
        case .created(let directory, let outputs):
            .created(in: directory, outputs: outputs.map(\.hidingSourceContent))
        case .exported(let source, let stamp, let destination, let outputs, let preservingAttributes):
            .exported(
                from: source, stamp: stamp, to: destination, outputs: outputs.map(\.hidingSourceContent),
                preservingAttributes: preservingAttributes)
        // No staged output to mark.
        case .organize, .hatchExtraction, .rename, .text, .trash, .trashDuplicates, .skipped:
            self
        }
    }
}
