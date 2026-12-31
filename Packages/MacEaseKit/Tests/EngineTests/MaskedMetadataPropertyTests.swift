import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Engine
@testable import Formats

@Suite(TestTemporaryFolders(), .serialized) struct MaskedMetadataPropertyTests {
    private static let seed: UInt64 = 0x6D61_736B
    private static let names = [
        "Canon", "  EOS 5D Mark IV ", "EF24-105mm f/4L IS USM", "ソニー α7 IV", "Cafe\u{301}", "Smith & Co.",
        "iPhone 15 Pro back triple camera 6.86mm f/1.78", "Leica Q (Typ 116)", "AF-S DX 18-55mm f/3.5-5.6G",
        "private/original.jpg", "  /Users/someone/Pictures/original.jpg  ", "mailto:someone@example.com",
        "/\u{FE0F}Users/someone/original.jpg", "Users/\u{FE0F}someone", "a/b/c", "~/original", "e\u{301}\u{301}",
        "Canon\u{115F}EOS", "Canon\u{200B}EOS", "data:image/jpeg;base64", "Canon\\EOS",
        String(repeating: "A", count: 65),
    ]
    private static let dates = [
        "2000-02-29", "2024:02:29 23:59:59", "2026-12", "1900-02-29", "2025-02-29", "2024-04-31",
        "2025:02:29 12:00:00", "2025-01-01T24:00", "2025-02-28T10:15:61",
    ]
    private static let latitudes = ["90,0N", "89,59,59S", "95,0N", "12,0E", "90,0.1S", "1,60N"]
    private static let longitudes = ["180,0,0W", "179,59.9E", "181,0E", "12,0N", "180,0,1W", "1,0,60E"]

    @Test func maskedPhotosDropGeneratedTagsAndApplyOrientation() async throws {
        var random = SeededRandom(seed: Self.seed)
        let folder = try AudioSignals.temporaryFolder()
        var photos: [PhotoEditInput] = []
        for orientation in 1...8 {
            let url = folder.appending(path: "oriented\(orientation).jpg")
            let model = "MacEasePhotoProbe \(random.next())"
            try ImageFixtures.write(
                [ImageFixtures.photo(width: 32, height: 16)], as: .jpeg, to: url,
                frameProperties: [
                    kCGImagePropertyOrientation: orientation,
                    kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: model],
                ])
            let properties = try ImageFixtures.properties(url)
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            try #require(tiff?[kCGImagePropertyTIFFModel] as? String == model)
            try #require(properties[kCGImagePropertyOrientation] as? Int == orientation)
            photos.append(try Self.maskedPhoto(url))
        }
        for index in Self.names.indices {
            let url = folder.appending(path: "generated\(index).png")
            try Self.writeTaggedPNG(to: url, index: index, using: &random)
            photos.append(try Self.maskedPhoto(url))
        }
        let engine = try ImageFixtures.engine(concurrency: 1)
        let settings = Settings()
        let result = await engine.run(MediaEditing.photos(photos, settings: settings), settings: settings) { _ in }
        try #require(result.outcomes.count == photos.count)
        for (index, outcome) in result.outcomes.enumerated() {
            guard case .succeeded(let outputs, let warnings) = outcome else {
                Issue.record("seed \(Self.seed) case \(index): \(outcome)")
                continue
            }
            try #require(outputs.count == 1)
            #expect(!warnings.contains(.maskedContentDropped))
            let output = outputs[0]
            try MaskedOutputCanaryTests.expectNoPhotoTags(output)
            let image = try ImageFixtures.image(output)
            let swapsAxes = (4..<8).contains(index)
            #expect(image.width == (swapsAxes ? 16 : 32))
            #expect(image.height == (swapsAxes ? 32 : 16))
            let bytes = try Data(contentsOf: output)
            #expect(bytes.range(of: Data("MacEasePhotoProbe".utf8)) == nil)
            if index >= 8 {
                let chunks = try PNGFile.chunks(in: bytes)
                #expect(!chunks.contains { ["iTXt", "tEXt", "zTXt", "eXIf"].contains($0.type) })
            }
        }
    }

    private static func maskedPhoto(_ url: URL) throws -> PhotoEditInput {
        var edit = ImageEdit()
        edit.overlays = [EditOverlay(mark: .redaction(rect: EditCrop(), style: .solid))]
        edit.sourceStamp = try MediaSourceStamp(url: url)
        return PhotoEditInput(url: url, edit: edit)
    }

    /// Direct XMP avoids EXIF writer normalization.
    private static func writeTaggedPNG(to url: URL, index: Int, using random: inout SeededRandom) throws {
        let fields = [
            ("tiff:Make", "MacEasePhotoProbe \(random.next())"), ("tiff:Model", names[index]),
            ("exif:DateTimeOriginal", dates[index % dates.count]),
            ("exif:GPSLatitude", latitudes[index % latitudes.count]),
            ("exif:GPSLongitude", longitudes[index % longitudes.count]),
            ("exif:FNumber", "\(Int.random(in: 10...160, using: &random))/10"),
            ("exif:WhiteBalance", String(index % 2)), ("exif:ExposureProgram", String(index % 9)),
            ("exifEX:LensModel", names[names.count - 1 - index]), ("xmp:Label", text(using: &random)),
            ("photoshop:Headline", text(using: &random)), ("aux:SerialNumber", text(using: &random)),
            ("Iptc4xmpCore:Location", "Place \(random.next())"),
        ]
        let key = "Values\(random.next())"
        let values = (0..<40).map { _ in "MacEasePhotoProbe \(random.next()) \(text(using: &random))" }
        func escaped(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        let tags = fields.map { "<\($0.0)>\(escaped($0.1))</\($0.0)>" }.joined()
        let entries = values.map { "<rdf:li>\(escaped($0))</rdf:li>" }.joined()
        let packet = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
            <rdf:Description rdf:about="" xmlns:tiff="http://ns.adobe.com/tiff/1.0/"
             xmlns:exif="http://ns.adobe.com/exif/1.0/" xmlns:exifEX="http://cipa.jp/exif/1.0/"
             xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/"
             xmlns:Iptc4xmpCore="http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/" xmlns:dc="http://purl.org/dc/elements/1.1/"
             xmlns:aux="http://ns.adobe.com/exif/1.0/aux/" xmlns:probe="urn:macease:probe">
            \(tags)<dc:title><rdf:Alt><rdf:li xml:lang="x-default">MacEasePhotoProbe \(index)</rdf:li></rdf:Alt></dc:title>
            <probe:Nested rdf:parseType="Resource"><probe:\(key)><rdf:Seq>\(entries)</rdf:Seq>
            </probe:\(key)></probe:Nested></rdf:Description></rdf:RDF></x:xmpmeta>
            """
        let raster = PNGRaster(
            width: 32, height: 16, colorType: .rgb, bitDepth: 8, samples: Data(repeating: 192, count: 32 * 16 * 3))
        let chunks = try PNGFile.metadataChunks(iccProfile: nil, xmp: Data(packet.utf8))
        try PNGFile.encode(raster, ancillary: chunks, strategy: .none, level: 6).write(to: url)
        let metadata = try #require(CGImageSourceCopyMetadataAtIndex(try ImageFixtures.source(url), 0, nil))
        let nested = values.enumerated().map { ("probe:Nested.probe:\(key)[\($0.offset)]", $0.element) }
        for (path, expected) in fields + nested + [("dc:title[x-default]", "MacEasePhotoProbe \(index)")] {
            // ImageIO aliases the original capture date.
            let paths = path == "exif:DateTimeOriginal" ? [path, "photoshop:DateCreated"] : [path]
            let tag = paths.lazy.compactMap { CGImageMetadataCopyTagWithPath(metadata, nil, $0 as CFString) }.first
            let read = tag.flatMap(CGImageMetadataTagCopyValue) as? String
            try #require(read == expected, "seed \(seed) case \(index) missing \(path)")
        }
    }

    @Test func maskedMoviesDropGeneratedFileAndTrackTags() async throws {
        var random = SeededRandom(seed: Self.seed &+ 1)
        let folder = try AudioSignals.temporaryFolder()
        let engine = try ImageFixtures.engine(concurrency: 1)
        let settings = Settings()
        for index in 0..<8 {
            let canary = try Canary()
            var scoped = (0..<3).map { scope in
                (0..<34).map { field -> AVMetadataItem in
                    MaskedOutputCanaryTests.unknownItem(
                        "com.macease.probe.\(scope).\(field).\(random.next())",
                        "MacEaseVideoProbe \(random.next()) \(Self.text(using: &random))")
                }
            }
            for scope in 1...2 {
                let tags: [(AVMetadataIdentifier, String)] = [
                    (.quickTimeMetadataMake, Self.names[index]), (.quickTimeMetadataModel, Self.text(using: &random)),
                    (.quickTimeMetadataCreationDate, Self.dates[index]),
                    (.quickTimeMetadataLocationISO6709, scope == 1 ? "+35.5000+139.7000/" : "+95.0+139.7/"),
                ]
                for (identifier, value) in tags {
                    let tag = MaskedOutputCanaryTests.item(identifier, value as NSString)
                    tag.dataType = kCMMetadataBaseDataType_UTF8 as String
                    scoped[scope].append(tag)
                }
            }
            let source = try await MaskedOutputCanaryTests.movie(
                canary, to: folder.appending(path: "generated\(index).mov"), scoped: scoped)
            let edit = try MaskedOutputCanaryTests.videoEdit(sources: [source])
            let result = await engine.run(
                MediaEditing.video(url: source, edit: edit, settings: settings), settings: settings
            ) { _ in }
            let output = try ImageFixtures.output(of: result)
            #expect(!ImageFixtures.warnings(of: result).contains(.maskedContentDropped))
            let asset = AVURLAsset(url: output)
            try await MaskedOutputCanaryTests.expectNoMovieTags(asset)
            #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
            #expect(try Data(contentsOf: output).range(of: Data("MacEaseVideoProbe".utf8)) == nil)
            var oracle = CanaryOracle(canary, source: source)
            try await oracle.searchMovie(output)
            #expect(oracle.findings.isEmpty, "seed \(Self.seed &+ 1) case \(index): \(oracle.findings)")
        }
    }

    /// Both valid and invalid forms.
    private static func text(using random: inout SeededRandom) -> String {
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
                "\(Int.random(in: -10...100_000, using: &random))",
                "\(Int.random(in: 0...500, using: &random))/\(Int.random(in: 0...500, using: &random))",
                "2.8", "99999999999999999999", "2024-05-01T10:00:00.12+09:00", "2024:05:01 10:00:00",
                "2024-13-45T99:00", "+09:00", "+25:00", "35,30.5N", "200,99X", "True", "N",
                "2025-02-29", "2025:04:31 12:00:00", "95,0N", "180,0,1E",
                "+35.5000+139.7000+010.000/", "+95.0+139.7/", "Display P3", "Canon", "EOS 5D Mark IV",
                String(repeating: "\u{1D400}", count: Int.random(in: 1...128, using: &random)),
            ] + Self.names
        return candidates[Int.random(in: candidates.indices, using: &random)]
    }
}
