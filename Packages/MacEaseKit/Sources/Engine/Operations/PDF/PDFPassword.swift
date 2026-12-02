import CoreGraphics
import Foundation
import MenuCatalog
import PDFKit

public struct PDFPasswordSession: Sendable {
    public let source: URL
    public let isEncrypted: Bool
    public let requiresPassword: Bool
    private let sourceStamp: FileStamp

    public static func open(_ source: URL) throws -> PDFPasswordSession {
        try OperationPlanner.validateInput(source)
        let stamp = try FileStamp(of: source, includingIdentity: true)
        guard let document = PDFDocument(url: source) else { throw EngineError.decodeFailed("PDF does not open") }
        guard document.isLocked || document.pageCount > 0 else { throw EngineError.invalidInput(.emptyInput) }
        guard stamp.matchesIdentity(source.path) else { throw EngineError.retryInputChanged }
        return PDFPasswordSession(
            source: source, isEncrypted: document.isEncrypted, requiresPassword: document.isLocked, sourceStamp: stamp)
    }

    public static func acceptsNewPassword(_ password: String) -> Bool {
        let bytes = password.utf8
        return (1...32).contains(bytes.count) && bytes.allSatisfy { (0x20...0x7E).contains($0) }
    }

    public func batch(password: String, settings: Settings) throws -> Batch {
        guard isEncrypted || Self.acceptsNewPassword(password) else {
            throw EngineError.invalidInput(.malformed(String(localized: "Use 1–32 printable ASCII characters.")))
        }
        _ = try unlockedDocument(password: password)
        var workItem = OperationPlanner.validated(source, kind: .pdf) { context in
            let document = try unlockedDocument(password: password)
            let before = PDFEditSnapshot(document)
            let name = source.lastPathComponent
            let staged = try context.stagingURL(for: source, name: name)
            let options: [PDFDocumentWriteOption: Any]
            if isEncrypted {
                // PDFKit otherwise retains the original encryption.
                options = [PDFDocumentWriteOption(rawValue: kCGPDFContextUserPassword as String): ""]
            } else {
                options = [
                    .ownerPasswordOption: password, .userPasswordOption: password,
                    PDFDocumentWriteOption(rawValue: kCGPDFContextEncryptionKeyLength as String): 128,
                ]
            }
            try Task.checkCancellation()
            try PDFEditing.write(document, to: staged, options: options)
            guard let output = PDFDocument(url: staged),
                isEncrypted
                    ? !output.isEncrypted
                    : output.isEncrypted && output.isLocked && output.unlock(withPassword: password),
                PDFEditSnapshot(output) == before
            else { throw EngineError.encodeFailed("PDF protection or content changed during export") }
            let check: OutputCheck = isEncrypted ? .pdf : .encryptedPDF
            return .replace(original: source, output: StagedFile(url: staged, name: name, check: check))
        }
        workItem.requiredInputStamps = [source: sourceStamp]
        if settings.outputMode == .newFile {
            workItem.newFileNaming = .edit(isEncrypted ? "unlocked" : "protected")
        }
        return Batch(operation: .pdfPassword, items: [workItem])
    }

    private func unlockedDocument(password: String) throws -> PDFDocument {
        guard sourceStamp.matchesIdentity(source.path) else { throw EngineError.retryInputChanged }
        guard let document = PDFDocument(url: source) else { throw EngineError.decodeFailed("PDF does not open") }
        if document.isLocked, !document.unlock(withPassword: password) {
            throw EngineError.protectionAuthenticationFailed
        }
        guard document.pageCount > 0 else { throw EngineError.invalidInput(.emptyInput) }
        guard sourceStamp.matchesIdentity(source.path) else { throw EngineError.retryInputChanged }
        return document
    }
}
