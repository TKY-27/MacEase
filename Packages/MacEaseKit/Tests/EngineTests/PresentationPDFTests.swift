import Formats
import Foundation
import PDFKit
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct PresentationPDFTests {
    private static let tool = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Vendor/build/swiftoffice")

    @Test func mixedOfficeFilesDeriveSeparatePDFs() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let deck = try makeDeck(in: folder)
        let docx = folder.appending(path: "Word.docx")
        var document = WordPackage()
        document.body = [WordPackage.paragraph(WordPackage.text("Independent Word text"))]
        try document.write(to: docx)
        let inputs = [deck, docx]
        let originals = try inputs.map { try Data(contentsOf: $0) }
        let occupied = folder.appending(path: "Deck.pdf")
        let sentinel = Data("Existing output".utf8)
        try sentinel.write(to: occupied)
        var settings = Settings()
        settings.outputMode = .replace
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let batch = DocumentPlanner.batch(.pdf, inputs: inputs, officeTool: Self.tool)
        let result = await engine.run(batch, settings: settings) { _ in }
        guard result.outcomes.count == 2,
            case .succeeded(let slides, [.presentationLayoutChanged]) = result.outcomes[0],
            case .succeeded(let pages, [.documentLayoutChanged]) = result.outcomes[1]
        else {
            Issue.record("Office conversion failed: \(result.outcomes)")
            return
        }
        #expect(slides.map(\.lastPathComponent) == ["Deck (2).pdf"])
        #expect(pages.map(\.lastPathComponent) == ["Word.pdf"])
        let slideURL = try #require(slides.first)
        let pdf = try #require(PDFDocument(url: slideURL))
        #expect(pdf.pageCount == 2)
        for index in 0..<2 {
            let page = try #require(pdf.page(at: index))
            #expect(page.string?.contains("Slide \(index + 1)") == true)
            let box = page.bounds(for: .mediaBox)
            #expect(abs(box.width / box.height - 16.0 / 9.0) < 0.001)
        }
        let wordURL = try #require(pages.first)
        let word = try #require(PDFDocument(url: wordURL))
        #expect(word.string?.contains("Independent Word text") == true)
        #expect(try Data(contentsOf: occupied) == sentinel)
        #expect(try inputs.map { try Data(contentsOf: $0) } == originals)
    }

    @Test(arguments: ["0", "false", "off"])
    func hiddenSlidesNeverReachTheRenderer(_ show: String) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let deck = try makeDeck(in: folder, show: show)
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let batch = DocumentPlanner.batch(.pdf, inputs: [deck], officeTool: folder.appending(path: "missing"))
        let result = await engine.run(batch, settings: Settings()) { _ in }
        guard case .failed(.presentationExport(.hiddenSlides)) = result.outcomes.first else {
            Issue.record("Unexpected outcome: \(result.outcomes)")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "Deck.pdf").path))
    }

    @Test func refusesWordDisguisedAsSlidesAndPowerPointTableExport() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let renamed = folder.appending(path: "Word.pptx")
        try WordPackage().write(to: renamed)
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let pdf = DocumentPlanner.batch(.pdf, inputs: [renamed], officeTool: Self.tool)
        let first = await engine.run(pdf, settings: Settings()) { _ in }
        guard case .failed(.presentationExport(.unreadable)) = first.outcomes.first else {
            Issue.record("Unexpected outcome: \(first.outcomes)")
            return
        }
        let deck = try makeDeck(in: folder)
        let text = DocumentPlanner.batch(.csv, inputs: [deck], officeTool: Self.tool)
        let second = await engine.run(text, settings: Settings()) { _ in }
        guard case .failed(.invalidInput(.unsupportedFileType)) = second.outcomes.first else {
            Issue.record("Unexpected outcome: \(second.outcomes)")
            return
        }
        for name in ["Word.pdf", "Deck.csv"] {
            #expect(!FileManager.default.fileExists(atPath: folder.appending(path: name).path))
        }
    }

    @Test(arguments: [DocumentOutput.png, .jpg, .svg, .html, .md, .txt])
    func allSlidesAndWordPagesSurviveExport(_ format: DocumentOutput) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let deck = try makeDeck(in: folder)
        let docx = folder.appending(path: "Word.docx")
        var document = WordPackage()
        document.body = [WordPackage.paragraph(WordPackage.text("Word text"))]
        try document.write(to: docx)
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let batch = DocumentPlanner.batch(format, inputs: [deck, docx], officeTool: Self.tool)
        let result = await engine.run(batch, settings: Settings()) { _ in }
        guard result.outcomes.count == 2, case .succeeded(let slides, _) = result.outcomes[0],
            case .succeeded(let word, _) = result.outcomes[1]
        else {
            Issue.record("Office export failed: \(result.outcomes)")
            return
        }
        let ext = format.rawValue
        #expect(word.map(\.lastPathComponent) == ["Word.\(ext)"])
        if [.png, .jpg, .svg].contains(format) {
            #expect(slides.map(\.lastPathComponent) == ["Deck 1.\(ext)", "Deck 2.\(ext)"])
            for file in slides + word {
                let data = try Data(contentsOf: file)
                switch format {
                case .png: #expect(data.starts(with: [137, 80, 78, 71]))
                case .jpg: #expect(data.starts(with: [255, 216]))
                default: #expect(data.starts(with: "<svg ".utf8))
                }
            }
        } else {
            #expect(slides.map(\.lastPathComponent) == ["Deck.\(ext)"])
            let url = try #require(slides.first)
            let text = try String(contentsOf: url, encoding: .utf8)
            if format == .html {
                let wordURL = try #require(word.first)
                let wordHTML = try String(contentsOf: wordURL, encoding: .utf8)
                #expect(wordHTML.contains("default-src 'none'"))
                #expect(wordHTML.contains("Word text"))
                #expect(text.contains("default-src 'none'"))
                #expect(text.contains("id=\"page2\""))
            } else {
                #expect(text.contains("Slide 1"))
                #expect(text.contains("Slide 2"))
            }
        }
    }

    @Test(arguments: [
        "<w:p><w:r><w:rPr><w:vanish/></w:rPr><w:t>Private</w:t></w:r></w:p>",
        "<w:tbl><w:tr><w:trPr><w:hidden/></w:trPr><w:tc><w:p><w:r><w:t>Private</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
    ])
    func rejectsHiddenWordTextBeforeMarkdownExport(_ body: String) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let url = folder.appending(path: "Hidden.docx")
        var document = WordPackage()
        document.body = [body]
        try document.write(to: url)
        await #expect(throws: EngineError.presentationExport(.hiddenContent)) {
            _ = try await OfficeExport.convert(url, to: .md, in: folder, executable: folder.appending(path: "missing"))
        }
    }

    @Test(arguments: ["rId1", "missing", ""])
    func allSlideReferencesMustResolveOnce(_ id: String) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let deck = try makeDeck(in: folder, secondSlide: id)
        await #expect(throws: EngineError.presentationExport(.unreadable)) {
            _ = try await OfficeExport.convert(
                deck, to: .txt, in: folder, executable: folder.appending(path: "missing"))
        }
    }

    @Test func markdownKeepsLiteralImageSyntaxWithoutLoadingResources() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let payload = "![Example](https://example.invalid/a.png) &lt;img src='https://example.invalid/b.png'&gt;"
        let deck = try makeDeck(in: folder, text: payload)
        let outputs = try await OfficeExport.convert(deck, to: .md, in: folder, executable: Self.tool)
        let file = try #require(outputs.first)
        let text = try String(contentsOf: file.url, encoding: .utf8)
        let rendered = try MarkdownConversion.html(text, title: "Test")
        #expect(rendered.contains("Example"))
        #expect(rendered.contains("example.invalid/b.png"))
        #expect(!rendered.contains("<img"))
        #expect(!text.contains("<img"))
    }

    @Test func pageCountLimitWarningStopsWordImages() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let url = folder.appending(path: "Large.docx")
        var document = WordPackage()
        document.body = (0...5000).map {
            "<w:p><w:r><w:t>\($0)</w:t><w:br w:type=\"page\"/></w:r></w:p>"
        }
        try document.write(to: url)
        await #expect(throws: EngineError.presentationExport(.resourceLimit)) {
            _ = try await OfficeExport.convert(url, to: .png, in: folder, executable: Self.tool)
        }
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "pages").path))
    }

    @Test func rejectsMixedOpenDocumentAndOfficeBeforeRendering() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let deck = try makeDeck(
            in: folder,
            additional: [
                "mimetype": "application/vnd.oasis.opendocument.presentation", "content.xml": "<content/>",
            ])
        await #expect(throws: EngineError.presentationExport(.unreadable)) {
            _ = try await OfficeExport.convert(
                deck, to: .pdf, in: folder, executable: folder.appending(path: "missing"))
        }
    }

    @Test func excessiveEntryCountsAndToolLimitsAreNotCorruption() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let url = folder.appending(path: "Large.docx")
        var document = WordPackage()
        for index in 0...1024 { document.media["media/\(index).png"] = Data([0]) }
        try document.write(to: url)
        #expect(throws: EngineError.presentationExport(.resourceLimit)) {
            _ = try AttributedDocument.validatedParts(Data(contentsOf: url), format: .wordExport)
        }
        await #expect(throws: EngineError.presentationExport(.resourceLimit)) {
            _ = try await OfficeExport.run(["info", url.path], in: folder, executable: Self.tool)
        }
    }

    private func makeDeck(
        in folder: URL, show: String = "1", secondSlide: String = "rId2", text: String = "",
        additional: [String: String] = [:]
    ) throws -> URL {
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006"
        let presentation = "http://schemas.openxmlformats.org/presentationml/2006/main"
        let drawing = "http://schemas.openxmlformats.org/drawingml/2006/main"
        let type = "application/vnd.openxmlformats-officedocument.presentationml"
        var files = [
            "[Content_Types].xml": """
            <Types xmlns="\(package)/content-types">
            <Default Extension="xml" ContentType="application/xml"/>
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Override PartName="/ppt/presentation.xml" ContentType="\(type).presentation.main+xml"/>
            <Override PartName="/ppt/slides/slide1.xml" ContentType="\(type).slide+xml"/>
            <Override PartName="/ppt/slides/slide2.xml" ContentType="\(type).slide+xml"/>
            </Types>
            """,
            "_rels/.rels": """
            <Relationships xmlns="\(package)/relationships">
            <Relationship Id="rId1" Type="\(office)/officeDocument" Target="ppt/presentation.xml"/>
            </Relationships>
            """,
            "ppt/presentation.xml": """
            <p:presentation xmlns:p="\(presentation)" xmlns:r="\(office)">
            <p:sldIdLst><p:sldId id="256" r:id="rId1"/><p:sldId id="257" r:id="\(secondSlide)"/></p:sldIdLst>
            <p:sldSz cx="12192000" cy="6858000"/>
            </p:presentation>
            """,
            "ppt/_rels/presentation.xml.rels": """
            <Relationships xmlns="\(package)/relationships">
            <Relationship Id="rId1" Type="\(office)/slide" Target="./slides/slide1.xml"/>
            <Relationship Id="rId2" Type="\(office)/slide" Target="slides/slide2.xml"/>
            </Relationships>
            """,
        ]
        for number in 1...2 {
            files["ppt/slides/slide\(number).xml"] = """
                <p:sld xmlns:p="\(presentation)" xmlns:a="\(drawing)" show="\(number == 2 ? show : "1")">
                <p:cSld><p:spTree><p:sp>
                <p:nvSpPr><p:cNvPr id="2" name="Title"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>
                <p:spPr><a:xfrm><a:off x="500000" y="500000"/><a:ext cx="5000000" cy="1200000"/></a:xfrm></p:spPr>
                <p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:rPr sz="2400"/>
                <a:t>Slide \(number)\(text)</a:t></a:r></a:p></p:txBody>
                </p:sp></p:spTree></p:cSld></p:sld>
                """
        }
        files.merge(additional) { _, new in new }
        let source = folder.appending(path: "parts", directoryHint: .isDirectory)
        for (name, xml) in files {
            let file = source.appending(path: name)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(xml.utf8).write(to: file)
        }
        let deck = folder.appending(path: "Deck.PPTX")
        let roots = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        try ArchiveWriter.write(roots, to: deck, format: .zip, progress: { _ in }, skipping: { _ in false })
        return deck
    }
}
