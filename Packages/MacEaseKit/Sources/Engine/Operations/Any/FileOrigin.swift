import Darwin
import Foundation

enum FileOrigin {
    private static let originAttribute = "com.apple.metadata:kMDItemWhereFroms"

    /// Direct links often carry expiring signatures.
    private static let directFileExtensions: Set = [
        "aac", "avif", "bmp", "flac", "gif", "heic", "jpeg", "jpg", "m3u8", "m4a", "m4v", "mkv", "mov", "mp3", "mp4",
        "mpd", "ogg", "opus", "png", "tif", "tiff", "ts", "wav", "webm", "webp",
    ]

    /// Only recognised pages keep query and fragment.
    static func durable(_ page: URL, isPage: Bool) throws -> URL {
        if isPage, !directFileExtensions.contains(page.pathExtension.lowercased()) { return page }
        var components = URLComponents(url: page, resolvingAgainstBaseURL: false)
        components?.query = nil
        components?.fragment = nil
        return try MediaDownloader.validateURL(components?.string ?? "")
    }

    static func record(_ address: URL, isPage: Bool, onStagedFile output: URL) throws {
        let source = try MediaDownloader.validateURL(try durable(address, isPage: isPage).absoluteString)
        let encoded = try PropertyListSerialization.data(
            fromPropertyList: [source.absoluteString], format: .binary, options: 0)
        let status = encoded.withUnsafeBytes {
            setxattr(output.path, originAttribute, $0.baseAddress, $0.count, 0, 0)
        }
        guard status == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

}

struct GalleryProvenance: Codable {
    static let filename = "MacEase Source.json"
    let source: URL
    let retrieved: Date
    let tool: String
    let files: [String]
}
