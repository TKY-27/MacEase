import Foundation

public struct Artwork: Equatable, Sendable {
    public static let maximumBytes = Int(ByteCursor.maximumMetadataBytes)
    public static let maximumPixels = DecodedImageBudget.maximumBytes / 4

    public var data: Data
    public var mimeType: String

    public init(data: Data, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }
}

public struct AudioTags: Equatable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    public var artwork: Artwork?

    public init(title: String? = nil, artist: String? = nil, album: String? = nil, artwork: Artwork? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.artwork = artwork
    }

    public var isEmpty: Bool { self == AudioTags() }
}

/// Bounds-checked little- and big-endian reads.
struct ByteCursor {
    static let maximumMetadataBytes: UInt32 = 16 << 20
    static let maximumCommentBytes: UInt32 = 128 << 20

    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ bytes: some Sequence<UInt8>) {
        self.bytes = Array(bytes)
    }

    var remaining: Int { bytes.count - offset }

    private mutating func slice(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= remaining else { throw FormatError.corrupt("truncated audio header") }
        defer { offset += count }
        return bytes[offset..<(offset + count)]
    }

    mutating func take(_ count: Int) throws -> [UInt8] { Array(try slice(count)) }

    mutating func takeMetadata(
        _ length: UInt32, maximumBytes: UInt32 = maximumMetadataBytes
    ) throws -> ArraySlice<UInt8> {
        guard length <= maximumBytes else {
            throw FormatError.corrupt(
                String(localized: "Audio metadata too large", comment: "Rejects oversized metadata field"))
        }
        return try slice(Int(length))
    }

    mutating func uint8() throws -> UInt8 { try take(1)[0] }

    mutating func uint16LE() throws -> UInt16 { UInt16(littleEndian: try take(2), at: 0) }

    mutating func uint32LE() throws -> UInt32 { UInt32(littleEndian: try take(4), at: 0) }

    mutating func uint32BE() throws -> UInt32 { UInt32(bigEndian: try take(4), at: 0) }

}

/// Xiph comments for Vorbis, Opus and FLAC.
public enum VorbisComment {
    static let vendor = "MacEase"
    private static let pictureField = "METADATA_BLOCK_PICTURE"

    /// Without Vorbis's trailing framing bit.
    public static func encode(_ tags: AudioTags) -> Data {
        var fields: [String] = []
        if let title = tags.title { fields.append("TITLE=\(title)") }
        if let artist = tags.artist { fields.append("ARTIST=\(artist)") }
        if let album = tags.album { fields.append("ALBUM=\(album)") }
        if let artwork = tags.artwork {
            fields.append("\(pictureField)=\(FLACPicture.encode(artwork).base64EncodedString())")
        }
        var body = Data()
        body.appendLittleEndian(UInt32(vendor.utf8.count))
        body.append(Data(vendor.utf8))
        body.appendLittleEndian(UInt32(fields.count))
        for field in fields {
            body.appendLittleEndian(UInt32(field.utf8.count))
            body.append(Data(field.utf8))
        }
        return body
    }

    public static func decode(_ body: some Sequence<UInt8>) throws -> AudioTags {
        try read(body, readingTags: true).tags
    }

    static func read(
        _ body: some Sequence<UInt8>, readingTags: Bool
    ) throws -> (tags: AudioTags, streams: Set<SkippedMediaStream>) {
        let fields = try parse(body, readingTags: readingTags)
        return (fields.tags, fields.streams)
    }

    struct Fields {
        var tags = AudioTags()
        var picture: ArraySlice<UInt8>?
        var streams: Set<SkippedMediaStream> = []
    }

    static func inspectFLAC(_ body: Data) throws -> Fields {
        do {
            return try parse(body, readingTags: false)
        } catch FormatError.corrupt(let reason) {
            // Unreadable descriptions alone don't block conversion.
            let raw = String(decoding: body, as: UTF8.self).uppercased()
            if raw.contains("CHAPTER") || raw.contains("CUESHEET=") || raw.contains("\(pictureField)=") {
                throw FormatError.corrupt(reason)
            }
            return Fields()
        }
    }

    private static func parse(_ body: some Sequence<UInt8>, readingTags: Bool) throws -> Fields {
        var cursor = ByteCursor(body)
        _ = try cursor.takeMetadata(try cursor.uint32LE())
        let count = Int(try cursor.uint32LE())
        guard count <= cursor.remaining / 4, count <= Int(ByteCursor.maximumMetadataBytes) else {
            throw FormatError.corrupt(
                String(localized: "Audio metadata too large", comment: "Rejects oversized metadata field"))
        }
        var fields = Fields()
        for _ in 0..<count {
            let field = try cursor.takeMetadata(try cursor.uint32LE(), maximumBytes: ByteCursor.maximumCommentBytes)
            // UTF-8 repair triples length at most.
            if field.count > ByteCursor.maximumCommentBytes / 3,
                String(decoding: field, as: UTF8.self).utf8.count > ByteCursor.maximumCommentBytes
            {
                throw FormatError.corrupt(
                    String(localized: "Audio metadata too large", comment: "Rejects oversized metadata field"))
            }
            guard let separator = field.firstIndex(of: UInt8(ascii: "=")) else { continue }
            let key = String(decoding: field[..<separator], as: UTF8.self).uppercased()
            let value = field[(separator + 1)...]
            switch key {
            case "TITLE" where readingTags:
                fields.tags.title = fields.tags.title ?? String(decoding: value, as: UTF8.self)
            case "ARTIST" where readingTags:
                fields.tags.artist = fields.tags.artist ?? String(decoding: value, as: UTF8.self)
            case "ALBUM" where readingTags:
                fields.tags.album = fields.tags.album ?? String(decoding: value, as: UTF8.self)
            case pictureField:
                guard fields.picture == nil else {
                    fields.streams.insert(.attachment)
                    continue
                }
                guard let block = Data(base64Encoded: Data(value)) else {
                    throw FormatError.corrupt("picture is not base64")
                }
                let picture = try FLACPicture.parse(block)
                fields.picture = picture.bytes
                if !picture.isFrontCover { fields.streams.insert(.attachment) }
                if readingTags {
                    fields.tags.artwork = Artwork(data: Data(picture.bytes), mimeType: picture.mimeType)
                }
            case "CUESHEET": fields.streams.insert(.chapter)
            case _ where key.hasPrefix("CHAPTER") && key.dropFirst("CHAPTER".count).first?.isNumber == true:
                fields.streams.insert(.chapter)
            default: break
            }
        }
        return fields
    }
}

/// FLAC PICTURE block body, also Ogg's METADATA_BLOCK_PICTURE.
public enum FLACPicture {
    private static let frontCover: UInt32 = 3

    public static func encode(_ artwork: Artwork) -> Data {
        var body = Data()
        body.appendBigEndian(frontCover)
        body.appendBigEndian(UInt32(artwork.mimeType.utf8.count))
        body.append(Data(artwork.mimeType.utf8))
        // Empty description and unknown dimensions.
        for _ in 0..<5 { body.appendBigEndian(UInt32(0)) }
        body.appendBigEndian(UInt32(artwork.data.count))
        body.append(artwork.data)
        return body
    }

    public static func decode(_ body: some Sequence<UInt8>) throws -> Artwork {
        let parts = try parse(body)
        return Artwork(data: Data(parts.bytes), mimeType: parts.mimeType)
    }

    static func parse(_ body: some Sequence<UInt8>) throws -> (
        isFrontCover: Bool, mimeType: String, bytes: ArraySlice<UInt8>
    ) {
        var cursor = ByteCursor(body)
        let isFrontCover = try cursor.uint32BE() == frontCover
        let mimeType = String(decoding: try cursor.takeMetadata(try cursor.uint32BE()), as: UTF8.self)
        guard mimeType.utf8.count <= ByteCursor.maximumMetadataBytes else {
            throw FormatError.corrupt(
                String(localized: "Audio metadata too large", comment: "Rejects oversized metadata field"))
        }
        _ = try cursor.takeMetadata(try cursor.uint32BE())
        _ = try cursor.take(16)
        return (isFrontCover, mimeType, try cursor.takeMetadata(try cursor.uint32BE()))
    }
}
