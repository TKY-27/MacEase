import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Engine

/// Masked outputs inherit only listed, bounded metadata.
@Suite(TestTemporaryFolders(), .serialized) struct MaskedMetadataPropertyTests {
    private static let seed: UInt64 = 0x6D61_736B
    /// Worst-case XMP packet.
    private static let photoBound = 8_192
    /// Listed values at their longest (ADR 0103).
    private static let photoValueBound = 873
    /// Make, model and lens texts together.
    private static let shortTextBound = 256
    /// Date 35, place 47, short text 256.
    private static let videoBound = 338
    private static let otherSchemas: [(prefix: String, namespace: String)] = [
        ("dc", kCGImageMetadataNamespaceDublinCore as String),
        ("Iptc4xmpCore", kCGImageMetadataNamespaceIPTCCore as String),
        ("aux", kCGImageMetadataNamespaceExifAux as String), ("canary", "urn:macease:canary"),
    ]
    private static let droppedNames = [
        "UserComment", "UnknownOriginal", "DocumentAncestors", "description", "title", "subject", "CreatorTool",
        "Label", "Rating", "MakerNote", "ImageDescription", "Artist", "Copyright", "Software", "DocumentID",
        "OriginalDocumentID", "Thumbnails", "Headline", "SerialNumber", "Instructions",
    ]
    private static let droppedItems: [AVMetadataIdentifier] = [
        .quickTimeMetadataTitle, .quickTimeMetadataDescription, .quickTimeMetadataArtwork,
        .quickTimeMetadataAuthor, .quickTimeMetadataComment, .quickTimeMetadataContentIdentifier,
        .quickTimeUserDataComment, .quickTimeUserDataInformation, .iTunesMetadataUserComment,
        .iTunesMetadataDescription, .iTunesMetadataCoverArt, .commonIdentifierTitle, .commonIdentifierDescription,
    ]

    /// Texts a probe passed as names.
    private static let notNames = [
        "private/original.jpg", "  /Users/someone/Pictures/original.jpg  ", "mailto:someone@example.com",
        "/\u{FE0F}Users/someone/original.jpg", "Users/\u{FE0F}someone", "a/b/c", "~/original", "e\u{301}\u{301}",
        "Canon\u{115F}EOS", "Canon\u{200B}EOS", "data:image/jpeg;base64", "Canon\\EOS",
        String(repeating: "A", count: 65),
    ]

    @Test func shortTextIsAName() {
        for text in Self.notNames {
            #expect(InheritedValue.text.text(text) == nil, "\(text.debugDescription) passed as a name")
        }
        let names = [
            "Canon": "Canon", "  EOS 5D Mark IV ": "EOS 5D Mark IV", "EF24-105mm f/4L IS USM": "EF24-105mm f/4L IS USM",
            "iPhone 15 Pro back triple camera 6.86mm f/1.78": "iPhone 15 Pro back triple camera 6.86mm f/1.78",
            "Leica Q (Typ 116)": "Leica Q (Typ 116)", "ソニー α7 IV": "ソニー α7 IV", "Cafe\u{301}": "Caf\u{E9}",
            "AF-S DX 18-55mm f/3.5-5.6G": "AF-S DX 18-55mm f/3.5-5.6G", "Smith & Co.": "Smith & Co.",
        ]
        for (text, name) in names {
            // Scalars, since String equality ignores normalisation.
            let kept = InheritedValue.text.text(text).map { Array($0.unicodeScalars) }
            #expect(kept == Array(name.unicodeScalars), "\(text.debugDescription) is a name")
        }
    }

    // MARK: Photos

    @Test func inheritedPhotoMetadataIsListedValidAndBounded() throws {
        var random = SeededRandom(seed: Self.seed)
        var survivors = 0
        for index in 0..<800 {
            let source = Self.photoMetadata(using: &random)
            let kept = try #require(MaskedOutput.metadata(source))
            survivors += try Self.expectListed(kept, label: "seed \(Self.seed) case \(index)")
        }
        // Some generated fields must survive.
        #expect(survivors > 100, "survivors \(survivors)")
    }

    @Test func maskedMetadataKeepsOnlyPossibleDatesAndCoordinates() throws {
        let cases: [(String, [String], [String])] = [
            (
                "DateTimeOriginal", ["2000-02-29", "2024:02:29 23:59:59", "2026-12"],
                [
                    "1900-02-29", "2025-02-29", "2024-04-31", "2025:02:29 12:00:00", "2025-01-01T24:00",
                    "2025-02-28T10:15:61",
                ]
            ),
            ("GPSLatitude", ["90,0N", "89,59,59S"], ["95,0N", "12,0E", "90,0.1S", "1,60N"]),
            ("GPSLongitude", ["180,0,0W", "179,59.9E"], ["181,0E", "12,0N", "180,0,1W", "1,0,60E"]),
        ]
        for (name, valid, invalid) in cases {
            for value in valid + invalid {
                let metadata = CGImageMetadataCreateMutable()
                let path = "exif:\(name)" as CFString
                let tag = try #require(
                    CGImageMetadataTagCreate(
                        kCGImageMetadataNamespaceExif, "exif" as CFString, name as CFString, .string, value as CFString)
                )
                try #require(CGImageMetadataSetTagWithPath(metadata, nil, path, tag))
                let output = try #require(MaskedOutput.metadata(metadata))
                let kept = CGImageMetadataCopyStringValueWithPath(output, nil, path) as String?
                #expect(kept == (valid.contains(value) ? value : nil), "\(name) \(value)")
            }
        }
    }

    @Test func maskedSavesKeepOnlyListedMetadata() async throws {
        var random = SeededRandom(seed: Self.seed &+ 1)
        let folder = try AudioSignals.temporaryFolder()
        var photos: [PhotoEditInput] = []
        for index in 0..<6 {
            let url = folder.appending(path: "random\(index).jpg")
            let destination = try #require(
                CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImageAndMetadata(
                destination, try ImageFixtures.photo(width: 16, height: 16), Self.photoMetadata(using: &random), nil)
            try #require(CGImageDestinationFinalize(destination))
            var edit = ImageEdit()
            edit.overlays = [EditOverlay(mark: .redaction(rect: EditCrop(), style: .solid))]
            edit.sourceStamp = try MediaSourceStamp(url: url)
            photos.append(PhotoEditInput(url: url, edit: edit))
        }
        let engine = try ImageFixtures.engine(concurrency: 1)
        let settings = Settings()
        let outcome = await engine.run(MediaEditing.photos(photos, settings: settings), settings: settings) { _ in }
        var saved = 0
        for case .succeeded(let outputs, _) in outcome.outcomes {
            for output in outputs {
                let metadata = try #require(CGImageSourceCopyMetadataAtIndex(try ImageFixtures.source(output), 0, nil))
                _ = try Self.expectListed(metadata, label: output.lastPathComponent)
                saved += 1
            }
        }
        #expect(saved == photos.count, "\(outcome.outcomes)")
    }

    /// Listed, already canonical, and small.
    private static func expectListed(_ metadata: CGImageMetadata, label: String) throws -> Int {
        var tags: [CGImageMetadataTag] = []
        CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { _, tag in
            tags.append(tag)
            return true
        }
        var valueBytes = 0
        var textBytes = 0
        for tag in tags where CGImageMetadataTagCopyPrefix(tag) as String? != "iio" {
            let namespace = CGImageMetadataTagCopyNamespace(tag) as String?
            let name = try #require(CGImageMetadataTagCopyName(tag) as String?)
            let schema = MaskedOutput.photoSchemas.first { $0.namespace == namespace }
            guard let field = schema?.fields[name], let value = CGImageMetadataTagCopyValue(tag) else {
                Issue.record("\(label): \(namespace ?? "?") \(name) is not listed")
                continue
            }
            let type = CGImageMetadataTagGetType(tag)
            let rebuilt = field.rebuilt(value, type: type)
            #expect(rebuilt.map { Self.plain($0.1) } == Self.plain(value), "\(label): \(name) is not canonical")
            if case .text = field, let text = value as? String {
                #expect(text.unicodeScalars.count <= InheritedValue.longestText, "\(label): \(name) is long")
                #expect(!text.hasPrefix("/") && !text.contains("://"), "\(label): \(name) names a file")
                textBytes += text.utf8.count
            }
            valueBytes += Self.bytes(of: value)
        }
        let size = (CGImageMetadataCreateXMPData(metadata, nil) as Data?)?.count ?? 0
        #expect(size < photoBound, "\(label): \(size) bytes of XMP")
        #expect(textBytes <= shortTextBound, "\(label): \(textBytes) bytes of short text")
        #expect(valueBytes <= photoValueBound, "\(label): \(valueBytes) bytes of values")
        return tags.count
    }

    /// UTF-8 bytes of every nested text.
    private static func bytes(of value: Any) -> Int {
        if CFGetTypeID(value as CFTypeRef) == CGImageMetadataTagGetTypeID(), case let tag as CGImageMetadataTag = value
        {
            return CGImageMetadataTagCopyValue(tag).map(bytes) ?? 0
        }
        switch value {
        case let values as [Any]: return values.map(bytes).reduce(0, +)
        case let parts as [String: Any]: return parts.values.map(bytes).reduce(0, +)
        default: return String(describing: value).utf8.count
        }
    }

    /// Nested tags compared by their values.
    private static func plain(_ value: Any) -> String {
        if CFGetTypeID(value as CFTypeRef) == CGImageMetadataTagGetTypeID(), case let tag as CGImageMetadataTag = value
        {
            return CGImageMetadataTagCopyValue(tag).map(plain) ?? ""
        }
        switch value {
        case let values as [Any]: return values.map(plain).description
        case let parts as [String: Any]: return parts.mapValues(plain).sorted { $0.key < $1.key }.description
        default: return String(describing: value)
        }
    }

    private static func photoMetadata(using random: inout SeededRandom) -> CGImageMetadata {
        let metadata = CGImageMetadataCreateMutable()
        let schemas =
            MaskedOutput.photoSchemas.map { (prefix: $0.prefix, namespace: $0.namespace) } + otherSchemas
        for _ in 0..<Int.random(in: 1...40, using: &random) {
            let schema = schemas[Int.random(in: schemas.indices, using: &random)]
            let listed =
                MaskedOutput.photoSchemas.first { $0.namespace == schema.namespace }?.fields.keys.sorted() ?? []
            // Listed names doubled, so many survive.
            let names = [listed, listed, droppedNames, ["Unknown\(Int.random(in: 0...9, using: &random))"]]
                .filter { !$0.isEmpty }
            let pool = names[Int.random(in: names.indices, using: &random)]
            let name = pool[Int.random(in: pool.indices, using: &random)]
            let (type, value) = xmpValue(using: &random)
            CGImageMetadataRegisterNamespaceForPrefix(
                metadata, schema.namespace as CFString, schema.prefix as CFString, nil)
            guard
                let tag = CGImageMetadataTagCreate(
                    schema.namespace as CFString, schema.prefix as CFString, name as CFString, type, value)
            else { continue }
            CGImageMetadataSetTagWithPath(metadata, nil, "\(schema.prefix):\(name)" as CFString, tag)
        }
        return metadata
    }

    private static func xmpValue(using random: inout SeededRandom) -> (CGImageMetadataType, CFTypeRef) {
        switch Int.random(in: 0..<5, using: &random) {
        case 0:
            let count = Int.random(in: 1...4, using: &random)
            return (.arrayOrdered, (0..<count).map { _ in text(using: &random) } as CFArray)
        case 1:
            let parts = ["Fired", "Mode", "Return", "Extra"].prefix(Int.random(in: 1...4, using: &random))
            return (
                .structure, Dictionary(uniqueKeysWithValues: parts.map { ($0, text(using: &random)) }) as CFDictionary
            )
        case 2: return (.alternateText, ["x-default": text(using: &random)] as CFDictionary)
        default: return (.string, text(using: &random) as CFString)
        }
    }

    /// Both valid and invalid forms.
    private static func text(using random: inout SeededRandom) -> String {
        // A quarter are names listed texts keep.
        if Int.random(in: 0..<4, using: &random) == 0 {
            let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 -.")
            return String(
                (0..<Int.random(in: 1...64, using: &random)).map { _ in
                    alphabet[Int.random(in: alphabet.indices, using: &random)]
                })
        }
        let blob = Data(
            (0..<Int.random(in: 8...3_000, using: &random)).map { _ in UInt8.random(in: 0...255, using: &random) })
        let candidates =
            [
                String(
                    (0..<Int.random(in: 1...24, using: &random)).map { _ in
                        Character(UnicodeScalar(UInt8.random(in: 0x20...0x7E, using: &random)))
                    }),
                blob.base64EncodedString(), String(blob.base64EncodedString().prefix(100)),
                "e" + String(repeating: "\u{301}", count: Int.random(in: 1...400, using: &random)),
                "/Users/someone/Pictures/original.jpg", "file:///Users/someone/Pictures/original.jpg",
                "Canon\u{0}EOS", "\(Int.random(in: -10...100_000, using: &random))",
                "\(Int.random(in: 0...500, using: &random))/\(Int.random(in: 0...500, using: &random))",
                "2.8", "99999999999999999999", "2024-05-01T10:00:00.12+09:00", "2024:05:01 10:00:00",
                "2024-13-45T99:00", "+09:00", "+25:00", "35,30.5N", "200,99X", "True", "N",
                "2025-02-29", "2025:04:31 12:00:00", "95,0N", "180,0,1E",
                "+35.5000+139.7000+010.000/", "+95.0+139.7/", "Display P3", "Canon", "EOS 5D Mark IV",
                String(repeating: "\u{1D400}", count: Int.random(in: 1...128, using: &random)),
            ] + Self.notNames
        return candidates[Int.random(in: candidates.indices, using: &random)]
    }

    // MARK: Videos

    @Test func inheritedVideoItemsAreListedValidAndBounded() async throws {
        var random = SeededRandom(seed: Self.seed &+ 2)
        let listed = MaskedOutput.videoFields.flatMap(\.aliases)
        var survivors = 0
        for index in 0..<800 {
            // File, video and audio scopes.
            let scopes = (0..<3).map { _ in
                (0..<Int.random(in: 0...12, using: &random)).map { _ -> AVMetadataItem in
                    let item = AVMutableMetadataItem()
                    let unknown = AVMetadataItem.identifier(
                        forKey: "com.example.key\(Int.random(in: 0...9, using: &random))" as NSString,
                        keySpace: .quickTimeMetadata)
                    let pool = [listed, Self.droppedItems, [unknown].compactMap { $0 }]
                    let identifiers = pool[Int.random(in: pool.indices, using: &random)]
                    item.identifier = identifiers[Int.random(in: identifiers.indices, using: &random)]
                    item.value = Self.itemValue(using: &random)
                    return item
                }
            }
            let kept = try await MaskedOutput.items(scopes).flatMap { $0 }
            var size = 0
            var fields: [Int] = []
            for item in kept {
                let label = "seed \(Self.seed &+ 2) case \(index) \(item.identifier?.rawValue ?? "?")"
                let field = try #require(
                    MaskedOutput.videoFields.firstIndex { item.identifier.map($0.aliases.contains) == true },
                    "\(label) listed")
                let text = try #require(try await item.load(.value) as? String, "\(label) is text")
                #expect(MaskedOutput.videoFields[field].value.text(text) == text, "\(label) is not canonical")
                size += text.utf8.count
                fields.append(field)
            }
            #expect(Set(fields).count == fields.count, "case \(index) repeats a field")
            #expect(size <= Self.videoBound, "case \(index): \(size) bytes")
            survivors += kept.count
        }
        #expect(survivors > 400)
    }

    private static func itemValue(using random: inout SeededRandom) -> any NSCopying & NSObjectProtocol {
        switch Int.random(in: 0..<6, using: &random) {
        case 0: Data((0..<64).map { _ in UInt8.random(in: 0...255, using: &random) }) as NSData
        case 1: Int.random(in: -1_000...1_000, using: &random) as NSNumber
        case 2: Date(timeIntervalSince1970: Double(Int.random(in: 0...2_000_000_000, using: &random))) as NSDate
        default:
            [
                text(using: &random), "2024-05-01T10:00:00+0900", "+35.5000+139.7000/",
                "+35.5000+139.7000+010.000/CRSWGS_84/",
            ][Int.random(in: 0...3, using: &random)] as NSString
        }
    }
}
