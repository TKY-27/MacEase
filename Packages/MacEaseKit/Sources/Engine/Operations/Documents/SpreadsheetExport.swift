import Foundation

enum SpreadsheetExport {
    static func convert(
        _ source: URL, to format: DocumentOutput, in directory: URL, executable: URL?
    ) async throws -> [StagedFile] {
        let input = directory.appending(path: "source.xlsx")
        let sheets = try prepare(source, snapshot: input)
        defer { try? FileManager.default.removeItem(at: input) }

        let base = source.deletingPathExtension().lastPathComponent
        let count = format == .pdf ? 1 : sheets
        var files: [StagedFile] = []
        let suffix = format.rawValue
        var remaining = AttributedDocument.maximumExpandedBytes
        for index in 0..<count {
            try Task.checkCancellation()
            let output = directory.appending(path: "output-\(index).\(suffix)")
            var arguments = ["export", input.path, "--format", suffix, "-o", output.path]
            // SwiftOffice protects formula-like text with apostrophes.
            if format != .pdf { arguments += ["--page", String(index + 1)] }
            try await OfficeExport.run(arguments, in: directory, executable: executable)
            if format == .pdf {
                try OfficeExport.verifyPDF(output)
            } else {
                guard let bytes = try FileStamp(of: output).size, bytes <= remaining else {
                    throw EngineError.presentationExport(.resourceLimit)
                }
                remaining -= bytes
            }
            let name =
                count == 1
                ? "\(base).\(suffix)"
                : StagedFile.numberedName(base: base, index: index, count: count, extension: suffix)
            files.append(
                StagedFile(url: output, name: name, check: format == .pdf ? .pdf : .possiblyEmptyText(.utf8)))
        }
        return files
    }

    private static func prepare(_ source: URL, snapshot: URL) throws -> Int {
        let data = try ConversionInput.read(source, limit: AttributedDocument.maximumOfficeFileBytes)
        let parts = try AttributedDocument.validatedParts(data, format: .spreadsheet).parts
        let root = try SheetInventory.read(parts["_rels/.rels"], root: "Relationships")
        let workbook = try SheetInventory.read(parts["xl/workbook.xml"], root: "workbook")
        let links = try SheetInventory.read(parts["xl/_rels/workbook.xml.rels"], root: "Relationships")
        let ids = workbook.ids
        guard root.books == ["xl/workbook.xml"], !ids.isEmpty, ids.count == links.targets.count,
            Set(ids).count == ids.count, Set(links.targets.values).count == ids.count
        else { throw EngineError.presentationExport(.unreadable) }
        guard ids.count <= AttributedDocument.maximumPages else { throw EngineError.presentationExport(.resourceLimit) }
        var hiddenStyles: Set<Int> = []
        let stylePath = links.stylePath ?? "xl/styles.xml"
        if links.stylePath != nil || parts[stylePath] != nil {
            hiddenStyles = try SheetInventory.read(parts[stylePath], root: "styleSheet").hiddenStyles
        }
        for id in ids {
            guard let target = links.targets[id] else { throw EngineError.presentationExport(.unreadable) }
            _ = try SheetInventory.read(parts[target], root: "worksheet", hiddenStyles: hiddenStyles)
        }
        try Task.checkCancellation()
        try data.write(to: snapshot, options: .withoutOverwriting)
        return ids.count
    }
}

// CSV and TSV also include hidden cells.
private final class SheetInventory: NSObject, XMLParserDelegate {
    private var depth = 0
    private var root: String?
    private var hidden = false
    private var inSheets = false
    private var inCellFormats = false
    private var hiddenFormats: Set<Int> = []
    private var formats: [Int] = []
    private(set) var hiddenStyles: Set<Int> = []
    private(set) var stylePath: String?
    var books: [String] = []
    var ids: [String] = []
    var targets: [String: String] = [:]

    static func read(_ data: Data?, root: String, hiddenStyles: Set<Int> = []) throws -> SheetInventory {
        try Task.checkCancellation()
        guard let data else { throw EngineError.presentationExport(.unreadable) }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        let inventory = SheetInventory()
        inventory.hiddenStyles = hiddenStyles
        parser.delegate = inventory
        let parsed = parser.parse()
        try Task.checkCancellation()
        if inventory.hidden { throw EngineError.presentationExport(.hiddenCells) }
        guard parsed, inventory.root == root else { throw EngineError.presentationExport(.unreadable) }
        if root == "styleSheet" {
            for (index, format) in inventory.formats.enumerated() where inventory.hiddenFormats.contains(format) {
                inventory.hiddenStyles.insert(index)
            }
        }
        return inventory
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        depth += 1
        guard depth <= 64, !Task.isCancelled else { return parser.abortParsing() }
        if depth == 1 { root = elementName }
        switch elementName {
        case "Relationship" where depth == 2:
            guard let type = attributes["Type"], let target = attributes["Target"] else { return parser.abortParsing() }
            let document = type.hasSuffix("/officeDocument")
            guard document || type.hasSuffix("/worksheet") || type.hasSuffix("/styles") else { return }
            guard attributes["TargetMode"] != "External",
                let path = OfficeExport.partPath(target, relativeTo: document ? "" : "xl")
            else { return parser.abortParsing() }
            if document {
                books.append(path)
            } else if type.hasSuffix("/styles") {
                guard stylePath == nil else { return parser.abortParsing() }
                stylePath = path
            } else {
                guard let id = attributes["Id"], targets[id] == nil,
                    path.hasPrefix("xl/worksheets/"), path.hasSuffix(".xml"),
                    !path.dropFirst("xl/worksheets/".count).contains("/")
                else { return parser.abortParsing() }
                targets[id] = path
            }
        case "numFmt" where root == "styleSheet":
            if let code = attributes["formatCode"], let id = attributes["numFmtId"].flatMap(Int.init),
                code.contains(";"), code.allSatisfy({ $0.isWhitespace || $0 == ";" || $0 == "\"" })
            {
                hiddenFormats.insert(id)
            }
        case "cellXfs" where depth == 2:
            inCellFormats = true
        case "xf" where inCellFormats && depth == 3:
            formats.append(attributes["numFmtId"].flatMap(Int.init) ?? 0)
        case "c" where !hiddenStyles.isEmpty:
            hidden = hiddenStyles.contains(attributes["s"].flatMap(Int.init) ?? 0)
        case "sheets" where depth == 2:
            inSheets = true
        case "sheet" where inSheets && depth == 3:
            let references = attributes.filter { $0.key.split(separator: ":").last == "id" }
            guard references.count == 1, let id = references.first?.value, !id.isEmpty else {
                return parser.abortParsing()
            }
            ids.append(id)
            hidden = (attributes["state"] ?? "visible") != "visible"
        case "row", "col":
            hidden = Self.enabled(attributes["hidden"]) || Self.zero(attributes[elementName == "row" ? "ht" : "width"])
            if let style = attributes[elementName == "row" ? "s" : "style"].flatMap(Int.init) {
                hidden = hidden || hiddenStyles.contains(style)
            }
        case "sheetFormatPr":
            hidden =
                Self.enabled(attributes["zeroHeight"]) || Self.zero(attributes["defaultRowHeight"])
                || Self.zero(attributes["defaultColWidth"])
        default: break
        }
        if hidden { parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if depth == 2 {
            inSheets = false
            inCellFormats = false
        }
        depth -= 1
    }

    private static func enabled(_ value: String?) -> Bool {
        guard let value else { return false }
        return !["0", "false", "off", "f"].contains(value.lowercased())
    }

    private static func zero(_ value: String?) -> Bool {
        guard let value else { return false }
        return !(Double(value).map { $0 > 0 && $0.isFinite } ?? false)
    }
}
