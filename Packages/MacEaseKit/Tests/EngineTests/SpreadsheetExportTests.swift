import Formats
import Foundation
import PDFKit
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct SpreadsheetExportTests {
    private static let tool = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Vendor/build/swiftoffice")

    @Test(arguments: [DocumentOutput.csv, .tsv, .pdf])
    func exportsEverySheetInTabOrder(_ format: DocumentOutput) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let workbook = try makeWorkbook(in: folder, relative: format != .pdf)
        let original = try Data(contentsOf: workbook)
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let batch = DocumentPlanner.batch(format, inputs: [workbook], officeTool: Self.tool)
        var settings = Settings()
        settings.outputMode = .replace
        let result = await engine.run(batch, settings: settings) { _ in }
        guard case .succeeded(let files, let warnings) = result.outcomes.first else {
            Issue.record("Workbook conversion failed: \(result.outcomes)")
            return
        }
        #expect(try Data(contentsOf: workbook) == original)
        if format == .pdf {
            #expect(files.map(\.lastPathComponent) == ["Budget.pdf"])
            #expect(warnings == [.spreadsheetLayoutChanged])
            let file = try #require(files.first)
            let pdf = try #require(PDFDocument(url: file))
            #expect(pdf.pageCount == 2)
            #expect(pdf.page(at: 0)?.string?.contains("Opening") == true)
            #expect(pdf.page(at: 1)?.string?.contains("24") == true)
        } else {
            #expect(warnings == [.spreadsheetValuesOnly])
            let suffix = format.rawValue
            #expect(files.map(\.lastPathComponent) == ["Budget 1.\(suffix)", "Budget 2.\(suffix)"])
            let separator = format == .csv ? "," : "\t"
            let contents = try files.map { try String(contentsOf: $0, encoding: .utf8) }
            #expect(contents == ["Opening\(separator)-15", "'=1+1\(separator)24"])
        }
    }

    @Test(arguments: ["hidden", "veryHidden", "row", "column", "zeroHeight", "formattedNumber", "formattedText"])
    func hiddenDataStopsTheWholeExportBeforeRendering(_ hidden: String) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let workbook = try makeWorkbook(in: folder, hiding: hidden)
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let format: DocumentOutput = hidden == "formattedText" ? .tsv : .csv
        let batch = DocumentPlanner.batch(format, inputs: [workbook], officeTool: folder.appending(path: "missing"))
        let result = await engine.run(batch, settings: Settings()) { _ in }
        guard case .failed(.presentationExport(.hiddenCells)) = result.outcomes.first else {
            Issue.record("Unexpected outcome: \(result.outcomes)")
            return
        }
        let leaves = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!leaves.contains { $0.hasSuffix("." + format.rawValue) })
    }

    private func makeWorkbook(in folder: URL, hiding: String = "", relative: Bool = false) throws -> URL {
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006"
        let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let type = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        let state = ["hidden", "veryHidden"].contains(hiding) ? hiding : "visible"
        let first = relative ? "./worksheets/sheet1.xml" : "worksheets/sheet1.xml"
        let second = relative ? "../xl/worksheets/sheet2.xml" : "/xl/worksheets/sheet2.xml"
        var files = [
            "[Content_Types].xml": """
            <Types xmlns="\(package)/content-types">
            <Default Extension="xml" ContentType="application/xml"/>
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Override PartName="/xl/workbook.xml" ContentType="\(type).sheet.main+xml"/>
            <Override PartName="/xl/styles.xml" ContentType="\(type).styles+xml"/>
            <Override PartName="/xl/worksheets/sheet1.xml" ContentType="\(type).worksheet+xml"/>
            <Override PartName="/xl/worksheets/sheet2.xml" ContentType="\(type).worksheet+xml"/>
            </Types>
            """,
            "_rels/.rels": """
            <Relationships xmlns="\(package)/relationships">
            <Relationship Id="a" Type="\(office)/officeDocument" Target="xl/workbook.xml"/>
            </Relationships>
            """,
            "xl/workbook.xml": """
            <workbook xmlns="\(ns)" xmlns:r="\(office)"><sheets>
            <sheet name="First" sheetId="1" r:id="one"/>
            <sheet name="Second" sheetId="2" r:id="two" state="\(state)"/>
            </sheets></workbook>
            """,
            "xl/_rels/workbook.xml.rels": """
            <Relationships xmlns="\(package)/relationships">
            <Relationship Id="two" Type="\(office)/worksheet" Target="\(second)"/>
            <Relationship Id="one" Type="\(office)/worksheet" Target="\(first)"/>
            <Relationship Id="styles" Type="\(office)/styles" Target="styles.xml"/>
            </Relationships>
            """,
            "xl/styles.xml": """
            <styleSheet xmlns="\(ns)">
            <numFmts count="1"><numFmt numFmtId="164" formatCode=";;;"/></numFmts>
            <cellXfs count="2"><xf numFmtId="0"/><xf numFmtId="164" applyNumberFormat="1"/></cellXfs>
            </styleSheet>
            """,
        ]
        for number in 1...2 {
            let hide = number == 2 ? hiding : ""
            let row = hide == "row" ? #" hidden="1""# : ""
            let column = hide == "column" ? #"<cols><col min="1" max="1" hidden="true"/></cols>"# : ""
            let properties = hide == "zeroHeight" ? #"<sheetFormatPr zeroHeight="1"/>"# : ""
            files["xl/worksheets/sheet\(number).xml"] = """
                <worksheet xmlns="\(ns)">\(properties)\(column)<sheetData><row r="1"\(row)>
                <c r="A1" s="\(hide == "formattedText" ? 1 : 0)" t="inlineStr">
                <is><t>\(number == 1 ? "Opening" : "=1+1")</t></is></c>
                <c r="B1" s="\(hide == "formattedNumber" ? 1 : 0)"><v>\(number == 1 ? "-15" : "24")</v></c>
                </row></sheetData></worksheet>
                """
        }
        let source = folder.appending(path: "parts", directoryHint: .isDirectory)
        for (name, xml) in files {
            let file = source.appending(path: name)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(xml.utf8).write(to: file)
        }
        let workbook = folder.appending(path: "Budget.XLSX")
        let roots = try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        try ArchiveWriter.write(roots, to: workbook, format: .zip, progress: { _ in }, skipping: { _ in false })
        return workbook
    }
}
