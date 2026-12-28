import Foundation

extension FileHandle {
    /// Unpooled loops accumulate each read's autoreleased buffer.
    public func readChunk(upToCount count: Int) throws -> Data? {
        try autoreleasepool { try read(upToCount: count) }
    }
}

/// Random-access reads through a sliding window.
final class RandomAccessFile {
    private static let windowSize = 1 << 20

    private let reader: FileHandle
    let size: Int64
    private var window: [UInt8] = []
    private var windowStart: Int64 = 0

    init(url: URL) throws {
        reader = try FileHandle(forReadingFrom: url)
        size = Int64(try reader.seekToEnd())
    }

    deinit {
        try? reader.close()
    }

    func bytes(at offset: Int64, count: Int) throws -> [UInt8] {
        guard count >= 0, offset >= 0, offset <= size, Int64(count) <= size - offset else {
            throw FormatError.corrupt("read past the end of the file")
        }
        if offset >= windowStart, offset - windowStart <= Int64(window.count) - Int64(count) {
            let start = Int(offset - windowStart)
            return Array(window[start..<(start + count)])
        }
        if count > Self.windowSize {
            try reader.seek(toOffset: UInt64(offset))
            let bytes = [UInt8](try reader.readChunk(upToCount: count) ?? Data())
            guard bytes.count == count else { throw FormatError.corrupt("short read") }
            return bytes
        }
        try refill(at: offset, minimumCount: count)
        return Array(window[0..<count])
    }

    func byte(at offset: Int64) throws -> UInt8 {
        guard offset >= 0, offset < size else {
            throw FormatError.corrupt("read past the end of the file")
        }
        if offset >= windowStart, offset < windowStart + Int64(window.count) {
            return window[Int(offset - windowStart)]
        }
        try refill(at: offset, minimumCount: 1)
        return window[0]
    }

    private func refill(at offset: Int64, minimumCount: Int) throws {
        try reader.seek(toOffset: UInt64(offset))
        window = [UInt8](try reader.readChunk(upToCount: Self.windowSize) ?? Data())
        windowStart = offset
        guard window.count >= minimumCount else { throw FormatError.corrupt("short read") }
    }
}

/// Appends, and patches earlier bytes.
final class PatchableFile {
    private let writer: FileHandle
    private(set) var position: Int64 = 0

    /// Refuses existing files so originals stay untouched.
    init(url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw FormatError.io("cannot create \(url.lastPathComponent): \(String(cString: strerror(errno)))")
        }
        writer = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func append(_ bytes: some DataProtocol) throws {
        try writer.write(contentsOf: bytes)
        position += Int64(bytes.count)
    }

    func patch(_ bytes: some DataProtocol, at offset: Int64) throws {
        try writer.seek(toOffset: UInt64(offset))
        try writer.write(contentsOf: bytes)
        try writer.seek(toOffset: UInt64(position))
    }

    func close() throws {
        try writer.close()
    }
}
