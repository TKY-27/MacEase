import Foundation

public enum FileKind: String, Codable, CaseIterable, Sendable {
    case image
    case video
    case audio
    case pdf
    case document
    case plist
    case text
    case archive
    case folder
    case any

    private static let kindsByExtension: [String: FileKind] = {
        let table: [FileKind: [String]] = [
            .image: [
                "jpg", "jpeg", "jpe", "png", "apng", "heic", "heics", "heif", "hif", "avif", "jxl", "webp", "gif",
                "tif",
                "tiff", "bmp", "tga", "psd", "ico", "icns", "svg", "dng", "cr2", "cr3", "nef", "arw", "raf", "orf",
                "rw2",
            ],
            .video: [
                "mp4", "m4v", "mov", "mkv", "webm", "avi", "flv",
                "wmv", "asf", "mpg", "mpeg", "m2ts", "mts", "vob", "rm", "rmvb", "3gp", "3g2", "mxf", "dv", "ogv",
            ],
            .audio: [
                "mp3", "m4a", "aac", "wav", "aif", "aiff", "aifc", "flac", "ogg", "oga", "opus", "caf",
                "wma", "ac3", "dts", "mp2", "wv", "ape", "tta", "amr", "ra", "mka",
            ],
            .pdf: ["pdf"],
            .document: ["docx", "pptx", "xlsx", "odt", "rtf", "rtfd"],
            .plist: ["plist"],
            .text: [
                "txt", "text", "md", "markdown", "log", "csv", "tsv", "ini", "cfg", "conf", "json", "xml",
                "yaml", "yml", "toml", "html", "htm", "css", "js", "mjs", "cjs", "ts", "tsx", "jsx",
                "c", "h", "cpp", "hpp", "cc", "hh", "cs", "java", "kt", "py", "rb", "go", "rs", "php",
                "pl", "lua", "sh", "bash", "bat", "cmd", "ps1", "psm1", "sql", "srt", "vtt", "asc",
                "tex", "rst", "env", "props", "properties", "gradle", "cmake", "m", "mm", "swift", "vb", "r", "jl",
            ],
            .archive: ["zip", "7z", "tar", "gz", "tgz", "bz2", "xz", "rar"],
        ]
        var kinds: [String: FileKind] = [:]
        for (kind, extensions) in table {
            for pathExtension in extensions { kinds[pathExtension] = kind }
        }
        return kinds
    }()

    // Finder hands packages over as directories.
    private static let packageExtensions: Set<String> = [
        "app", "appex", "bundle", "framework", "plugin", "kext", "rtfd", "pages", "numbers", "key",
        "xcodeproj", "xcworkspace", "playground", "photoslibrary", "musiclibrary", "logicx", "band",
        "fcpbundle", "imovielibrary", "scptd", "prefpane", "qlgenerator", "mdimporter", "saver", "wdgt",
        "xcarchive", "xcassets", "mlpackage", "pkg", "mpkg", "lpdf",
    ]

    public var pathExtensions: [String] {
        Self.kindsByExtension.filter { $0.value == self }.keys.sorted()
    }

    public static func isPackageExtension(_ pathExtension: String) -> Bool {
        packageExtensions.contains(pathExtension.lowercased())
    }

    /// `nil`: only All Files operations apply.
    public init?(pathExtension: String, isFolder: Bool) {
        if isFolder {
            self = .folder
            return
        }
        guard let kind = Self.kindsByExtension[pathExtension.lowercased()] else { return nil }
        self = kind
    }

    /// No file I/O, names only.
    public init?(fileURL: URL) {
        guard let kind = Self.classify(fileURL: fileURL).kind else { return nil }
        self = kind
    }

    /// Single-pass UTF-8 classification without NSString bridging.
    public static func classify(fileURL: URL) -> (kind: FileKind?, format: String) {
        let isDir = fileURL.hasDirectoryPath
        let path = fileURL.path
        let utf8 = path.utf8
        var end = utf8.endIndex
        while end > utf8.startIndex {
            let prev = utf8.index(before: end)
            if utf8[prev] == UInt8(ascii: "/") { end = prev } else { break }
        }
        var nameStart = end
        var lastDot: String.UTF8View.Index?
        while nameStart > utf8.startIndex {
            let prev = utf8.index(before: nameStart)
            let byte = utf8[prev]
            if byte == UInt8(ascii: "/") { break }
            if byte == UInt8(ascii: "."), lastDot == nil { lastDot = prev }
            nameStart = prev
        }
        // Leading dot is hidden, not extension.
        let extStart: String.UTF8View.Index? =
            if let dot = lastDot, dot > nameStart { utf8.index(after: dot) } else { nil }
        let rawExt: String
        if let extStart, extStart < end {
            rawExt = asciiLowercased(utf8[extStart..<end])
        } else {
            rawExt = ""
        }
        if isDir {
            let isPackage = !rawExt.isEmpty && Self.packageExtensions.contains(rawExt)
            if !isPackage { return (.folder, canonicalFormat(rawExt)) }
            return (Self.kindsByExtension[rawExt], canonicalFormat(rawExt))
        }
        if rawExt.count >= 3, rawExt.utf8.allSatisfy({ (48...57).contains($0) }),
            let number = Int(rawExt), number > 0, let dot = lastDot
        {
            let base = asciiLowercased(utf8[nameStart..<dot])
            for format in ["tar.gz", "zip", "7z"] where base.hasSuffix(".\(format)") {
                return (.archive, "\(format).split")
            }
        }
        if rawExt == "tgz" { return (.archive, "tar.gz") }
        if rawExt == "gz", let dot = lastDot {
            let base = asciiLowercased(utf8[nameStart..<dot])
            if base.hasSuffix(".tar") { return (.archive, "tar.gz") }
        }
        let format = canonicalFormatLowercased(rawExt)
        return (Self.kindsByExtension[rawExt], format)
    }

    public static func canonicalFormat(for url: URL) -> String {
        classify(fileURL: url).format
    }

    public static func canonicalFormat(_ pathExtension: String) -> String {
        canonicalFormatLowercased(asciiLowercased(pathExtension.utf8[...]))
    }

    private static func asciiLowercased(_ slice: Substring.UTF8View) -> String {
        var needsLowering = false
        for byte in slice where byte >= 65 && byte <= 90 {
            needsLowering = true
            break
        }
        if !needsLowering { return String(decoding: slice, as: UTF8.self) }
        var lowered = [UInt8]()
        lowered.reserveCapacity(slice.count)
        for byte in slice {
            lowered.append((byte >= 65 && byte <= 90) ? byte + 32 : byte)
        }
        return String(decoding: lowered, as: UTF8.self)
    }

    private static func canonicalFormatLowercased(_ lower: String) -> String {
        switch lower {
        case "jpg", "jpe", "jpeg": "jpeg"
        case "tif", "tiff": "tiff"
        case "heif", "hif", "heic": "heic"
        case "aif", "aiff": "aiff"
        case "oga", "ogg": "ogg"
        case "text", "txt": "txt"
        case "cfg", "conf", "ini": "ini"
        case "markdown", "md": "md"
        case "htm", "html": "html"
        case "yml", "yaml": "yaml"
        default: lower
        }
    }

    static var imageConversionSources: Set<String> {
        Set(kindsByExtension.filter { $0.value == .image && $0.key != "psd" }.keys.map(canonicalFormat))
    }

    public static let menuOrder: [FileKind] = [
        .image, .video, .audio, .pdf, .document, .text, .plist, .archive, .folder, .any,
    ]
}
