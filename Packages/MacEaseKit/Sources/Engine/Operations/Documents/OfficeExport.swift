import CoreGraphics
import Foundation
import Synchronization

enum OfficeExport {
    private static let residentLimit: UInt64 = 1_024 * 1_024 * 1_024
    private static let invalid = EngineError.presentationExport(.unreadable)

    static func convert(
        _ source: URL, to format: DocumentOutput, in directory: URL, executable: URL?
    ) async throws -> [StagedFile] {
        let word = source.pathExtension.lowercased() == "docx"
        let input = directory.appending(path: word ? "source.docx" : "source.pptx")
        let slides = try prepare(source, snapshot: input, word: word)
        defer { try? FileManager.default.removeItem(at: input) }
        let base = source.deletingPathExtension().lastPathComponent
        let suffix = format.rawValue
        let images = [.png, .jpg, .svg].contains(format)
        let output = directory.appending(path: images ? "pages" : "result." + suffix)
        let pages: Int
        if let slides {
            pages = slides
        } else if images {
            struct Info: Decodable { let pageCount: Int }
            let data = try await run(["info", input.path, "--json"], in: directory, executable: executable)
            guard let info = try? JSONDecoder().decode(Info.self, from: data), info.pageCount > 0 else { throw invalid }
            pages = info.pageCount
        } else {
            pages = 1
        }
        guard pages <= AttributedDocument.maximumPages else { throw EngineError.presentationExport(.resourceLimit) }
        try await run(
            ["export", input.path, "--format", format == .jpg ? "jpeg" : suffix, "-o", output.path],
            in: directory, executable: executable)
        if images {
            let names = try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
            guard names.count == pages else { throw invalid }
            return try names.enumerated().map { index, file in
                try Task.checkCancellation()
                guard file == String(format: "page-%04d.", index + 1) + suffix else { throw invalid }
                let url = output.appending(path: file)
                let name =
                    pages == 1
                    ? base + "." + suffix
                    : StagedFile.numberedName(
                        base: base, index: index, count: pages, extension: suffix)
                return StagedFile(url: url, name: name, check: format == .svg ? .svg : .image)
            }
        }
        if format == .pdf { try verifyPDF(output, pages: pages) }
        if format == .html { try protectHTML(output, word: word) }
        if format == .md { try protectMarkdown(output) }
        return [StagedFile(url: output, name: base + "." + suffix, check: format == .pdf ? .pdf : .text(.utf8))]
    }

    private static func protectMarkdown(_ output: URL) throws {
        let data = try ConversionInput.read(output, limit: AttributedDocument.maximumExpandedBytes)
        guard let markdown = String(data: data, encoding: .utf8) else { throw invalid }
        // Office text can become automatic embeds.
        let safe = markdown.replacingOccurrences(of: "![", with: "&#33;&#91;", options: .literal)
            .replacingOccurrences(of: "<", with: "&lt;", options: .literal)
        try Task.checkCancellation()
        if safe != markdown { try Data(safe.utf8).write(to: output, options: .atomic) }
    }

    private static func protectHTML(_ output: URL, word: Bool) throws {
        let policy = """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
            """
        if word {
            // Word HTML omits the presentation policy.
            let prefix = Data("<!DOCTYPE html>\n<html>\n<head>\n<meta charset=\"utf-8\">\n".utf8)
            let limit = AttributedDocument.maximumExpandedBytes + 2 * AttributedDocument.maximumOfficeMediaBytes
            var data = try ConversionInput.read(output, limit: limit)
            guard data.starts(with: prefix) else { throw invalid }
            data.insert(contentsOf: (policy + "\n").utf8, at: prefix.count)
            try Task.checkCancellation()
            try data.write(to: output, options: .atomic)
        } else {
            let reader = try FileHandle(forReadingFrom: output)
            defer { try? reader.close() }
            let head = String(decoding: try reader.read(upToCount: 512) ?? Data(), as: UTF8.self)
            guard head.contains(policy) else { throw invalid }
        }
    }

    @discardableResult
    static func run(_ arguments: [String], in directory: URL, executable: URL?) async throws -> Data {
        guard let tool = executable ?? Bundle.main.resourceURL?.appending(path: "swiftoffice"),
            tool.isFileURL, FileManager.default.isExecutableFile(atPath: tool.path)
        else { throw EngineError.presentationExport(.unavailable) }
        let limited = Mutex(false)
        let runner = MediaToolProcess()
        let monitor = MediaToolProcess.Monitor(interval: .milliseconds(100)) { [weak runner] in
            runner?.enforceResidentLimit(residentLimit, failure: .presentationExport(.resourceLimit))
        }
        let expanded = AttributedDocument.maximumExpandedBytes + AttributedDocument.maximumOfficeMediaBytes
        do {
            let result = try await runner.runTyped(
                executable: tool,
                arguments: arguments + [
                    "--limit", "maxArchiveSize=\(AttributedDocument.maximumOfficeFileBytes)",
                    "--limit", "maxTotalUncompressedSize=\(expanded)",
                    "--limit", "maxEntryCount=\(AttributedDocument.maximumEntries)",
                    "--limit", "maxSlideCount=\(AttributedDocument.maximumPages)",
                ],
                directory: directory, tools: nil, includeTLSCertificate: false,
                noProgressTimeout: .seconds(120), monitor: monitor
            ) { line in
                if line.hasPrefix("error: A safety limit was exceeded:")
                    || line.hasPrefix("warning: The pages could not be counted: A safety limit was exceeded:")
                {
                    limited.withLock { $0 = true }
                }
            }
            try Task.checkCancellation()
            if limited.withLock({ $0 }) { throw EngineError.presentationExport(.resourceLimit) }
            return result.stdout
        } catch let failure as MediaToolProcess.Failure {
            if limited.withLock({ $0 }) { throw EngineError.presentationExport(.resourceLimit) }
            switch failure {
            case .timedOut, .outputLimitExceeded: throw EngineError.presentationExport(.resourceLimit)
            case .diskFull, .permissionDenied: throw failure.engineError(path: directory.path)
            default: throw invalid
            }
        }
    }

    static func verifyPDF(_ output: URL, pages: Int? = nil) throws {
        guard let pdf = CGPDFDocument(output as CFURL), !pdf.isEncrypted, pdf.numberOfPages > 0,
            pages == nil || pdf.numberOfPages == pages
        else { throw invalid }
        guard pdf.numberOfPages <= AttributedDocument.maximumPages else {
            throw EngineError.presentationExport(.resourceLimit)
        }
        for index in 1...pdf.numberOfPages {
            try Task.checkCancellation()
            guard let box = pdf.page(at: index)?.getBoxRect(.mediaBox), !box.isEmpty,
                box.width.isFinite, box.height.isFinite
            else { throw invalid }
        }
    }

    private static func prepare(_ url: URL, snapshot: URL, word: Bool) throws -> Int? {
        let bytes = try ConversionInput.read(url, limit: AttributedDocument.maximumOfficeFileBytes)
        let package = try AttributedDocument.validatedParts(bytes, format: word ? .wordExport : .presentation)
        let target = word ? "word/document.xml" : "ppt/presentation.xml"
        guard let root = package.parts["_rels/.rels"], let main = package.parts[target],
            try OfficeInventory.read(root).documents == [target]
        else { throw invalid }
        let count: Int?
        if word {
            for (path, data) in package.parts where path.hasPrefix("word/") && path.hasSuffix(".xml") {
                _ = try OfficeInventory.read(data)
            }
            count = nil
        } else {
            count = try slideCount(main, package: package)
        }
        try Task.checkCancellation()
        try bytes.write(to: snapshot, options: .withoutOverwriting)
        return count
    }

    static func partPath(_ target: String, relativeTo folder: String) -> String? {
        guard !target.isEmpty, !target.hasPrefix("//"), !target.hasSuffix("/"),
            !target.contains(where: { "%#?\\:".contains($0) })
        else { return nil }
        var components = folder.isEmpty || target.hasPrefix("/") ? [] : [folder]
        for part in target.split(separator: "/") where part != "." {
            if part == ".." {
                guard components.popLast() != nil else { return nil }
            } else {
                components.append(String(part))
            }
        }
        guard !components.isEmpty else { return nil }
        return components.joined(separator: "/").lowercased()
    }

    private static func slideCount(_ main: Data, package: DocumentParts) throws -> Int {
        guard let links = package.parts["ppt/_rels/presentation.xml.rels"] else { throw invalid }
        let ids = try OfficeInventory.read(main).slides
        let count = ids.count
        guard count > 0 else { throw invalid }
        guard count <= AttributedDocument.maximumPages else { throw EngineError.presentationExport(.resourceLimit) }
        let targets = try OfficeInventory.read(links).targets
        guard ids == Set(targets.keys), Set(targets.values).count == count else { throw invalid }
        for target in targets.values {
            try Task.checkCancellation()
            guard let data = package.parts[target], try OfficeInventory.read(data).isSlide else { throw invalid }
        }
        return count
    }
}

// SwiftOffice also exports hidden slides.
private final class OfficeInventory: NSObject, XMLParserDelegate {
    private var depth = 0
    private var inSlideList = false
    private var hidden: PresentationExportFailure?
    var documents: [String] = []
    private var relationshipIDs = Set<String>()
    private var namespaces: [String: [String]] = [:]
    var targets: [String: String] = [:]
    var slides = Set<String>()
    var isSlide = false

    static func read(_ data: Data) throws -> OfficeInventory {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        let inventory = OfficeInventory()
        parser.delegate = inventory
        let parsed = parser.parse()
        try Task.checkCancellation()
        if let hidden = inventory.hidden { throw EngineError.presentationExport(hidden) }
        guard parsed else { throw EngineError.presentationExport(.unreadable) }
        return inventory
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        namespaces[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = namespaces[prefix]?.popLast()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        depth += 1
        guard depth <= 64, !Task.isCancelled else {
            parser.abortParsing()
            return
        }
        func enabled(_ key: Substring, default fallback: Bool) -> Bool {
            let values = attributes.filter { $0.key.split(separator: ":").last == key }.values
            return values.isEmpty
                ? fallback : values.contains { !["0", "false", "off", "f"].contains($0.lowercased()) }
        }
        if ["del", "delText", "moveFrom"].contains(elementName)
            || (["vanish", "webHidden", "hidden"].contains(elementName) && enabled("val", default: true))
            || (["cNvPr", "docPr"].contains(elementName) && enabled("hidden", default: false))
        {
            hidden = .hiddenContent
            parser.abortParsing()
        } else if depth == 1, elementName == "sld" {
            isSlide = true
            for (key, value) in attributes where key.split(separator: ":").last == "show" {
                if !["1", "true", "on", "t"].contains(value.lowercased()) {
                    hidden = .hiddenSlides
                    parser.abortParsing()
                }
            }
        } else if depth == 2, elementName == "sldIdLst" {
            inSlideList = true
        } else if depth == 3, inSlideList, elementName == "sldId" {
            let references = attributes.filter { $0.key.hasSuffix(":id") }
            guard references.count == 1, let reference = references.first, !reference.value.isEmpty,
                let uri = namespaces[String(reference.key.dropLast(3))]?.last,
                uri == "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                    || uri == "http://purl.oclc.org/ooxml/officeDocument/relationships",
                slides.insert(reference.value).inserted
            else { return parser.abortParsing() }
        } else if depth == 2, elementName == "Relationship" {
            guard let id = attributes["Id"], !id.isEmpty, relationshipIDs.insert(id).inserted,
                let type = attributes["Type"], let target = attributes["Target"]
            else { return parser.abortParsing() }
            let document = type.hasSuffix("/officeDocument")
            guard document || type.hasSuffix("/slide") else { return }
            guard attributes["TargetMode"] != "External",
                let path = OfficeExport.partPath(target, relativeTo: document ? "" : "ppt")
            else { return parser.abortParsing() }
            if document { documents.append(path) } else { targets[id] = path }
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if depth == 2 { inSlideList = false }
        depth -= 1
    }
}
