import AVFoundation
import ImageIO

/// What masked outputs may inherit (ADR 0103).
enum MaskedOutput {
    /// Capture scalars, dates, places and captions.
    private static let keptNamespaces: Set<String> = [
        "tiff", "exif", "exifEX", "aux", "dc", "photoshop", "Iptc4xmpCore",
    ]
    /// The basic schema also holds thumbnails.
    private static let keptBasicTags: Set<String> = [
        "xmp:CreateDate", "xmp:ModifyDate", "xmp:MetadataDate", "xmp:CreatorTool", "xmp:Rating", "xmp:Label",
    ]

    static func hides(_ overlays: some Sequence<EditOverlay>) -> Bool {
        overlays.contains { !$0.isAnnotation }
    }

    /// A fresh copy leaves maker notes behind.
    static func metadata(_ metadata: CGImageMetadata?) -> CGImageMetadata? {
        guard let metadata else { return nil }
        let kept = CGImageMetadataCreateMutable()
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, tag in
            if keeps(path as String) { CGImageMetadataSetTagWithPath(kept, nil, path, tag) }
            return true
        }
        return kept
    }

    static func withholds(_ metadata: CGImageMetadata?) -> Bool {
        guard let metadata else { return false }
        var withheld = false
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, _ in
            withheld = !keeps(path as String)
            return !withheld
        }
        return withheld
    }

    private static func keeps(_ path: String) -> Bool {
        keptNamespaces.contains(String(path.prefix { $0 != ":" })) || keptBasicTags.contains(path)
    }

    /// Artwork and binary items may be pictures.
    static func items(_ items: [AVMetadataItem]) async throws -> [AVMetadataItem] {
        var kept: [AVMetadataItem] = []
        // Pairing would revive the unmasked still.
        for entry in items where entry.identifier != .quickTimeMetadataContentIdentifier {
            let value = try await entry.load(.value)
            if value is NSString || value is NSNumber || value is NSDate { kept.append(entry) }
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
