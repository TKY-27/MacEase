import Foundation

/// ID3v2.4 with UTF-8 text.
public enum ID3Tag {
    private static let utf8Encoding: UInt8 = 3
    private static let frontCover: UInt8 = 3
    private static let version: [UInt8] = [4, 0]
    private static let synchsafeBits = 7
    public static let headerLength = 10
    private static let footerFlag: UInt8 = 0x10
    private static let flagsOffset = 5
    private static let sizeOffset = 6

    /// Bytes of a leading tag, footer included.
    public static func length(prefix: [UInt8]) -> Int? {
        guard prefix.count >= headerLength, prefix.starts(with: Array("ID3".utf8)) else { return nil }
        let size = prefix[sizeOffset..<headerLength].reduce(0) { $0 << synchsafeBits | Int($1 & 0x7F) }
        let footer = prefix[flagsOffset] & footerFlag != 0 ? headerLength : 0
        return headerLength + size + footer
    }

    package static func isFrontCover(
        in reader: FileHandle, size: Int, flags: UInt8, version: UInt8, matching cover: ArraySlice<UInt8>?
    ) throws -> Bool {
        let unsynchronized = version == 4 && flags & 0x02 != 0
        let hasLength = version == 4 && flags & 0x01 != 0
        guard flags == 0 || (version == 4 && flags & ~0x03 == 0) else { return false }
        // Only duplicates need the full payload.
        if cover != nil, size > 2 * Artwork.maximumBytes { return false }
        let count = cover == nil ? min(size, 512) : size
        guard let data = try reader.read(upToCount: count), data.count == count else { return false }
        var picture = data.dropFirst(hasLength ? 4 : 0)
        // Encoding, terminated MIME type, picture type.
        guard let encoding = picture.first, encoding <= 3,
            let end = picture.dropFirst().firstIndex(of: 0), end + 1 < picture.endIndex,
            picture[end + 1] == frontCover
        else { return false }
        guard let cover else { return true }
        picture = picture[(end + 2)...]
        if unsynchronized {
            var previous: UInt8 = 0
            picture = picture.filter { byte in
                defer { previous = byte }
                return previous != 0xFF || byte != 0
            }
        }
        let width = encoding == 1 || encoding == 2 ? 2 : 1
        while picture.count >= width {
            let terminator = picture.prefix(width).allSatisfy { $0 == 0 }
            picture = picture.dropFirst(width)
            if terminator { return picture.elementsEqual(cover) }
        }
        return false
    }

    /// Empty when there is nothing to write.
    public static func encode(_ tags: AudioTags) -> Data {
        var frames = Data()
        for (id, text) in [("TIT2", tags.title), ("TPE1", tags.artist), ("TALB", tags.album)] {
            guard let text else { continue }
            frames += frame(id, Data([utf8Encoding]) + Data(text.utf8))
        }
        if let artwork = tags.artwork {
            var body = Data([utf8Encoding]) + Data(artwork.mimeType.utf8) + Data([0, frontCover, 0])
            body.append(artwork.data)
            frames += frame("APIC", body)
        }
        guard !frames.isEmpty else { return Data() }
        var tag = Data("ID3".utf8)
        tag.append(contentsOf: version)
        tag.append(0)
        tag.append(synchsafe(frames.count))
        tag.append(frames)
        return tag
    }

    private static func frame(_ id: String, _ body: Data) -> Data {
        Data(id.utf8) + synchsafe(body.count) + Data([0, 0]) + body
    }

    private static func synchsafe(_ value: Int) -> Data {
        Data((0..<4).reversed().map { UInt8(value >> ($0 * synchsafeBits) & 0x7F) })
    }
}
