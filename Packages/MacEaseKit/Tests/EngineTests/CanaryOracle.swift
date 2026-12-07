import AVFoundation
import Compression
import CoreGraphics
import CoreImage
import Darwin
import Foundation
import ImageIO
import Testing

@testable import Formats

/// Random data planted in every channel.
struct Canary {
    static let side = 64
    static let grid = 8
    static let clipSeconds = 0.2
    /// Shorter than the written clip's decoded duration.
    static let editSeconds = 0.15
    static let finderComment = "com.apple.metadata:kMDItemFinderComment"

    let bytes: Data
    /// Block levels, top row first.
    let levels: [UInt8]
    let picture: CGImage
    let jpeg: Data

    init() throws {
        var random = SystemRandomNumberGenerator()
        bytes = Data((0..<96).map { _ in UInt8.random(in: 0...255, using: &random) })
        levels = (0..<Self.grid * Self.grid).map { _ in UInt8.random(in: 16...239, using: &random) }
        let context = try #require(
            CGContext(
                data: nil, width: Self.side, height: Self.side, bitsPerComponent: 8, bytesPerRow: Self.side * 4,
                space: ImageFixtures.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let block = Self.side / Self.grid
        for row in 0..<Self.side {
            for column in 0..<Self.side {
                let level = Int(levels[(row / block) * Self.grid + column / block])
                for channel in 0..<3 {
                    let grain = Int.random(in: -12...12, using: &random)
                    pixels[(row * Self.side + column) * 4 + channel] = UInt8(clamping: level + grain)
                }
            }
        }
        picture = try #require(context.makeImage())
        let encoded = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, picture, nil)
        try #require(CGImageDestinationFinalize(destination))
        jpeg = encoded as Data
    }

    var hex: String { Self.hex(bytes) }
    var pictureText: String { jpeg.base64EncodedString() }
    /// Fits fields that truncate long values.
    var shortHex: String { String(hex.prefix(32)) }
    var shortBase64: String { String(bytes.base64EncodedString().prefix(32)) }

    /// Byte patterns no clean output may contain.
    var needles: [(name: String, bytes: Data)] {
        let middle = jpeg.count / 2
        let text = pictureText
        // JPEG headers repeat; scan data does not.
        let start = text.index(text.startIndex, offsetBy: text.count / 2)
        return [
            ("random bytes", bytes),
            ("random bytes in base64", Data(shortBase64.utf8)),
            ("random bytes in hex", Data(shortHex.utf8)),
            ("canary JPEG", jpeg[middle..<middle + 48]),
            ("canary JPEG in base64", Data(text[start..<text.index(start, offsetBy: 64)].utf8)),
            ("canary JPEG in hex", Data(Self.hex(jpeg[middle..<middle + 32]).utf8)),
        ]
    }

    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Correlation of block means with the canary.
    func correlation(_ image: CGImage) throws -> Double {
        let context = try #require(
            CGContext(
                data: nil, width: Self.grid, height: Self.grid, bitsPerComponent: 8, bytesPerRow: Self.grid,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: Self.grid, height: Self.grid))
        let drawn = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let observed = (0..<Self.grid * Self.grid).map { Double(drawn[$0]) }
        let expected = levels.map(Double.init)
        let observedMean = observed.reduce(0, +) / Double(observed.count)
        let expectedMean = expected.reduce(0, +) / Double(expected.count)
        var product = 0.0
        var observedSquares = 0.0
        var expectedSquares = 0.0
        for (seen, wanted) in zip(observed, expected) {
            product += (seen - observedMean) * (wanted - expectedMean)
            observedSquares += (seen - observedMean) * (seen - observedMean)
            expectedSquares += (wanted - expectedMean) * (wanted - expectedMean)
        }
        guard observedSquares > 0 else { return 0 }
        return product / (observedSquares * expectedSquares).squareRoot()
    }

    /// One-component map of the block pattern.
    var auxiliaryPixels: Data {
        var map = Data(count: Self.side * Self.side)
        let block = Self.side / Self.grid
        for row in 0..<Self.side {
            for column in 0..<Self.side {
                map[row * Self.side + column] = levels[(row / block) * Self.grid + column / block]
            }
        }
        return map
    }

    func plantFileSystemChannels(on url: URL) throws {
        try Self.setAttribute("com.macease.canary", bytes, on: url)
        try Self.setAttribute("com.macease.canary-picture", jpeg, on: url)
        try Self.setAttribute(XATTR_RESOURCEFORK_NAME, jpeg + bytes, on: url)
        let comment = try PropertyListSerialization.data(fromPropertyList: hex, format: .binary, options: 0)
        try Self.setAttribute(Self.finderComment, comment, on: url)
        // Tag names hold thousands of characters.
        let tags = ["Canary", bytes.base64EncodedString()]
        try (url as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        try #require(try URL(filePath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames == tags, "tags")
    }

    /// A system profile hiding the canary.
    func profiledSpace(like name: CFString = CGColorSpace.sRGB) throws -> CGColorSpace {
        let base = try #require(CGColorSpace(name: name)?.copyICCData() as Data?)
        return try #require(CGColorSpace(iccData: Self.profile(base, carrying: jpeg) as CFData))
    }

    static func profile(_ base: Data, carrying payload: Data) -> Data {
        var profile = [UInt8](base)
        func read(_ offset: Int) -> Int { profile[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) } }
        func bigEndian(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
        let count = read(128)
        let tableEnd = 132 + count * 12
        // The new table entry moves every tag.
        for entry in 0..<count {
            let offset = 136 + entry * 12
            profile.replaceSubrange(offset..<offset + 4, with: bigEndian(read(offset) + 12))
        }
        while !profile.count.isMultiple(of: 4) { profile.append(0) }
        let entry = Array("cnry".utf8) + bigEndian(profile.count + 12) + bigEndian(payload.count)
        profile.insert(contentsOf: entry, at: tableEnd)
        profile.replaceSubrange(128..<132, with: bigEndian(count + 1))
        profile += payload
        profile.replaceSubrange(0..<4, with: bigEndian(profile.count))
        // An unset profile ID skips its checksum.
        profile.replaceSubrange(84..<100, with: repeatElement(0, count: 16))
        return Data(profile)
    }

    static func setAttribute(_ name: String, _ value: Data, on url: URL) throws {
        let status = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, value.count, 0, 0) }
        try #require(status == 0, "setxattr \(name): \(String(cString: strerror(errno)))")
    }
}

/// Finds a canary however it is encoded.
struct CanaryOracle {
    private static let shortestRun = 32
    private static let inflatedLimit = 16 << 20
    private static let pictureSignatures = [Data([0xFF, 0xD8, 0xFF]), Data([0x89, 0x50, 0x4E, 0x47])]

    let canary: Canary
    /// Outputs must not name their source.
    let sourceNeedles: [(name: String, bytes: Data)]
    private(set) var findings: [String] = []

    init(_ canary: Canary, source: URL? = nil) {
        self.canary = canary
        sourceNeedles =
            source.map { [("source path", Data($0.path.utf8)), ("source URL", Data($0.absoluteString.utf8))] }
            ?? []
    }

    // MARK: Files

    /// Bytes, decoded images, metadata and attributes.
    mutating func searchImage(_ url: URL) throws {
        try searchFile(url)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
        try searchValue(CGImageSourceCopyProperties(source, nil) as Any, at: "container properties")
        for index in 0..<CGImageSourceGetCount(source) {
            try searchValue(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as Any, at: "properties \(index)")
            if let metadata = CGImageSourceCopyMetadataAtIndex(source, index, nil) {
                var tags: [(String, CGImageMetadataTag)] = []
                CGImageMetadataEnumerateTagsUsingBlock(metadata, nil, nil) { path, tag in
                    tags.append((path as String, tag))
                    return true
                }
                for (path, tag) in tags {
                    if let value = CGImageMetadataTagCopyValue(tag) { try searchValue(value, at: "XMP \(path)") }
                }
            }
        }
        for (name, image) in try Self.decodedImages(of: url) {
            try expectUnlike(image, at: name)
        }
    }

    /// Movies hide data in items and samples.
    mutating func searchMovie(_ url: URL) async throws {
        try searchFile(url)
        let asset = AVURLAsset(url: url)
        try await searchItems(asset.load(.metadata), at: "file")
        for track in try await asset.load(.tracks) {
            try await searchItems(track.load(.metadata), at: "track \(track.trackID)")
            try await searchSamples(of: track, in: asset)
        }
    }

    /// Channels any file format can carry.
    mutating func searchFile(_ url: URL) throws {
        try searchData(try Data(contentsOf: url), at: url.lastPathComponent)
        if let png = try? PNGFile.chunks(in: try Data(contentsOf: url)) {
            for chunk in png where chunk.type != "IDAT" {
                try searchData(Data(chunk.payload), at: "PNG \(chunk.type)")
            }
        }
        for (name, value) in try Self.attributes(of: url) {
            try searchData(value, at: "attribute \(name)")
        }
        if try Self.attributes(of: url)[Canary.finderComment] != nil { findings.append("Finder comment") }
        let tags = try URL(filePath: url.path).resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []
        if !tags.isEmpty { findings.append("Finder tags \(tags.map(\.count))") }
    }

    // MARK: Encodings

    mutating func searchData(_ data: Data, at place: String) throws {
        searchBytes(data, at: place)
        try searchRuns(data, at: place)
        try searchPictures(data, at: place)
        for (index, inflated) in Self.inflatedStreams(in: data).enumerated() {
            searchBytes(inflated, at: "\(place) inflated stream \(index)")
            try searchRuns(inflated, at: "\(place) inflated stream \(index)")
            try searchPictures(inflated, at: "\(place) inflated stream \(index)")
        }
    }

    mutating func searchText(_ text: String, at place: String) throws {
        searchBytes(Data(text.utf8), at: place)
        try searchRuns(Data(text.utf8), at: place)
    }

    private mutating func searchBytes(_ data: Data, at place: String) {
        for needle in canary.needles + sourceNeedles where data.range(of: needle.bytes) != nil {
            findings.append("\(place) holds \(needle.name)")
        }
    }

    /// Base64 and hex runs, decoded.
    private mutating func searchRuns(_ data: Data, at place: String) throws {
        for run in Self.textRuns(in: data) {
            let decoded: [(String, Data?)] = [
                ("base64", Data(base64Encoded: String(run.prefix(run.count / 4 * 4)))),
                ("hex", Self.unhex(run)),
            ]
            for case (let encoding, let bytes?) in decoded {
                searchBytes(bytes, at: "\(place) as \(encoding)")
                try searchPictures(bytes, at: "\(place) as \(encoding)")
            }
        }
    }

    /// Any decodable JPEG or PNG inside.
    private mutating func searchPictures(_ data: Data, at place: String) throws {
        for signature in Self.pictureSignatures {
            var start = data.startIndex
            while let found = data.range(of: signature, in: start..<data.endIndex) {
                start = found.upperBound
                let embedded = Data(data[found.lowerBound...])
                guard let source = CGImageSourceCreateWithData(embedded as CFData, nil),
                    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
                else { continue }
                try expectUnlike(image, at: "\(place) picture at \(found.lowerBound - data.startIndex)")
            }
        }
    }

    private mutating func expectUnlike(_ image: CGImage, at place: String) throws {
        let correlation = try canary.correlation(image)
        if correlation >= 0.5 { findings.append("\(place) correlates \(correlation)") }
    }

    private mutating func searchValue(_ value: Any, at place: String) throws {
        switch value {
        case let text as String: try searchText(text, at: place)
        case let data as Data: try searchData(data, at: place)
        case let values as [Any]:
            for (index, entry) in values.enumerated() { try searchValue(entry, at: "\(place)[\(index)]") }
        case let values as [String: Any]: for (key, entry) in values { try searchValue(entry, at: "\(place).\(key)") }
        case let number as NSNumber: try searchText(number.stringValue, at: place)
        default:
            if CFGetTypeID(value as CFTypeRef) == CGImageMetadataTagGetTypeID(),
                case let tag as CGImageMetadataTag = value,
                let nested = CGImageMetadataTagCopyValue(tag)
            {
                try searchValue(nested, at: place)
            }
        }
    }

    private mutating func searchItems(_ items: [AVMetadataItem], at place: String) async throws {
        for item in items {
            let name = "\(place) \(item.identifier?.rawValue ?? "unidentified")"
            if let text = try await item.load(.stringValue) { try searchText(text, at: name) }
            if let data = try await item.load(.dataValue) { try searchData(data, at: name) }
            for (key, extra) in try await item.load(.extraAttributes) ?? [:] {
                try searchValue(extra, at: "\(name) \(key.rawValue)")
            }
        }
    }

    /// Decodes video and reads every other sample.
    private mutating func searchSamples(of track: AVAssetTrack, in asset: AVAsset) async throws {
        let isVideo = track.mediaType == .video
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: isVideo ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] : nil)
        reader.add(output)
        try #require(reader.startReading(), "track \(track.trackID): \(String(describing: reader.error))")
        var samples = 0
        while let sample = output.copyNextSampleBuffer() {
            if isVideo, let buffer = CMSampleBufferGetImageBuffer(sample) {
                let image = CIImage(cvPixelBuffer: buffer)
                try expectUnlike(
                    try #require(CIContext().createCGImage(image, from: image.extent)),
                    at: "track \(track.trackID) frame \(samples)")
            } else if let block = CMSampleBufferGetDataBuffer(sample) {
                var bytes = Data(count: CMBlockBufferGetDataLength(block))
                let status = bytes.withUnsafeMutableBytes { target in
                    guard let address = target.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                    return CMBlockBufferCopyDataBytes(
                        block, atOffset: 0, dataLength: target.count, destination: address)
                }
                try #require(status == kCMBlockBufferNoErr || bytes.isEmpty, "track \(track.trackID) sample \(samples)")
                try searchData(bytes, at: "track \(track.trackID) sample \(samples)")
            }
            samples += 1
        }
        if reader.status != .completed || samples == 0 {
            findings.append("track \(track.trackID) read \(samples) samples, status \(reader.status.rawValue)")
        }
    }

    // MARK: Decoders

    /// Printable runs long enough to hide data.
    static func textRuns(in data: Data) -> [String] {
        var runs: [String] = []
        var current: [UInt8] = []
        for byte in data {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "="):
                current.append(byte)
            default:
                if current.count >= shortestRun { runs.append(String(decoding: current, as: UTF8.self)) }
                current.removeAll(keepingCapacity: true)
            }
        }
        if current.count >= shortestRun { runs.append(String(decoding: current, as: UTF8.self)) }
        return runs
    }

    static func unhex(_ text: String) -> Data? {
        let digits = Array(text.utf8)
        guard digits.count.isMultiple(of: 2) else { return nil }
        var bytes = Data(capacity: digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = hexValue(digits[index]), let low = hexValue(digits[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    private static func hexValue(_ digit: UInt8) -> UInt8? {
        switch digit {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): digit - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): digit - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): digit - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    /// Every zlib stream, wherever it starts.
    static func inflatedStreams(in data: Data) -> [Data] {
        var streams: [Data] = []
        let bytes = Array(data)
        guard bytes.count > 2 else { return [] }
        var inflated: [UInt8] = []
        for offset in 0..<(bytes.count - 2) {
            let method = bytes[offset]
            guard method & 0x0F == 8, method >> 4 <= 7, (Int(method) << 8 | Int(bytes[offset + 1])) % 31 == 0
            else { continue }
            if inflated.isEmpty { inflated = [UInt8](repeating: 0, count: inflatedLimit) }
            let count = bytes.withUnsafeBufferPointer { source in
                inflated.withUnsafeMutableBufferPointer { target in
                    guard let input = source.baseAddress, let output = target.baseAddress else { return 0 }
                    // Skips the two-byte zlib header.
                    return compression_decode_buffer(
                        output, target.count, input + offset + 2, source.count - offset - 2, nil, COMPRESSION_ZLIB)
                }
            }
            if count > 0 { streams.append(Data(inflated.prefix(count))) }
        }
        return streams
    }

    /// Every image, thumbnail and auxiliary image.
    static func decodedImages(of url: URL) throws -> [(name: String, image: CGImage)] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return [] }
        var images: [(String, CGImage)] = []
        for index in 0..<CGImageSourceGetCount(source) {
            if let image = CGImageSourceCreateImageAtIndex(source, index, nil) {
                images.append(("image \(index)", image))
            }
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, index, nil) {
                images.append(("thumbnail \(index)", thumbnail))
            }
            for type in auxiliaryTypes {
                guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, type) as? [CFString: Any]
                else { continue }
                images.append(("\(type) \(index)", try auxiliaryImage(info)))
            }
        }
        return images
    }

    static var auxiliaryTypes: [CFString] {
        [
            kCGImageAuxiliaryDataTypeHDRGainMap, kCGImageAuxiliaryDataTypeISOGainMap, kCGImageAuxiliaryDataTypeDepth,
            kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypePortraitEffectsMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte,
            kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte,
        ]
    }

    private static func auxiliaryImage(_ info: [CFString: Any]) throws -> CGImage {
        let pixels = try #require(info[kCGImageAuxiliaryDataInfoData] as? Data)
        let description = try #require(info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any])
        let width = try #require(description[kCGImagePropertyWidth] as? Int)
        let height = try #require(description[kCGImagePropertyHeight] as? Int)
        let rowBytes = try #require(description[kCGImagePropertyBytesPerRow] as? Int)
        let format = description[kCGImagePropertyPixelFormat] as? OSType
        // Rows may be padded; one byte suffices.
        let step = format == kCVPixelFormatType_OneComponent8 ? 1 : max(1, rowBytes / width)
        var gray = Data(count: width * height)
        for row in 0..<height {
            for column in 0..<width { gray[row * width + column] = pixels[row * rowBytes + column * step] }
        }
        let provider = try #require(CGDataProvider(data: gray as CFData))
        return try #require(
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: 0),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    static func attributes(of url: URL) throws -> [String: Data] {
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        try #require(size >= 0)
        var names = [CChar](repeating: 0, count: size)
        try #require(listxattr(url.path, &names, size, XATTR_NOFOLLOW) == size)
        var result: [String: Data] = [:]
        for name in names.split(separator: 0).map({ String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) })
        {
            let length = getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)
            try #require(length >= 0)
            var value = Data(count: length)
            let read = value.withUnsafeMutableBytes {
                getxattr(url.path, name, $0.baseAddress, length, 0, XATTR_NOFOLLOW)
            }
            try #require(read == length)
            result[name] = value
        }
        return result
    }
}
