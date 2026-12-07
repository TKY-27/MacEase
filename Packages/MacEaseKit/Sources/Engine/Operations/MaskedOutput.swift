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
            fields: ["DateCreated": .date, "ICCProfile": .text]),
    ]

    /// Encoder identity is never inherited.
    static let videoFields: [AVMetadataIdentifier: InheritedValue] = [
        .commonIdentifierCreationDate: .date, .quickTimeMetadataCreationDate: .date,
        .quickTimeUserDataCreationDate: .date,
        .commonIdentifierMake: .text, .quickTimeMetadataMake: .text, .quickTimeUserDataMake: .text,
        .commonIdentifierModel: .text, .quickTimeMetadataModel: .text, .quickTimeUserDataModel: .text,
        .commonIdentifierLocation: .location, .quickTimeMetadataLocationISO6709: .location,
        .quickTimeUserDataLocationISO6709: .location,
    ]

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
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
            // ImageIO bookkeeping, not inherited content.
            guard CGImageMetadataTagCopyPrefix(tag) as String? != "iio" else { return true }
            if let listed = listed(tag) {
                CGImageMetadataSetTagWithPath(kept, nil, listed.path, listed.tag)
            } else {
                withheld = true
            }
            return true
        }
        return (kept, withheld)
    }

    private static func listed(_ tag: CGImageMetadataTag) -> (path: CFString, tag: CGImageMetadataTag)? {
        guard let namespace = CGImageMetadataTagCopyNamespace(tag) as String?,
            let name = CGImageMetadataTagCopyName(tag) as String?,
            let schema = photoSchemas.first(where: { $0.namespace == namespace }),
            let field = schema.fields[name], let value = CGImageMetadataTagCopyValue(tag),
            let (type, rebuilt) = field.rebuilt(value, type: CGImageMetadataTagGetType(tag)),
            let copy = CGImageMetadataTagCreate(
                schema.namespace as CFString, schema.prefix as CFString, name as CFString, type, rebuilt)
        else { return nil }
        return ("\(schema.prefix):\(name)" as CFString, copy)
    }

    /// One rebuilt item per listed identifier.
    static func items(_ items: [AVMetadataItem]) async throws -> [AVMetadataItem] {
        var kept: [AVMetadataItem] = []
        for entry in items {
            guard let identifier = entry.identifier, let field = videoFields[identifier],
                !kept.contains(where: { $0.identifier == identifier }),
                let text = try await entry.load(.value) as? String, let value = field.text(text)
            else { continue }
            let copy = AVMutableMetadataItem()
            copy.identifier = identifier
            copy.dataType = kCMMetadataBaseDataType_UTF8 as String
            copy.value = value as NSString
            kept.append(copy)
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
        default:
            self
        }
    }
}
