import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// AppKit's Word importer drops pictures (ADR 0109).
enum WordImages {
    static let mediaFolder = "word/media/"
    private static let defaultPixelsPerInch: CGFloat = 96
    private static let pointsPerInch: CGFloat = 72
    private static let pixelsPerPoint: CGFloat = 2
    private static let jpegQuality = 0.85
    private static let resyncWindow = 32
    private static let maximumPictures = 1_024
    private static let packageRelationships = "_rels/.rels"
    private static let defaultMainPart = "word/document.xml"
    private static let lossyTypes: Set<String> = [
        UTType.jpeg.identifier, UTType.heic.identifier, UTType.heif.identifier,
    ]

    fileprivate struct Picture {
        let paragraph: Int
        /// UTF-16, matching NSString offsets.
        let offset: Int
        let relationship: String
        let geometry: Geometry
    }

    fileprivate struct Geometry: Hashable {
        static let uncropped = CGRect(x: 0, y: 0, width: 1, height: 1)

        let size: CGSize?
        /// Visible fraction of the oriented source.
        var crop = uncropped
        /// Clockwise, in 60,000ths of a degree.
        var rotation = 0
        var flipsHorizontally = false
        var flipsVertically = false

        /// Flip, then turn; y up.
        var turn: CGAffineTransform {
            CGAffineTransform(rotationAngle: -CGFloat(rotation) / 60_000 * .pi / 180)
                .scaledBy(x: flipsHorizontally ? -1 : 1, y: flipsVertically ? -1 : 1)
        }
    }

    fileprivate struct Relationship {
        let type: String
        let target: String
        let external: Bool
    }

    private struct PictureKey: Hashable {
        let path: String
        let geometry: Geometry
    }

    /// Returns the count of pictures not kept.
    static func restore(
        into document: NSMutableAttributedString, from package: DocumentParts, fitting area: CGSize,
        retaining budget: inout FrameMemoryBudget
    ) throws -> Int {
        let parts = package.parts
        let declared = try parts[packageRelationships].map(parse)?.relationships.values.first {
            $0.type.hasSuffix("/officeDocument")
        }
        // AppKit imports this part when undeclared.
        guard let main = resolved(declared?.target ?? defaultMainPart, from: "")?.lowercased(), let body = parts[main]
        else { throw EngineError.decodeFailed("Word document part is missing") }
        let folder = (main as NSString).deletingLastPathComponent
        let relationshipsPath = folder + "/_rels/" + (main as NSString).lastPathComponent + ".rels"
        let relationships = try parts[relationshipsPath].map(parse)?.relationships ?? [:]
        let reader = try parse(body)
        guard !reader.pictures.isEmpty else { return 0 }

        let text = document.string as NSString
        var imported: [NSRange] = []
        text.enumerateSubstrings(
            in: NSRange(location: 0, length: text.length), options: [.byParagraphs, .substringNotRequired]
        ) { _, range, _, _ in imported.append(range) }
        let mapping = aligned(reader.paragraphs, imported.map(text.substring))

        var pages = PageBound(area: area)
        var decoded: [PictureKey: NSTextAttachment?] = [:]
        var omitted = 0
        var insertions: [(location: Int, attachment: NSTextAttachment)] = []
        for (index, picture) in reader.pictures.enumerated() {
            try Task.checkCancellation()
            guard index < maximumPictures, let relationship = relationships[picture.relationship],
                !relationship.external, relationship.type.hasSuffix("/image"),
                let path = resolved(relationship.target, from: folder)?.lowercased()
            else {
                omitted += 1
                continue
            }
            let key = PictureKey(path: path, geometry: picture.geometry)
            if decoded[key] == nil {
                decoded[key] = try package.contents(path).flatMap {
                    try attachment($0, geometry: picture.geometry, fitting: area, bound: pages, retaining: &budget)
                }
            }
            guard let attachment = decoded[key] ?? nil, pages.admit(attachment.bounds.size) else {
                omitted += 1
                continue
            }
            let location: Int
            if picture.paragraph < mapping.count, let target = mapping[picture.paragraph] {
                let range = imported[target]
                let expected = reader.paragraphs[picture.paragraph] as NSString
                let verified =
                    picture.offset <= range.length && picture.offset <= expected.length
                    && text.substring(with: NSRange(location: range.location, length: picture.offset))
                        == expected.substring(to: picture.offset)
                location = verified ? range.location + picture.offset : NSMaxRange(range)
            } else {
                location = imported.last.map(NSMaxRange) ?? 0
            }
            insertions.append((location, attachment))
        }
        // Reverse order keeps earlier offsets valid.
        let ordered = insertions.enumerated().sorted {
            ($0.element.location, $0.offset) > ($1.element.location, $1.offset)
        }
        for insertion in ordered {
            let location = insertion.element.location
            var attributes =
                document.length == 0
                ? [:] : document.attributes(at: min(location, document.length - 1), effectiveRange: nil)
            attributes[.attachment] = insertion.element.attachment
            document.insert(NSAttributedString(string: "\u{FFFC}", attributes: attributes), at: location)
        }
        return omitted
    }

    /// Nil when the target leaves the package.
    private static func resolved(_ target: String, from folder: String) -> String? {
        guard let decoded = target.removingPercentEncoding, !decoded.contains("://"), !decoded.contains("\\") else {
            return nil
        }
        var components = decoded.hasPrefix("/") ? [] : folder.split(separator: "/").map(String.init)
        for component in decoded.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard components.popLast() != nil else { return nil }
            default: components.append(String(component))
            }
        }
        return components.isEmpty ? nil : components.joined(separator: "/")
    }

    private static func parse(_ bytes: Data) throws -> PartReader {
        let parser = XMLParser(data: bytes)
        let reader = PartReader()
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        guard parser.parse(), !reader.declaresEntities else {
            throw EngineError.invalidInput(.malformed("Word document XML is malformed"))
        }
        return reader
    }

    /// Pairs paragraphs, resynchronising on equal text.
    private static func aligned(_ source: [String], _ imported: [String]) -> [Int?] {
        var mapping = [Int?](repeating: nil, count: source.count)
        var sourceIndex = 0
        var importedIndex = 0
        while sourceIndex < source.count, importedIndex < imported.count {
            if source[sourceIndex] == imported[importedIndex] {
                mapping[sourceIndex] = importedIndex
                sourceIndex += 1
                importedIndex += 1
                continue
            }
            var skip: (source: Int, imported: Int)?
            search: for distance in 1...resyncWindow {
                for sourceSkip in 0...distance {
                    let candidate = (source: sourceIndex + sourceSkip, imported: importedIndex + distance - sourceSkip)
                    guard candidate.source < source.count, candidate.imported < imported.count else { continue }
                    // Empty paragraphs anchor too readily.
                    if !source[candidate.source].isEmpty, source[candidate.source] == imported[candidate.imported] {
                        skip = (sourceSkip, distance - sourceSkip)
                        break search
                    }
                }
            }
            guard let skip else {
                mapping[sourceIndex] = importedIndex
                sourceIndex += 1
                importedIndex += 1
                continue
            }
            for unmatched in 0..<skip.source {
                // Unpaired paragraphs join the preceding imported one.
                mapping[sourceIndex + unmatched] = max(0, importedIndex + min(unmatched, skip.imported - 1))
            }
            sourceIndex += skip.source
            importedIndex += skip.imported
        }
        return mapping
    }

    private static func attachment(
        _ bytes: Data, geometry: Geometry, fitting area: CGSize, bound pages: PageBound,
        retaining budget: inout FrameMemoryBudget
    ) throws -> NSTextAttachment? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) > 0,
            let type = CGImageSourceGetType(source) as String?,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
        else { return nil }
        var decoding = FrameMemoryBudget()
        do {
            try decoding.reserve(source: source, index: 0)
        } catch {
            // Counted in the not-kept warning.
            return nil
        }
        let orientation =
            (properties[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:))
            ?? .up
        let oriented =
            orientation.swapsAxes
            ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let crop = geometry.crop
        let visible = CGSize(width: oriented.width * crop.width, height: oriented.height * crop.height)
        let natural =
            geometry.size
            ?? CGSize(
                width: visible.width * pointsPerInch / defaultPixelsPerInch,
                height: visible.height * pointsPerInch / defaultPixelsPerInch)
        guard visible.width >= 1, visible.height >= 1, natural.width > 0, natural.height > 0 else { return nil }
        let turned = PictureAttachment.box(natural, turn: geometry.turn)
        let scale = min(1, area.width / turned.width, area.height / turned.height)
        let shown = CGSize(width: natural.width * scale, height: natural.height * scale)
        var trial = pages
        guard trial.admit(CGSize(width: turned.width * scale, height: turned.height * scale)) else { return nil }
        // ImageIO never enlarges; charge before decoding.
        let reduction = min(
            1, max(shown.width * pixelsPerPoint / visible.width, shown.height * pixelsPerPoint / visible.height))
        guard
            (try? budget.reserve(
                width: Int((visible.width * reduction).rounded(.up)),
                height: Int((visible.height * reduction).rounded(.up)))) != nil
        else { return nil }
        let opaque = properties[kCGImagePropertyHasAlpha] as? Bool != true
        // Quartz embeds untouched JPEG data verbatim.
        if opaque, type == UTType.jpeg.identifier, orientation == .up, crop == Geometry.uncropped, reduction == 1,
            let original = CGImageSourceCreateImageAtIndex(source, 0, nil)
        {
            return PictureAttachment(picture: original, size: shown, turn: geometry.turn)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(
                1, Int((max(oriented.width, oriented.height) * reduction).rounded(.up))),
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let region = CGRect(
            x: crop.minX * CGFloat(thumbnail.width), y: crop.minY * CGFloat(thumbnail.height),
            width: crop.width * CGFloat(thumbnail.width), height: crop.height * CGFloat(thumbnail.height)
        ).integral
        guard let image = thumbnail.cropping(to: region) else { return nil }
        let lossy = opaque && lossyTypes.contains(type)
        let encoded = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                encoded, (lossy ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil)
        else { throw EngineError.encodeFailed("Document picture encoder unavailable") }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination),
            let reencoded = CGImageSourceCreateWithData(encoded, nil),
            let picture = CGImageSourceCreateImageAtIndex(reencoded, 0, nil)
        else { throw EngineError.encodeFailed("Document picture cannot be encoded") }
        return PictureAttachment(picture: picture, size: shown, turn: geometry.turn)
    }
}

/// Lower bounds on pages pictures alone need.
private struct PageBound {
    let area: CGSize
    private var coveredArea: CGFloat = 0
    /// Pictures over half a line wide stack.
    private var stacked = (pages: 1, fill: CGFloat(0))

    init(area: CGSize) { self.area = area }

    /// False once overflow is certain.
    mutating func admit(_ size: CGSize) -> Bool {
        let limit = AttributedDocument.maximumPages
        var next = stacked
        if size.width * 2 > area.width {
            next =
                next.fill + size.height > area.height
                ? (next.pages + 1, size.height) : (next.pages, next.fill + size.height)
        }
        let covered = coveredArea + size.width * size.height
        guard next.pages <= limit, covered <= area.width * area.height * CGFloat(limit) else { return false }
        stacked = next
        coveredArea = covered
        return true
    }
}

/// The PDF writer draws these itself.
final class PictureAttachment: NSTextAttachment {
    let picture: CGImage
    /// Unturned; bounds hold the turned box.
    let drawnSize: CGSize
    let turn: CGAffineTransform

    init(picture: CGImage, size: CGSize, turn: CGAffineTransform) {
        self.picture = picture
        drawnSize = size
        self.turn = turn
        super.init(data: nil, ofType: nil)
        let box = Self.box(size, turn: turn)
        // An empty image only reserves space.
        image = NSImage(size: box)
        bounds = CGRect(origin: .zero, size: box)
    }

    static func box(_ size: CGSize, turn: CGAffineTransform) -> CGSize {
        let turned = CGRect(origin: .zero, size: size).applying(turn).size
        // Quarter turns leave float residue.
        return CGSize(width: (turned.width * 1e6).rounded() / 1e6, height: (turned.height * 1e6).rounded() / 1e6)
    }

    required init?(coder: NSCoder) { nil }
}

/// Reads relationship parts and the document body.
private final class PartReader: NSObject, XMLParserDelegate {
    private static let wordNamespaces: Set<String> = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "http://purl.oclc.org/ooxml/wordprocessingml/main",
    ]
    private static let vmlNamespace = "urn:schemas-microsoft-com:vml"
    private static let pictureNamespace = "http://schemas.openxmlformats.org/drawingml/2006/picture"
    private static let drawingNamespace = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let groupNamespace = "http://schemas.microsoft.com/office/word/2010/wordprocessingGroup"
    private static let cropUnits: CGFloat = 100_000
    private static let compatibilityNamespace = "http://schemas.openxmlformats.org/markup-compatibility/2006"
    private static let emusPerPoint: CGFloat = 12_700
    private static let pointsPerUnit: [String: CGFloat] = [
        "pt": 1, "in": 72, "cm": 72 / 2.54, "mm": 72 / 25.4, "px": 0.75,
    ]

    private(set) var relationships: [String: WordImages.Relationship] = [:]
    private(set) var paragraphs: [String] = []
    private(set) var pictures: [WordImages.Picture] = []
    /// Refuses entity expansion bombs.
    private(set) var declaresEntities = false
    private var inBody = false
    private var paragraphDepth = 0
    private var runDepth = 0
    private var fallbackDepth = 0
    private var collectsText = false
    private var current = ""
    private var pendingSize: CGSize?
    private var pictureDepth = 0
    /// Recorded once the whole picture is read.
    private var pendingBlip: String?
    private var pendingCrop = WordImages.Geometry.uncropped
    private var pendingTurn = (rotation: 0, horizontal: false, vertical: false)
    private var pendingChildSize: CGSize?
    private var inPictureProperties = false
    private var groupDepth = 0
    private var inGroupProperties = false
    /// The group's child coordinate size.
    private var groupChildSize: CGSize?

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        declaresEntities = true
        parser.abortParsing()
    }

    // Text mirrors the importer; see docs/spikes.md.
    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        if namespaceURI == Self.compatibilityNamespace, elementName == "Fallback" { fallbackDepth += 1 }
        guard fallbackDepth == 0 else { return }
        let word = namespaceURI.map(Self.wordNamespaces.contains) ?? false
        let vml = namespaceURI == Self.vmlNamespace
        switch elementName {
        case "Relationship":
            guard let id = attributes["Id"], let type = attributes["Type"], let target = attributes["Target"] else {
                return
            }
            relationships[id] = WordImages.Relationship(
                type: type, target: target, external: attributes["TargetMode"] == "External")
        case "body" where word: inBody = true
        case "p" where word && inBody:
            if paragraphDepth == 0 { current = "" }
            paragraphDepth += 1
        case "r" where word: runDepth += 1
        case "t" where word && runDepth > 0: collectsText = true
        case "tab" where word && runDepth > 0: current += "\t"
        case "br" where word && runDepth > 0:
            current += Self.attribute("type", in: attributes) == "page" ? "\u{000C}" : "\u{2028}"
        case "extent":
            guard let size = Self.size(attributes) else { return }
            pendingSize = size
        case "shape" where vml, "rect" where vml:
            pendingSize = Self.attribute("style", in: attributes).flatMap(Self.vmlSize)
        case "pic" where namespaceURI == Self.pictureNamespace: pictureDepth += 1
        case "spPr" where namespaceURI == Self.pictureNamespace && pictureDepth > 0: inPictureProperties = true
        case "wgp" where namespaceURI == Self.groupNamespace: groupDepth += 1
        case "grpSpPr" where namespaceURI == Self.groupNamespace && groupDepth == 1: inGroupProperties = true
        case "xfrm" where namespaceURI == Self.drawingNamespace && inPictureProperties:
            let fullTurn = 21_600_000
            let rotation = Self.attribute("rot", in: attributes).flatMap(Int.init) ?? 0
            pendingTurn = (
                (rotation % fullTurn + fullTurn) % fullTurn, Self.flag("flipH", in: attributes),
                Self.flag("flipV", in: attributes)
            )
        case "ext" where namespaceURI == Self.drawingNamespace && inPictureProperties:
            pendingChildSize = Self.size(attributes)
        case "chExt" where namespaceURI == Self.drawingNamespace && inGroupProperties:
            groupChildSize = Self.size(attributes)
        case "srcRect" where pictureDepth > 0:
            let edge = { (name: String) in
                min(max(Self.attribute(name, in: attributes).flatMap(Double.init) ?? 0, 0), Self.cropUnits)
                    / Self.cropUnits
            }
            pendingCrop = CGRect(
                x: edge("l"), y: edge("t"), width: 1 - edge("l") - edge("r"), height: 1 - edge("t") - edge("b"))
        case "blip":
            let relationship = Self.attribute("embed", in: attributes) ?? Self.attribute("link", in: attributes)
            if pictureDepth > 0 { pendingBlip = relationship ?? "" } else { record(relationship) }
        case "imagedata" where vml: record(Self.attribute("id", in: attributes))
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if namespaceURI == Self.compatibilityNamespace, elementName == "Fallback" {
            fallbackDepth -= 1
            return
        }
        guard fallbackDepth == 0 else { return }
        if namespaceURI == Self.pictureNamespace || namespaceURI == Self.groupNamespace {
            endDrawing(elementName)
            return
        }
        guard namespaceURI.map(Self.wordNamespaces.contains) ?? false else { return }
        switch elementName {
        case "body": inBody = false
        case "p" where paragraphDepth > 0:
            paragraphDepth -= 1
            if paragraphDepth == 0 { paragraphs.append(current) }
        case "r": runDepth -= 1
        case "t": collectsText = false
        default: break
        }
    }

    private func endDrawing(_ elementName: String) {
        switch elementName {
        case "pic" where pictureDepth > 0:
            pictureDepth -= 1
            if pictureDepth == 0, let pendingBlip { record(pendingBlip) }
            pendingBlip = nil
            pendingCrop = WordImages.Geometry.uncropped
            pendingTurn = (0, false, false)
            pendingChildSize = nil
        case "spPr": inPictureProperties = false
        case "grpSpPr": inGroupProperties = false
        case "wgp" where groupDepth > 0:
            groupDepth -= 1
            if groupDepth == 0 {
                pendingSize = nil
                groupChildSize = nil
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collectsText { current += string }
    }

    /// Missing ids still count toward the warning.
    private func record(_ relationship: String?) {
        guard inBody else { return }
        var size = pendingSize
        if groupDepth > 0, let child = pendingChildSize {
            // Group children scale with the group.
            size =
                if let group = pendingSize, let groupChildSize, groupChildSize.width > 0, groupChildSize.height > 0 {
                    CGSize(
                        width: child.width * group.width / groupChildSize.width,
                        height: child.height * group.height / groupChildSize.height)
                } else {
                    child
                }
        }
        pictures.append(
            WordImages.Picture(
                paragraph: paragraphs.count, offset: paragraphDepth > 0 ? current.utf16.count : 0,
                relationship: relationship ?? "",
                geometry: WordImages.Geometry(
                    size: size, crop: pendingCrop, rotation: pendingTurn.rotation,
                    flipsHorizontally: pendingTurn.horizontal, flipsVertically: pendingTurn.vertical)))
        if groupDepth == 0 { pendingSize = nil }
    }

    /// DrawingML sizes, in points.
    private static func size(_ attributes: [String: String]) -> CGSize? {
        guard let width = attribute("cx", in: attributes).flatMap(Double.init),
            let height = attribute("cy", in: attributes).flatMap(Double.init)
        else { return nil }
        return CGSize(width: CGFloat(width) / emusPerPoint, height: CGFloat(height) / emusPerPoint)
    }

    private static func flag(_ name: String, in attributes: [String: String]) -> Bool {
        ["1", "true", "on"].contains(attribute(name, in: attributes))
    }

    /// Attribute keys keep their document's prefix.
    private static func attribute(_ localName: String, in attributes: [String: String]) -> String? {
        attributes.first { $0.key == localName || $0.key.hasSuffix(":" + localName) }?.value
    }

    /// VML styles carry CSS lengths.
    private static func vmlSize(_ style: String) -> CGSize? {
        var lengths: [String: CGFloat] = [:]
        for declaration in style.split(separator: ";") {
            let pair = declaration.split(separator: ":", maxSplits: 1).map {
                $0.trimmingCharacters(in: .whitespaces).lowercased()
            }
            guard pair.count == 2, let unit = pointsPerUnit.keys.first(where: { pair[1].hasSuffix($0) }),
                let scale = pointsPerUnit[unit], let value = Double(pair[1].dropLast(unit.count))
            else { continue }
            lengths[pair[0]] = CGFloat(value) * scale
        }
        guard let width = lengths["width"], let height = lengths["height"] else { return nil }
        return CGSize(width: width, height: height)
    }
}
