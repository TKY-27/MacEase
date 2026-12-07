import AppKit
import CArchive
import Foundation
import ImageIO
import MenuCatalog
import PDFKit
import Testing
import UniformTypeIdentifiers

@testable import Engine

/// Parts follow Word’s own package layout.
struct WordPackage {
    struct Picture {
        let id: String
        let target: String
        var external = false
    }

    static let emusPerPoint = 12_700
    private static let namespaces = """
        xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" \
        xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships" \
        xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" \
        xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" \
        xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" \
        xmlns:v="urn:schemas-microsoft-com:vml" \
        xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" \
        xmlns:wpg="http://schemas.microsoft.com/office/word/2010/wordprocessingGroup"
        """
    private static let imageType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"

    var body: [String] = []
    var pictures: [Picture] = []
    var declaresMainPart = true
    var media: [String: Data] = [:]
    /// Replaces a whole part by path.
    var overrides: [String: String] = [:]

    static func text(_ words: String) -> String {
        #"<w:r><w:t xml:space="preserve">\#(words)</w:t></w:r>"#
    }

    static func emus(_ points: Double) -> Int { Int(points * Double(emusPerPoint)) }

    /// Word writes the unturned size in `a:ext`.
    static func pictureElement(
        _ id: String, width: Double, height: Double, crop: String = "", transform: String = ""
    ) -> String {
        """
        <pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="p"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill>\
        <a:blip r:embed="\(id)"/>\(crop)<a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr>\
        <a:xfrm\(transform)><a:off x="0" y="0"/><a:ext cx="\(emus(width))" cy="\(emus(height))"/></a:xfrm>\
        <a:prstGeom prst="rect"/></pic:spPr></pic:pic>
        """
    }

    static func drawing(
        _ id: String, width: Double, height: Double, anchored: Bool = false, crop: String = "",
        transform: String = ""
    ) -> String {
        let extent = #"<wp:extent cx="\#(emus(width))" cy="\#(emus(height))"/>"#
        let graphic = """
            <wp:docPr id="1" name="Picture"/><a:graphic><a:graphicData \
            uri="http://schemas.openxmlformats.org/drawingml/2006/picture">\
            \(pictureElement(id, width: width, height: height, crop: crop, transform: transform))\
            </a:graphicData></a:graphic>
            """
        guard anchored else { return "<w:r><w:drawing><wp:inline>\(extent)\(graphic)</wp:inline></w:drawing></w:r>" }
        return """
            <w:r><w:drawing><wp:anchor simplePos="0" relativeHeight="1" behindDoc="0" locked="0" \
            layoutInCell="1" allowOverlap="1"><wp:simplePos x="0" y="0"/><wp:positionH relativeFrom="column">\
            <wp:posOffset>0</wp:posOffset></wp:positionH><wp:positionV relativeFrom="paragraph">\
            <wp:posOffset>0</wp:posOffset></wp:positionV>\(extent)<wp:wrapSquare wrapText="bothSides"/>\
            \(graphic)</wp:anchor></w:drawing></w:r>
            """
    }

    /// Children use the group's own coordinates.
    static func group(width: Double, height: Double, scale: Double, _ children: [String]) -> String {
        """
        <w:r><w:drawing><wp:inline><wp:extent cx="\(emus(width))" cy="\(emus(height))"/>\
        <wp:docPr id="2" name="Group"/><a:graphic><a:graphicData \
        uri="http://schemas.microsoft.com/office/word/2010/wordprocessingGroup"><wpg:wgp><wpg:cNvGrpSpPr/>\
        <wpg:grpSpPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(emus(width))" cy="\(emus(height))"/>\
        <a:chOff x="0" y="0"/><a:chExt cx="\(emus(width / scale))" cy="\(emus(height / scale))"/></a:xfrm>\
        </wpg:grpSpPr>\(children.joined())</wpg:wgp></a:graphicData></a:graphic></wp:inline></w:drawing></w:r>
        """
    }

    static func vml(_ id: String, width: Double, height: Double) -> String {
        #"<w:r><w:pict><v:shape style="width:\#(width)pt;height:\#(height)pt"><v:imagedata r:id="\#(id)"/></v:shape></w:pict></w:r>"#
    }

    static func alternate(choice: String, fallback: String) -> String {
        "<mc:AlternateContent><mc:Choice Requires=\"wps\">\(choice)</mc:Choice><mc:Fallback>\(fallback)</mc:Fallback></mc:AlternateContent>"
    }

    static func paragraph(_ runs: String...) -> String { "<w:p>\(runs.joined())</w:p>" }

    static func table(_ cells: String...) -> String {
        "<w:tbl><w:tr>\(cells.map { "<w:tc>\($0)</w:tc>" }.joined())</w:tr></w:tbl>"
    }

    func write(to url: URL) throws {
        let relationships = pictures.map {
            #"<Relationship Id="\#($0.id)" Type="\#(Self.imageType)" Target="\#($0.target)""#
                + ($0.external ? #" TargetMode="External"/>"# : "/>")
        }
        var parts: [(String, Data)] = [
            (
                "[Content_Types].xml",
                Data(
                    """
                    <?xml version="1.0" encoding="UTF-8"?><Types \
                    xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" \
                    ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" \
                    ContentType="application/xml"/><Override PartName="/word/document.xml" \
                    ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\
                    </Types>
                    """.utf8)
            ),
            (
                "_rels/.rels",
                Data(
                    """
                    <?xml version="1.0" encoding="UTF-8"?><Relationships \
                    xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" \
                    Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" \
                    Target="word/document.xml"/></Relationships>
                    """.utf8)
            ),
            (
                "word/document.xml",
                Data(
                    """
                    <?xml version="1.0" encoding="UTF-8" standalone="yes"?><w:document \(Self.namespaces)>\
                    <w:body>\(body.joined())</w:body></w:document>
                    """.utf8)
            ),
            (
                "word/_rels/document.xml.rels",
                Data(
                    """
                    <?xml version="1.0" encoding="UTF-8"?><Relationships \
                    xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\
                    \(relationships.joined())</Relationships>
                    """.utf8)
            ),
        ]
        if !declaresMainPart { parts.removeAll { $0.0 == "_rels/.rels" } }
        parts = parts.map { path, contents in (path, overrides[path].map { Data($0.utf8) } ?? contents) }
        parts += media.sorted { $0.key < $1.key }.map { ("word/" + $0.key, $0.value) }

        let writer = try #require(archive_write_new())
        defer { archive_write_free(writer) }
        try #require(archive_write_set_format_zip(writer) == ARCHIVE_OK)
        try #require(archive_write_open_filename(writer, url.path) == ARCHIVE_OK)
        for (path, contents) in parts {
            let entry = try #require(archive_entry_new())
            defer { archive_entry_free(entry) }
            archive_entry_set_pathname(entry, path)
            archive_entry_set_filetype(entry, UInt32(S_IFREG))
            archive_entry_set_perm(entry, 0o644)
            archive_entry_set_size(entry, Int64(contents.count))
            try #require(archive_write_header(writer, entry) == ARCHIVE_OK)
            let written = contents.withUnsafeBytes { archive_write_data(writer, $0.baseAddress, $0.count) }
            try #require(written == contents.count)
        }
        try #require(archive_write_close(writer) == ARCHIVE_OK)
    }

    static let quadrantColors: [[UInt8]] = [[230, 20, 20], [20, 200, 20], [20, 40, 230], [240, 220, 0]]

    /// Red, green, blue and yellow, reading order.
    static func quadrants(width: Int, height: Int) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let halves = (width: width / 2, height: height / 2)
        for (index, color) in quadrantColors.enumerated() {
            context.setFillColor(
                CGColor(
                    srgbRed: CGFloat(color[0]) / 255, green: CGFloat(color[1]) / 255, blue: CGFloat(color[2]) / 255,
                    alpha: 1))
            // Quartz rows run bottom to top.
            context.fill(
                CGRect(
                    x: index % 2 * halves.width, y: index < 2 ? halves.height : 0, width: halves.width,
                    height: halves.height))
        }
        let image = try #require(context.makeImage())
        let encoded = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(encoded, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return encoded as Data
    }

    /// Black top-left quadrant reveals orientation.
    static func picture(_ color: CGColor, width: Int, height: Int, type: UTType) throws -> Data {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height / 2, width: width / 2, height: height - height / 2))
        let image = try #require(context.makeImage())
        let encoded = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return encoded as Data
    }
}

/// Points from the top left, like layout.
struct RenderedPage: CustomStringConvertible {
    let width: Int
    let height: Int
    private let scale: Int
    private let pixels: [UInt8]

    var description: String { "\(width)×\(height) page" }

    init(_ page: CGPDFPage, scale: Int = 2) throws {
        let bounds = page.getBoxRect(.mediaBox)
        self.scale = scale
        width = Int(bounds.width) * scale
        height = Int(bounds.height) * scale
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        context.drawPDFPage(page)
        let buffer = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        pixels = Array(UnsafeBufferPointer(start: buffer, count: width * height * 4))
    }

    /// One scan serves every colour.
    func bounds(of colors: [[UInt8]], tolerance: Int, rows: Range<CGFloat> = 0..<CGFloat.infinity) -> [CGRect?] {
        var minimum = [(x: Int, y: Int)](repeating: (Int.max, Int.max), count: colors.count)
        var maximum = [(x: Int, y: Int)](repeating: (-1, -1), count: colors.count)
        let pointScale = CGFloat(scale)
        for y in Int(max(0, rows.lowerBound) * pointScale)..<Int(min(CGFloat(height), rows.upperBound * pointScale)) {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                if pixels[offset] == 255, pixels[offset + 1] == 255, pixels[offset + 2] == 255 { continue }
                for (index, color) in colors.enumerated()
                where (0..<3).allSatisfy({ abs(Int(pixels[offset + $0]) - Int(color[$0])) <= tolerance }) {
                    minimum[index] = (min(minimum[index].x, x), min(minimum[index].y, y))
                    maximum[index] = (max(maximum[index].x, x), max(maximum[index].y, y))
                }
            }
        }
        return zip(minimum, maximum).map { low, high in
            guard high.x >= 0 else { return nil }
            return CGRect(
                x: CGFloat(low.x) / pointScale, y: CGFloat(low.y) / pointScale,
                width: CGFloat(high.x - low.x + 1) / pointScale, height: CGFloat(high.y - low.y + 1) / pointScale)
        }
    }

    func color(at point: CGPoint) -> [UInt8] {
        let offset = (Int(point.y) * scale * width + Int(point.x) * scale) * 4
        return Array(pixels[offset..<offset + 3])
    }
}

@MainActor
@Suite(TestTemporaryFolders()) struct WordImageTests {
    struct Source {
        let name: String
        let type: UTType
        let color: [UInt8]
        let pixels: (width: Int, height: Int)
        let points: (width: Double, height: Double)
        /// Lossy formats blur the black quadrant's edge.
        var tolerance: Int { type == .jpeg || type == .heic ? 16 : 3 }
    }

    nonisolated static let sources = [
        Source(name: "red.png", type: .png, color: [230, 20, 20], pixels: (240, 120), points: (120, 60)),
        Source(name: "blue.jpeg", type: .jpeg, color: [20, 40, 230], pixels: (400, 200), points: (200, 100)),
        Source(name: "green.gif", type: .gif, color: [20, 200, 20], pixels: (90, 90), points: (90, 90)),
        Source(name: "yellow.tiff", type: .tiff, color: [240, 220, 0], pixels: (60, 60), points: (60, 60)),
        Source(name: "magenta.bmp", type: .bmp, color: [220, 0, 220], pixels: (100, 50), points: (100, 50)),
        Source(name: "cyan.heic", type: .heic, color: [0, 210, 220], pixels: (160, 160), points: (80, 80)),
        Source(name: "orange.png", type: .png, color: [250, 140, 0], pixels: (100, 50), points: (50, 25)),
        Source(name: "teal.png", type: .png, color: [0, 128, 128], pixels: (70, 70), points: (70, 70)),
    ]

    @Test func pdfKeepsWordPicturesInReadingOrderAndSize() throws {
        try withFolder { folder in
            var package = WordPackage()
            for (index, source) in Self.sources.enumerated() {
                package.pictures.append(.init(id: "rId\(index)", target: "media/\(source.name)"))
                package.media["media/" + source.name] = try WordPackage.picture(
                    CGColor(
                        srgbRed: CGFloat(source.color[0]) / 255, green: CGFloat(source.color[1]) / 255,
                        blue: CGFloat(source.color[2]) / 255, alpha: 1),
                    width: source.pixels.width, height: source.pixels.height, type: source.type)
            }
            package.pictures += [
                .init(id: "rMissing", target: "media/missing.png"),
                .init(id: "rVector", target: "media/vector.emf"),
                .init(id: "rRemote", target: "https://example.com/remote.png", external: true),
            ]
            package.media["media/vector.emf"] = Data([1, 0, 0, 0, 108, 0, 0, 0] + [UInt8](repeating: 0, count: 100))
            func drawing(_ index: Int, anchored: Bool = false) -> String {
                let source = Self.sources[index]
                return WordPackage.drawing(
                    "rId\(index)", width: source.points.width, height: source.points.height, anchored: anchored)
            }
            typealias W = WordPackage
            package.body = [
                W.paragraph(W.text("Alpha "), drawing(0), W.text(" Beta")),
                W.paragraph(W.text("Gamma "), drawing(1), W.text(" Delta "), drawing(0), W.text(" Epsilon")),
                W.paragraph(W.text("Anchored "), drawing(2, anchored: true)),
                W.table(W.paragraph(W.text("Cell "), drawing(3))),
                W.paragraph(drawing(4), W.text(" Bitmap")),
                W.paragraph(W.text("Photo "), drawing(5)),
                W.paragraph(W.text("Legacy "), W.vml("rId6", width: 50, height: 25)),
                W.paragraph(
                    W.text("Choice "), W.alternate(choice: drawing(7), fallback: W.vml("rId7", width: 9, height: 9))),
                W.paragraph(
                    W.text("Lost "), W.drawing("rMissing", width: 40, height: 40),
                    W.drawing("rVector", width: 40, height: 40), W.drawing("rRemote", width: 40, height: 40),
                    W.text(" Omega")),
            ]
            let url = folder.appending(path: "pictures.docx")
            try package.write(to: url)

            let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
            #expect(omitted == 3)
            let document = try #require(PDFDocument(data: pdf))
            let quartz = try quartz(pdf)
            #expect(quartz.numberOfPages == 1)
            let page = try RenderedPage(try #require(quartz.page(at: 1)))
            #expect(imageCount(quartz) == Self.sources.count)

            let firstBaseline = try wordBounds("Beta", in: document).maxY + 1
            let secondBaseline = try wordBounds("Delta", in: document).maxY + 1
            let order: [CGRect] = [
                try wordBounds("Alpha", in: document),
                try pictureBounds(Self.sources[0], on: page, rows: 0..<firstBaseline),
                try wordBounds("Beta", in: document), try wordBounds("Gamma", in: document),
                try pictureBounds(Self.sources[1], on: page), try wordBounds("Delta", in: document),
                try pictureBounds(Self.sources[0], on: page, rows: firstBaseline..<secondBaseline),
                try wordBounds("Epsilon", in: document), try wordBounds("Anchored", in: document),
                try pictureBounds(Self.sources[2], on: page), try wordBounds("Cell", in: document),
                try pictureBounds(Self.sources[3], on: page),
                try pictureBounds(Self.sources[4], on: page), try wordBounds("Bitmap", in: document),
                try wordBounds("Photo", in: document), try pictureBounds(Self.sources[5], on: page),
                try wordBounds("Legacy", in: document),
                try pictureBounds(Self.sources[6], on: page), try wordBounds("Choice", in: document),
                try pictureBounds(Self.sources[7], on: page), try wordBounds("Lost", in: document),
                try wordBounds("Omega", in: document),
            ]
            for (earlier, later) in zip(order, order.dropFirst()) {
                #expect(readsBefore(earlier, later), "\(earlier) should precede \(later)")
            }
        }
    }

    @Test func picturesShrinkToTheTextArea() throws {
        try withFolder { folder in
            var package = WordPackage()
            package.pictures = [
                .init(id: "rWide", target: "media/wide.png"), .init(id: "rTall", target: "media/tall.png"),
            ]
            package.media["media/wide.png"] = try WordPackage.picture(
                CGColor(srgbRed: 0.9, green: 0.1, blue: 0.1, alpha: 1), width: 400, height: 200, type: .png)
            package.media["media/tall.png"] = try WordPackage.picture(
                CGColor(srgbRed: 0.1, green: 0.1, blue: 0.9, alpha: 1), width: 100, height: 400, type: .png)
            package.body = [
                WordPackage.paragraph(WordPackage.drawing("rWide", width: 1_008, height: 504)),
                WordPackage.paragraph(WordPackage.drawing("rTall", width: 300, height: 1_200)),
            ]
            let url = folder.appending(path: "large.docx")
            try package.write(to: url)
            let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
            #expect(omitted == 0)
            let quartz = try quartz(pdf)
            #expect(quartz.numberOfPages == 2)
            let first = try RenderedPage(try #require(quartz.page(at: 1)))
            let wide = try #require(first.bounds(of: [[230, 26, 26]], tolerance: 3)[0])
            #expect(abs(wide.width - 504) <= 1 && abs(wide.height - 252) <= 1, "\(wide)")
            let second = try RenderedPage(try #require(quartz.page(at: 2)))
            let tall = try #require(second.bounds(of: [[26, 26, 230]], tolerance: 3)[0])
            #expect(tall.height <= 684 && abs(tall.width / tall.height - 0.25) < 0.01, "\(tall)")
        }
    }

    @Test func conversionReportsOmittedPicturesAndKeepsTheOriginal() async throws {
        try await withFolder { folder in
            var package = WordPackage()
            package.pictures = [.init(id: "rId1", target: "media/one.png"), .init(id: "rId2", target: "../escape.png")]
            package.media["media/one.png"] = try WordPackage.picture(
                CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1), width: 20, height: 20, type: .png)
            package.body = [
                WordPackage.paragraph(
                    WordPackage.text("Kept "), WordPackage.drawing("rId1", width: 20, height: 20),
                    WordPackage.drawing("rId2", width: 20, height: 20))
            ]
            let url = folder.appending(path: "report.docx")
            try package.write(to: url)
            let original = try Data(contentsOf: url)
            var settings = Settings()
            settings.outputMode = .replace
            let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
            let options = try #require(
                OperationPlanner.options(for: .documentConvert, preset: "pdf", settings: settings))
            let request = OperationRequest(op: .documentConvert, options: options, inputs: [url])
            let result = await engine.run(OperationPlanner.batch(for: request, settings: settings), settings: settings)
            {
                _ in
            }
            guard case .succeeded(let outputs, let warnings) = try #require(result.outcomes.first) else {
                Issue.record("Conversion failed: \(result.outcomes)")
                return
            }
            #expect(warnings == [.documentLayoutChanged, .documentImagesOmitted(count: 1)])
            #expect(outputs.map(\.lastPathComponent) == ["report.pdf"])
            #expect(try Data(contentsOf: url) == original)
        }
    }

    /// Pictures appear in order or are counted.
    @Test func everyPictureIsPlacedInOrderOrCounted() throws {
        try withFolder { folder in
            for seed in UInt64(1)...24 {
                var random = SeededRandom(seed: seed)
                var package = WordPackage()
                var withoutPictures = WordPackage()
                var expected: [[UInt8]] = []
                var missing = 0
                var pictureIndex = 0
                for paragraph in 0..<Int.random(in: 1...10, using: &random) {
                    var runs: [String] = []
                    for word in 0..<Int.random(in: 0...6, using: &random) {
                        if Bool.random(using: &random), pictureIndex < 24 {
                            let id = "rId\(pictureIndex)"
                            if Int.random(in: 0..<5, using: &random) == 0 {
                                package.pictures.append(.init(id: id, target: "media/absent\(pictureIndex).png"))
                                missing += 1
                            } else {
                                let color: [UInt8] = [UInt8(40 + pictureIndex * 8), UInt8(250 - pictureIndex * 9), 128]
                                package.pictures.append(.init(id: id, target: "media/p\(pictureIndex).png"))
                                package.media["media/p\(pictureIndex).png"] = try WordPackage.picture(
                                    CGColor(
                                        srgbRed: CGFloat(color[0]) / 255, green: CGFloat(color[1]) / 255,
                                        blue: CGFloat(color[2]) / 255, alpha: 1),
                                    width: 24, height: 24, type: .png)
                                expected.append(color)
                            }
                            runs.append(WordPackage.drawing(id, width: 24, height: 24))
                            pictureIndex += 1
                        }
                        runs.append(WordPackage.text("w\(paragraph)x\(word) "))
                    }
                    package.body.append("<w:p>\(runs.joined())</w:p>")
                    withoutPictures.body.append(
                        "<w:p>\(runs.filter { !$0.contains("w:drawing") }.joined())</w:p>")
                }
                let url = folder.appending(path: "random\(seed).docx")
                try package.write(to: url)
                let plain = folder.appending(path: "plain\(seed).docx")
                try withoutPictures.write(to: plain)

                let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
                #expect(omitted == missing, "seed \(seed)")
                let reference = try AttributedDocument.convert(plain, toPDF: true).bytes
                let text = PDFDocument(data: pdf)?.string?.filter { !$0.isWhitespace }
                #expect(text == PDFDocument(data: reference)?.string?.filter { !$0.isWhitespace }, "seed \(seed)")

                let quartz = try quartz(pdf)
                var found: [(page: Int, bounds: CGRect, color: [UInt8])] = []
                for pageNumber in 1...quartz.numberOfPages {
                    let page = try RenderedPage(try #require(quartz.page(at: pageNumber)), scale: 1)
                    for (color, bounds) in zip(expected, page.bounds(of: expected, tolerance: 2)) {
                        if let bounds { found.append((pageNumber, bounds, color)) }
                    }
                }
                let placed = found.sorted {
                    $0.page != $1.page ? $0.page < $1.page : readsBefore($0.bounds, $1.bounds)
                }
                #expect(placed.map(\.color) == expected, "seed \(seed)")
            }
        }
    }

    @Test func undeclaredMainPartStillKeepsPictures() throws {
        try withFolder { folder in
            var package = WordPackage()
            package.declaresMainPart = false
            package.pictures = [.init(id: "rId1", target: "media/one.png")]
            package.media["media/one.png"] = try WordPackage.picture(
                CGColor(srgbRed: 0, green: 0.5, blue: 1, alpha: 1), width: 30, height: 30, type: .png)
            package.body = [WordPackage.paragraph(WordPackage.drawing("rId1", width: 30, height: 30))]
            let url = folder.appending(path: "undeclared.docx")
            try package.write(to: url)
            let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
            #expect(omitted == 0)
            #expect(imageCount(try quartz(pdf)) == 1)
        }
    }

    @Test func pictureFreeDocumentsConvertAsBefore() throws {
        try withFolder { folder in
            let source = NSAttributedString(string: "Only words here")
            let url = folder.appending(path: "plain.docx")
            try source.data(
                from: NSRange(location: 0, length: source.length),
                documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]
            ).write(to: url)
            let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
            #expect(omitted == 0)
            let quartz = try quartz(pdf)
            #expect(imageCount(quartz) == 0)
        }
    }

    /// AppKit imports each of these probes.
    nonisolated static let unreadablePackages: [(part: String, contents: String)] = [
        ("word/_rels/document.xml.rels", "<Relationships><broken"),
        (
            "_rels/.rels",
            """
            <?xml version="1.0" encoding="UTF-8"?><Relationships \
            xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" \
            Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" \
            Target="word/document.xml"/></Relationships>junk<<
            """
        ),
        (
            "word/document.xml",
            """
            <?xml version="1.0" encoding="UTF-8"?><!DOCTYPE w:document [<!ENTITY greeting "Hi">]>\
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\
            <w:p><w:r><w:t>Probe words &greeting;</w:t></w:r></w:p></w:body></w:document>
            """
        ),
        (
            "_rels/.rels",
            """
            <?xml version="1.0" encoding="UTF-8"?><Relationships \
            xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" \
            Type="http://example.com/custom/officeDocument" Target="word/missing.xml"/></Relationships>
            """
        ),
    ]

    @Test(arguments: unreadablePackages)
    func pictureProblemsNeverFailAConversion(part: String, contents: String) throws {
        try withFolder { folder in
            for mediaCount in [0, 2] {
                var package = WordPackage()
                package.body = [WordPackage.paragraph(WordPackage.text("Probe words"))]
                for index in 0..<mediaCount {
                    package.pictures.append(.init(id: "rId\(index)", target: "media/p\(index).png"))
                    package.media["media/p\(index).png"] = try WordPackage.picture(
                        CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), width: 8, height: 8, type: .png)
                    package.body.append(WordPackage.paragraph(WordPackage.drawing("rId\(index)", width: 8, height: 8)))
                }
                package.overrides[part] = contents
                let url = folder.appending(path: "probe\(mediaCount).docx")
                try package.write(to: url)

                let text = String(decoding: try AttributedDocument.convert(url, toPDF: false).bytes, as: UTF8.self)
                #expect(text.contains("Probe words"))
                let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
                #expect(omitted == mediaCount, "\(part) with \(mediaCount) media")
                #expect(
                    PDFDocument(data: pdf)?.string?.filter { !$0.isWhitespace } == text.filter { !$0.isWhitespace })
            }
        }
    }

    @Test func repeatedPicturesDecodeOnceAndStopAtThePageLimit() throws {
        try withFolder { folder in
            let references = 1_000
            let side = 64
            func package(points: CGSize) throws -> WordPackage {
                var package = WordPackage()
                package.pictures = [.init(id: "rId1", target: "media/one.png")]
                package.media["media/one.png"] = try WordPackage.picture(
                    CGColor(srgbRed: 0.2, green: 0.6, blue: 0.3, alpha: 1), width: side, height: side, type: .png)
                let drawing = WordPackage.drawing("rId1", width: points.width, height: points.height)
                package.body = [WordPackage.paragraph(String(repeating: drawing, count: references))]
                return package
            }

            let small = folder.appending(path: "repeated.docx")
            try package(points: CGSize(width: 48, height: 48)).write(to: small)
            let clock = ContinuousClock()
            let started = clock.now
            let (pdf, omitted) = try AttributedDocument.convert(small, toPDF: true)
            #expect(clock.now - started < .seconds(15))
            #expect(omitted == 0)
            #expect(imageCount(try quartz(pdf)) == 1)

            let imported = try NSAttributedString(
                data: try Data(contentsOf: small),
                options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                documentAttributes: nil)
            let parts = try AttributedDocument.validatedParts(try Data(contentsOf: small), separatesMedia: true)
            let oneFrame = Int64(side * side * 4 + 1_024)
            var exact = FrameMemoryBudget(limitBytes: oneFrame)
            let kept = NSMutableAttributedString(attributedString: imported)
            #expect(
                try WordImages.restore(
                    into: kept, from: parts, fitting: CGSize(width: 504, height: 684), retaining: &exact) == 0)
            var short = FrameMemoryBudget(limitBytes: oneFrame - 1)
            let refused = NSMutableAttributedString(attributedString: imported)
            #expect(
                try WordImages.restore(
                    into: refused, from: parts, fitting: CGSize(width: 504, height: 684), retaining: &short)
                    == references)

            let pages = folder.appending(path: "pages.docx")
            // Two per page, one per line.
            try package(points: CGSize(width: 400, height: 300)).write(to: pages)
            let (paged, overflow) = try AttributedDocument.convert(pages, toPDF: true)
            #expect(overflow == references - 512)
            #expect(try quartz(paged).numberOfPages == 256)
        }
    }

    @Test func croppedPicturesShowOnlyTheirVisibleRegion() throws {
        try withFolder { folder in
            var package = WordPackage()
            package.pictures = [.init(id: "rId1", target: "media/quadrants.png")]
            package.media["media/quadrants.png"] = try WordPackage.quadrants(width: 200, height: 200)
            package.body = [
                WordPackage.paragraph(
                    WordPackage.drawing("rId1", width: 60, height: 120, crop: #"<a:srcRect l="50000"/>"#)),
                WordPackage.paragraph(WordPackage.text("Band")),
                WordPackage.paragraph(
                    WordPackage.drawing("rId1", width: 120, height: 90, crop: #"<a:srcRect t="25000"/>"#)),
            ]
            let url = folder.appending(path: "cropped.docx")
            try package.write(to: url)
            let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
            #expect(omitted == 0)
            let document = try #require(PDFDocument(data: pdf))
            let page = try RenderedPage(try #require(quartz(pdf).page(at: 1)))
            let split = try wordBounds("Band", in: document).minY
            let colors = WordPackage.quadrantColors
            let halves = page.bounds(of: colors, tolerance: 3, rows: 0..<split)
            #expect(halves[0] == nil && halves[2] == nil, "left half cropped away: \(halves)")
            let green = try #require(halves[1])
            let yellow = try #require(halves[3])
            for bounds in [green, yellow] {
                #expect(abs(bounds.width - 60) <= 1 && abs(bounds.height - 60) <= 1, "\(bounds)")
            }
            #expect(abs(yellow.minY - green.maxY) <= 1)

            let band = page.bounds(of: colors, tolerance: 3, rows: split..<CGFloat.infinity)
            let quarters = try band.map { try #require($0) }
            // Red and green fill a third.
            for (index, bounds) in quarters.enumerated() {
                let height: CGFloat = index < 2 ? 30 : 60
                #expect(abs(bounds.width - 60) <= 1 && abs(bounds.height - height) <= 1, "\(index) \(bounds)")
            }
            #expect(quarters[0].minX < quarters[1].minX && quarters[0].maxY < quarters[2].maxY)
        }
    }

    /// Grids name quadrant colours, rows top first.
    @Test func turnedAndFlippedPicturesKeepTheirOrientation() throws {
        try withFolder { folder in
            var package = WordPackage()
            package.pictures = [.init(id: "rId1", target: "media/quadrants.png")]
            package.media["media/quadrants.png"] = try WordPackage.quadrants(width: 240, height: 120)
            let cases: [(transform: String, box: CGSize, grid: [[Int]])] = [
                (#" rot="5400000""#, CGSize(width: 60, height: 120), [[2, 0], [3, 1]]),
                (#" rot="10800000""#, CGSize(width: 120, height: 60), [[3, 2], [1, 0]]),
                (#" flipH="1""#, CGSize(width: 120, height: 60), [[1, 0], [3, 2]]),
                (#" rot="16200000" flipV="1""#, CGSize(width: 60, height: 120), [[3, 1], [2, 0]]),
            ]
            for (index, turn) in cases.enumerated() {
                package.body += [
                    WordPackage.paragraph(WordPackage.text("Case\(index)")),
                    WordPackage.paragraph(
                        WordPackage.drawing("rId1", width: 120, height: 60, transform: turn.transform)),
                ]
            }
            let url = folder.appending(path: "turned.docx")
            try package.write(to: url)
            let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
            #expect(omitted == 0)
            let document = try #require(PDFDocument(data: pdf))
            let page = try RenderedPage(try #require(quartz(pdf).page(at: 1)))
            for (index, turn) in cases.enumerated() {
                let top = try wordBounds("Case\(index)", in: document).maxY
                let bottom = index + 1 < cases.count ? try wordBounds("Case\(index + 1)", in: document).minY : 792
                let found = try page.bounds(of: WordPackage.quadrantColors, tolerance: 3, rows: top..<bottom).map {
                    try #require($0, "case \(index)")
                }
                let box = found.dropFirst().reduce(found[0]) { $0.union($1) }
                #expect(abs(box.width - turn.box.width) <= 1 && abs(box.height - turn.box.height) <= 1, "\(box)")
                for (row, colors) in turn.grid.enumerated() {
                    for (column, color) in colors.enumerated() {
                        let quadrant = found[color]
                        #expect(
                            abs(quadrant.minX - (box.minX + CGFloat(column) * box.width / 2)) <= 1
                                && abs(quadrant.minY - (box.minY + CGFloat(row) * box.height / 2)) <= 1,
                            "case \(index) colour \(color) at \(quadrant) in \(box)")
                    }
                }
            }
        }
    }

    @Test func groupedPicturesTakeTheirOwnSizes() throws {
        try withFolder { folder in
            var package = WordPackage()
            let colors: [[UInt8]] = [[230, 20, 20], [20, 40, 230]]
            for (index, color) in colors.enumerated() {
                package.pictures.append(.init(id: "rId\(index)", target: "media/g\(index).png"))
                package.media["media/g\(index).png"] = try WordPackage.picture(
                    CGColor(
                        srgbRed: CGFloat(color[0]) / 255, green: CGFloat(color[1]) / 255,
                        blue: CGFloat(color[2]) / 255, alpha: 1),
                    width: 40, height: 40, type: .png)
            }
            package.body = [
                WordPackage.paragraph(
                    WordPackage.text("Group "),
                    WordPackage.group(
                        width: 150, height: 50, scale: 0.5,
                        [
                            WordPackage.pictureElement("rId0", width: 200, height: 100),
                            WordPackage.pictureElement("rId1", width: 100, height: 100),
                        ]))
            ]
            let url = folder.appending(path: "group.docx")
            try package.write(to: url)
            let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
            #expect(omitted == 0)
            let page = try RenderedPage(try #require(quartz(pdf).page(at: 1)))
            let found = try page.bounds(of: colors, tolerance: 3).map { try #require($0) }
            #expect(abs(found[0].width - 100) <= 1 && abs(found[0].height - 50) <= 1, "\(found[0])")
            #expect(abs(found[1].width - 50) <= 1 && abs(found[1].height - 50) <= 1, "\(found[1])")
            #expect(readsBefore(found[0], found[1]))
        }
    }

    /// Random tails stand in for photo bytes.
    @Test func photoSizedDocumentsConvertWithinTheirOwnLimits() throws {
        try withFolder { folder in
            let mebibyte = 1_024 * 1_024
            var package = WordPackage()
            for index in 0..<12 {
                var photo = try WordPackage.picture(
                    CGColor(srgbRed: CGFloat(index) / 12, green: 0.5, blue: 0.8, alpha: 1), width: 40, height: 30,
                    type: .png)
                var random = SeededRandom(seed: UInt64(index + 1))
                let tail = (0..<3 * mebibyte / 8).map { _ in random.next() }
                tail.withUnsafeBytes { photo.append(contentsOf: $0) }
                package.pictures.append(.init(id: "rId\(index)", target: "media/photo\(index).png"))
                package.media["media/photo\(index).png"] = photo
                package.body.append(
                    WordPackage.paragraph(
                        WordPackage.text("Photo \(index) "), WordPackage.drawing("rId\(index)", width: 40, height: 30)))
            }
            let photos = folder.appending(path: "photos.docx")
            try package.write(to: photos)
            #expect(try FileManager.default.attributesOfItem(atPath: photos.path)[.size] as? Int ?? 0 > 32 * mebibyte)
            let (pdf, omitted) = try AttributedDocument.convert(photos, toPDF: true)
            #expect(omitted == 0)
            #expect(imageCount(try quartz(pdf)) == 12)

            var expanding = WordPackage()
            expanding.pictures = [.init(id: "rId1", target: "media/huge.png")]
            var huge = try WordPackage.picture(
                CGColor(srgbRed: 0.1, green: 0.5, blue: 0.8, alpha: 1), width: 4, height: 4, type: .png)
            huge.append(Data(count: 97 * mebibyte))
            expanding.media["media/huge.png"] = huge
            expanding.body = [WordPackage.paragraph(WordPackage.drawing("rId1", width: 4, height: 4))]
            let expanded = folder.appending(path: "expanded.docx")
            try expanding.write(to: expanded)
            #expect(throws: EngineError.invalidInput(.tooLarge(limitBytes: Int64(96 * mebibyte)))) {
                try AttributedDocument.convert(expanded, toPDF: true)
            }

            let oversized = folder.appending(path: "oversized.docx")
            try Data(count: 64 * mebibyte + 1).write(to: oversized)
            #expect(throws: EngineError.invalidInput(.tooLarge(limitBytes: Int64(64 * mebibyte)))) {
                try AttributedDocument.convert(oversized, toPDF: true)
            }
            let odt = folder.appending(path: "oversized.odt")
            try Data(count: 8 * mebibyte + 1).write(to: odt)
            #expect(throws: EngineError.invalidInput(.tooLarge(limitBytes: Int64(8 * mebibyte)))) {
                try AttributedDocument.convert(odt, toPDF: true)
            }
        }
    }

    @Test func smallJPEGsAreEmbeddedAsTheyAre() throws {
        try withFolder { folder in
            let jpeg = try WordPackage.picture(
                CGColor(srgbRed: 0.8, green: 0.3, blue: 0.1, alpha: 1), width: 100, height: 50, type: .jpeg)
            var package = WordPackage()
            package.pictures = [.init(id: "rId1", target: "media/small.jpeg")]
            package.media["media/small.jpeg"] = jpeg
            package.body = [
                WordPackage.paragraph(WordPackage.drawing("rId1", width: 50, height: 25)),
                WordPackage.paragraph(
                    WordPackage.drawing("rId1", width: 50, height: 25, transform: #" rot="5400000""#)),
            ]
            let url = folder.appending(path: "small.docx")
            try package.write(to: url)
            let (pdf, omitted) = try AttributedDocument.convert(url, toPDF: true)
            #expect(omitted == 0)
            #expect(imageStreams(try quartz(pdf)) == [jpeg])
        }
    }

    private func wordBounds(_ text: String, in document: PDFDocument) throws -> CGRect {
        let selection = try #require(document.findString(text, withOptions: []).first)
        let bounds = selection.bounds(for: try #require(document.page(at: 0)))
        return CGRect(x: bounds.minX, y: 792 - bounds.maxY, width: bounds.width, height: bounds.height)
    }

    private func pictureBounds(
        _ source: Source, on page: RenderedPage, rows: Range<CGFloat> = 0..<CGFloat.infinity
    ) throws -> CGRect {
        let bounds = try #require(page.bounds(of: [source.color], tolerance: source.tolerance, rows: rows)[0])
        #expect(abs(bounds.width - source.points.width) <= 1, "\(source.name) width \(bounds.width)")
        #expect(abs(bounds.height - source.points.height) <= 1, "\(source.name) height \(bounds.height)")
        let black = page.color(at: CGPoint(x: bounds.minX + bounds.width / 4, y: bounds.minY + bounds.height / 4))
        #expect(black.allSatisfy { $0 < 40 }, "\(source.name) top-left quadrant \(black)")
        let field = page.color(at: CGPoint(x: bounds.maxX - bounds.width / 4, y: bounds.maxY - bounds.height / 4))
        #expect(
            zip(field, source.color).allSatisfy { abs(Int($0) - Int($1)) <= source.tolerance },
            "\(source.name) colour \(field)")
        return bounds
    }

    /// Shared baselines read left to right.
    private func readsBefore(_ earlier: CGRect, _ later: CGRect) -> Bool {
        let lineTolerance: CGFloat = 6
        if abs(earlier.maxY - later.maxY) <= lineTolerance { return earlier.minX < later.minX }
        return earlier.maxY < later.maxY
    }

    private func quartz(_ pdf: Data) throws -> CGPDFDocument {
        let provider = try #require(CGDataProvider(data: pdf as CFData))
        return try #require(CGPDFDocument(provider))
    }

    private func imageCount(_ document: CGPDFDocument) -> Int { imageStreams(document).count }

    /// AppKit may nest images inside forms.
    private func imageStreams(_ document: CGPDFDocument) -> Set<Data> {
        var images = Set<Data>()
        func visit(_ resources: CGPDFDictionaryRef) {
            var objects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else { return }
            var streams: [CGPDFStreamRef] = []
            CGPDFDictionaryApplyBlock(
                objects,
                { _, value, _ in
                    var stream: CGPDFStreamRef?
                    if CGPDFObjectGetValue(value, .stream, &stream), let stream { streams.append(stream) }
                    return true
                }, nil)
            for stream in streams {
                guard let dictionary = CGPDFStreamGetDictionary(stream) else { continue }
                var subtype: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype else { continue }
                var format = CGPDFDataFormat.raw
                if String(cString: subtype) == "Image", let encoded = CGPDFStreamCopyData(stream, &format) {
                    images.insert(encoded as Data)
                }
                var nested: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(dictionary, "Resources", &nested), let nested { visit(nested) }
            }
        }
        for number in 1...max(1, document.numberOfPages) {
            var resources: CGPDFDictionaryRef?
            if let page = document.page(at: number)?.dictionary,
                CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources
            {
                visit(resources)
            }
        }
        return images
    }

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let url = try TestTemporaryFolders.makeFolder()
        try body(url)
        try FileManager.default.removeItem(at: url)
    }

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let url = try TestTemporaryFolders.makeFolder()
        try await body(url)
        try FileManager.default.removeItem(at: url)
    }
}
