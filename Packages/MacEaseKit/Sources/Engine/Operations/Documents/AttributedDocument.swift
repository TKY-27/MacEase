import AppKit
import CArchive
import Darwin
import Formats
import Foundation

enum AttributedDocument {
    private static let maximumFileBytes: Int64 = 8 * 1_024 * 1_024
    /// Room for original phone photos.
    static let maximumOfficeFileBytes: Int64 = 64 * 1_024 * 1_024
    static let maximumExpandedBytes: Int64 = 32 * 1_024 * 1_024
    static let maximumOfficeMediaBytes: Int64 = 96 * 1_024 * 1_024
    static let maximumEntries = 1_024
    private static let maximumPackageDepth = 64
    private static let maximumCharacters = 1_000_000
    static let maximumPages = 256
    private static let archiveBlockBytes = 64 * 1_024
    private static let pageBox = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let pageMargin: CGFloat = 54
    private static let contentBox = pageBox.insetBy(dx: pageMargin, dy: pageMargin)

    /// Also counts DOCX pictures the PDF lacks.
    static func convert(_ url: URL, toPDF: Bool) throws -> (bytes: Data, omittedImages: Int) {
        let extensionName = url.pathExtension.lowercased()
        let documentType: NSAttributedString.DocumentType
        switch extensionName {
        case "docx": documentType = .officeOpenXML
        case "odt": documentType = .openDocument
        case "rtf": documentType = .rtf
        case "rtfd": documentType = .rtfd
        default: throw EngineError.invalidInput(.unsupportedFileType)
        }

        var attributes: NSDictionary?
        let document: NSAttributedString
        var package: DocumentParts?
        if extensionName == "rtfd" {
            let wrapper = try validatedPackage(at: url)
            guard let imported = NSAttributedString(rtfdFileWrapper: wrapper, documentAttributes: &attributes) else {
                throw EngineError.decodeFailed("RTFD document cannot be opened")
            }
            document = imported
        } else {
            let isWord = extensionName == "docx"
            let source = try ConversionInput.read(url, limit: isWord ? maximumOfficeFileBytes : maximumFileBytes)
            if isWord || extensionName == "odt" {
                package = try validatedParts(source, format: isWord ? .word : .openDocument)
            }
            document = try NSAttributedString(
                data: source, options: [.documentType: documentType], documentAttributes: &attributes)
        }
        guard document.length <= maximumCharacters else {
            throw EngineError.invalidInput(.malformed("Document has too many characters"))
        }
        if !toPDF { return (Data(document.string.utf8), 0) }
        guard extensionName == "docx", let package else { return (try pdf(for: document), 0) }
        do {
            let restored = NSMutableAttributedString(attributedString: document)
            var retained = FrameMemoryBudget.retainedImages
            let omitted = try WordImages.restore(
                into: restored, from: package, fitting: contentBox.size, retaining: &retained)
            return (try pdf(for: restored), omitted)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Pictures must never fail the text.
            return (try pdf(for: document), package.media.count)
        }
    }

    private static func validatedPackage(at url: URL) throws -> FileWrapper {
        var totalBytes: Int64 = 0
        var entryCount = 0

        func visit(_ location: URL, depth: Int) throws -> FileWrapper {
            try Task.checkCancellation()
            guard depth <= maximumPackageDepth else {
                throw EngineError.invalidInput(.malformed("Document package is too deeply nested"))
            }
            var status = stat()
            guard lstat(location.path, &status) == 0 else {
                throw EngineError.decodeFailed("Document package is unavailable")
            }
            let kind = status.st_mode & S_IFMT
            if kind == S_IFDIR {
                var children: [String: FileWrapper] = [:]
                var traversalFailure: (any Error)?
                guard
                    let entries = FileManager.default.enumerator(
                        at: location, includingPropertiesForKeys: nil, options: [.skipsSubdirectoryDescendants],
                        errorHandler: { _, failure in
                            traversalFailure = failure
                            return false
                        })
                else { throw EngineError.decodeFailed("Document package cannot be enumerated") }
                while let entry = entries.nextObject() {
                    guard let child = entry as? URL else {
                        throw EngineError.decodeFailed("Document package entry is invalid")
                    }
                    entryCount += 1
                    guard entryCount <= maximumEntries else {
                        throw EngineError.invalidInput(.malformed("Document package has too many entries"))
                    }
                    children[child.lastPathComponent] = try visit(child, depth: depth + 1)
                }
                if let traversalFailure { throw traversalFailure }
                let wrapper = FileWrapper(directoryWithFileWrappers: children)
                wrapper.preferredFilename = location.lastPathComponent
                return wrapper
            } else if kind == S_IFREG {
                guard status.st_size >= 0, status.st_size <= maximumExpandedBytes - totalBytes else {
                    throw EngineError.invalidInput(.tooLarge(limitBytes: maximumExpandedBytes))
                }
                let bytes = try ConversionInput.read(location, limit: maximumExpandedBytes - totalBytes)
                totalBytes += Int64(bytes.count)
                let wrapper = FileWrapper(regularFileWithContents: bytes)
                wrapper.preferredFilename = location.lastPathComponent
                return wrapper
            } else {
                throw EngineError.invalidInput(.malformed("Document package contains a link or special file"))
            }
        }

        var status = stat()
        guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else {
            throw EngineError.invalidInput(.malformed("RTFD is not a directory"))
        }
        return try visit(url, depth: 0)
    }

    enum PackageFormat {
        case word, openDocument, presentation, spreadsheet, wordExport
    }

    /// Office media stay compressed until needed.
    static func validatedParts(_ source: Data, format: PackageFormat) throws -> DocumentParts {
        let mediaFolder: String? =
            switch format {
            case .word, .wordExport: WordImages.mediaFolder
            case .openDocument: nil
            case .presentation: "ppt/media/"
            case .spreadsheet: "xl/media/"
            }
        let officeExport = format != .word && format != .openDocument
        return try withArchive(source, seekable: officeExport) { archive in
            var entry: OpaquePointer?
            var parts: [String: Data] = [:]
            var media: [String: Int64] = [:]
            var entryCount = 0
            var totals = (parts: Int64(0), media: Int64(0))
            var buffer = [UInt8](repeating: 0, count: archiveBlockBytes)
            while true {
                try Task.checkCancellation()
                let result = archive_read_next_header(archive, &entry)
                if result == ARCHIVE_EOF { break }
                guard result == ARCHIVE_OK, let entry else {
                    throw EngineError.decodeFailed("Document archive is malformed")
                }
                guard let pathname = archive_entry_pathname(entry), let path = String(validatingCString: pathname),
                    !path.hasPrefix("/"), !path.contains("\\"),
                    !path.split(separator: "/").contains("..")
                else {
                    throw EngineError.invalidInput(.malformed("Document archive contains an unsafe path"))
                }
                entryCount += 1
                guard entryCount <= maximumEntries else {
                    if officeExport { throw EngineError.presentationExport(.resourceLimit) }
                    throw EngineError.invalidInput(.malformed("Document archive has too many entries"))
                }
                let kind = archive_entry_filetype(entry)
                guard kind == S_IFREG || kind == S_IFDIR,
                    archive_entry_symlink(entry) == nil,
                    archive_entry_hardlink(entry) == nil
                else {
                    throw EngineError.invalidInput(.malformed("Document archive contains a link or special file"))
                }
                let name = path.lowercased()
                if officeExport, kind == S_IFREG {
                    guard parts[name] == nil, media[name] == nil, !name.contains("%"),
                        !name.split(separator: "/", omittingEmptySubsequences: false).contains(where: {
                            $0.isEmpty || $0 == "."
                        })
                    else { throw EngineError.presentationExport(.unreadable) }
                }
                let isMedia = kind == S_IFREG && mediaFolder.map { name.hasPrefix($0) } == true
                let limit = isMedia ? maximumOfficeMediaBytes : maximumExpandedBytes
                let remaining = limit - (isMedia ? totals.media : totals.parts)
                let exceeded = EngineError.invalidInput(.tooLarge(limitBytes: limit))
                if archive_entry_size_is_set(entry) != 0 {
                    let claimedBytes = archive_entry_size(entry)
                    guard claimedBytes >= 0, claimedBytes <= remaining else { throw exceeded }
                }
                let read = try drain(archive, into: &buffer, limit: remaining, exceeded: exceeded, keeping: !isMedia)
                if isMedia {
                    totals.media += read.count
                    media[name] = read.count
                } else {
                    totals.parts += read.count
                    if kind == S_IFREG { parts[name] = read.contents }
                }
            }
            guard entryCount > 0 else { throw EngineError.invalidInput(.emptyInput) }
            if officeExport {
                // SwiftOffice probes OpenDocument before OOXML.
                let roots = ["word/document.xml", "ppt/presentation.xml", "xl/workbook.xml", "xl/workbook.bin"]
                guard parts["[content_types].xml"] != nil, parts["mimetype"] == nil,
                    parts["content.xml"] == nil, roots.filter({ parts[$0] != nil }).count == 1
                else { throw EngineError.presentationExport(.unreadable) }
            }
            return DocumentParts(source: source, parts: parts, media: media)
        }
    }

    /// Seeks through the central directory.
    fileprivate static func media(_ path: String, bytes: Int64, in source: Data) throws -> Data? {
        try withArchive(source, seekable: true) { archive in
            var entry: OpaquePointer?
            var buffer = [UInt8](repeating: 0, count: archiveBlockBytes)
            while true {
                try Task.checkCancellation()
                let result = archive_read_next_header(archive, &entry)
                if result == ARCHIVE_EOF { return nil }
                guard result == ARCHIVE_OK, let entry else {
                    throw EngineError.decodeFailed("Document archive is malformed")
                }
                guard let pathname = archive_entry_pathname(entry),
                    String(validatingCString: pathname)?.lowercased() == path
                else { continue }
                // Validation measured this entry.
                return try drain(
                    archive, into: &buffer, limit: bytes,
                    exceeded: EngineError.decodeFailed("Document archive is malformed"), keeping: true
                ).contents
            }
        }
    }

    private static func withArchive<Result>(
        _ source: Data, seekable: Bool, _ body: (OpaquePointer) throws -> Result
    ) throws -> Result {
        try source.withUnsafeBytes { rawBytes in
            guard let archive = archive_read_new() else {
                throw EngineError.decodeFailed("Archive reader allocation failed")
            }
            defer { archive_read_free(archive) }
            try ArchiveReadSupport.enableFilters(archive, compressed: false)
            let format = seekable ? archive_read_support_format_zip_seekable : archive_read_support_format_zip
            guard format(archive) == ARCHIVE_OK,
                archive_read_open_memory(archive, rawBytes.baseAddress, rawBytes.count) == ARCHIVE_OK
            else {
                throw EngineError.decodeFailed("Document archive cannot be opened")
            }
            return try body(archive)
        }
    }

    private static func drain(
        _ archive: OpaquePointer, into buffer: inout [UInt8], limit: Int64, exceeded: EngineError, keeping: Bool
    ) throws -> (count: Int64, contents: Data) {
        var count: Int64 = 0
        var contents = Data()
        while true {
            try Task.checkCancellation()
            let bytes = buffer.withUnsafeMutableBytes { archive_read_data(archive, $0.baseAddress, $0.count) }
            guard bytes >= 0 else { throw EngineError.decodeFailed("Document archive is malformed") }
            if bytes == 0 { return (count, contents) }
            guard Int64(bytes) <= limit - count else { throw exceeded }
            count += Int64(bytes)
            if keeping { contents.append(buffer, count: bytes) }
        }
    }

    private static func pdf(for document: NSAttributedString) throws -> Data {
        guard document.length > 0 else { throw EngineError.invalidInput(.emptyInput) }
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else {
            throw EngineError.encodeFailed("PDF output allocation failed")
        }
        var mediaBox = pageBox
        guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw EngineError.encodeFailed("PDF context allocation failed")
        }
        var closed = false
        defer { if !closed { context.closePDF() } }

        let storage = NSTextStorage(attributedString: document)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let totalGlyphs = layout.numberOfGlyphs
        var offset = 0
        var pages = 0
        while offset < totalGlyphs {
            try Task.checkCancellation()
            guard pages < maximumPages else {
                throw EngineError.invalidInput(.malformed("Document exceeds PDF page limit"))
            }
            let container = NSTextContainer(size: contentBox.size)
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            layout.ensureLayout(for: container)
            let visible = layout.glyphRange(for: container)
            guard visible.length > 0 else { throw EngineError.encodeFailed("Text cannot fit on a PDF page") }
            context.beginPDFPage(nil)
            context.saveGState()
            context.translateBy(x: pageMargin, y: pageBox.height - pageMargin)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            layout.drawBackground(forGlyphRange: visible, at: .zero)
            layout.drawGlyphs(forGlyphRange: visible, at: .zero)
            NSGraphicsContext.restoreGraphicsState()
            // NSImage drawing shifts colours through Generic RGB.
            let characters = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil)
            storage.enumerateAttribute(.attachment, in: characters) { value, range, _ in
                guard let attachment = value as? PictureAttachment else { return }
                let glyph = layout.glyphIndexForCharacter(at: range.location)
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let baseline = layout.location(forGlyphAt: glyph)
                context.saveGState()
                context.translateBy(x: line.minX + baseline.x, y: line.minY + baseline.y)
                context.scaleBy(x: 1, y: -1)
                context.translateBy(x: attachment.bounds.midX, y: attachment.bounds.midY)
                context.concatenate(attachment.turn)
                let drawn = attachment.drawnSize
                context.draw(
                    attachment.picture,
                    in: CGRect(x: -drawn.width / 2, y: -drawn.height / 2, width: drawn.width, height: drawn.height))
                context.restoreGState()
            }
            context.restoreGState()
            context.endPDFPage()
            offset = NSMaxRange(visible)
            pages += 1
        }
        context.closePDF()
        closed = true
        return output as Data
    }
}

/// Lowercased paths: OPC names ignore case.
struct DocumentParts {
    let source: Data
    let parts: [String: Data]
    /// Expanded sizes measured by validation.
    let media: [String: Int64]

    func contents(_ path: String) throws -> Data? {
        if let part = parts[path] { return part }
        guard let bytes = media[path] else { return nil }
        return try AttributedDocument.media(path, bytes: bytes, in: source)
    }
}
