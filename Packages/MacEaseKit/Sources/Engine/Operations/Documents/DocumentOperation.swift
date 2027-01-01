import Foundation
import MenuCatalog

public enum DocumentOutput: String, Codable, Hashable, Sendable {
    case pdf, txt, png, jpg, svg, md, html, csv, tsv
}

enum DocumentPlanner {
    static func batch(_ output: DocumentOutput, inputs: [URL], officeTool: URL? = nil) -> Batch {
        let work = inputs.map { url in
            OperationPlanner.validated(url, kind: .document) { context in
                let suffix = url.pathExtension.lowercased()
                if suffix == "xlsx" {
                    guard [.pdf, .csv, .tsv].contains(output) else {
                        throw EngineError.invalidInput(.unsupportedFileType)
                    }
                    let files = try await SpreadsheetExport.convert(
                        url, to: output, in: context.stagingDirectory(for: url), executable: officeTool)
                    context.warn(output == .pdf ? .spreadsheetLayoutChanged : .spreadsheetValuesOnly)
                    return .derived(nextTo: url, outputs: files)
                }
                guard output != .csv, output != .tsv else { throw EngineError.invalidInput(.unsupportedFileType) }
                if suffix == "pptx" || (suffix == "docx" && output != .pdf && output != .txt) {
                    let files = try await OfficeExport.convert(
                        url, to: output, in: context.stagingDirectory(for: url), executable: officeTool)
                    context.warn(suffix == "pptx" ? .presentationLayoutChanged : .documentLayoutChanged)
                    return .derived(nextTo: url, outputs: files)
                }
                guard output == .pdf || output == .txt else { throw EngineError.invalidInput(.unsupportedFileType) }
                let name = url.deletingPathExtension().lastPathComponent + "." + output.rawValue
                let (bytes, omittedImages) = try AttributedDocument.convert(url, toPDF: output == .pdf)
                try Task.checkCancellation()
                let staged = try context.stagingURL(for: url, name: name)
                try bytes.write(to: staged)
                context.warn(.documentLayoutChanged)
                if omittedImages > 0 { context.warn(.documentImagesOmitted(count: omittedImages)) }
                return .derived(
                    nextTo: url,
                    outputs: [StagedFile(url: staged, name: name, check: output == .pdf ? .pdf : .text(.utf8))])
            }
        }
        return Batch(operation: .documentConvert, items: work)
    }

    static func propertyLists(inputs: [URL]) -> Batch {
        let work = inputs.map { url in
            OperationPlanner.validated(url, kind: .plist) { context in
                let text = try PropertyListConversion.json(
                    from: ConversionInput.read(url), indent: context.settings.text.jsonIndent.unit)
                let name = url.deletingPathExtension().lastPathComponent + ".json"
                let staged = try context.stagingURL(for: url, name: name)
                try Data(text.utf8).write(to: staged)
                context.warn(.structuredTextFormattingLost)
                return .derived(nextTo: url, outputs: [StagedFile(url: staged, name: name, check: .text(.utf8))])
            }
        }
        return Batch(operation: .plistConvert, items: work)
    }
}
