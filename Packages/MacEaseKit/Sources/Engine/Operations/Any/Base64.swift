import Formats
import Foundation

public enum Base64Operation: String, Codable, CaseIterable, Sendable {
    case encode
    case decode
}

enum Base64 {
    private static let chunkSize = 1 << 20

    static func file(for url: URL, operation: Base64Operation, context: ItemContext) throws -> ItemResult {
        let name = outputName(for: url, operation: operation)
        let staged = try context.stagingURL(for: url, name: name)
        try Data().write(to: staged, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: staged)
        do {
            switch operation {
            case .encode: try encode(url, to: writer, progress: context.progress)
            case .decode: try decode(url, to: writer, progress: context.progress)
            }
            try writer.close()
        } catch {
            try? writer.close()
            throw error
        }
        return .derived(nextTo: url, outputs: [StagedFile(url: staged, name: name, check: .binary)])
    }

    private static func outputName(for url: URL, operation: Base64Operation) -> String {
        let name = url.lastPathComponent
        switch operation {
        case .encode: return name + ".b64"
        case .decode:
            if name.hasSuffix(".b64") { return String(name.dropLast(4)) }
            if name.hasSuffix(".base64") { return String(name.dropLast(7)) }
            return name + ".decoded"
        }
    }

    private static func encode(_ url: URL, to writer: FileHandle, progress: (Double) -> Void) throws {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let total = max(1, try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 1)
        var carry = Data()
        var processed = 0
        while let chunk = try reader.readChunk(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            var block = carry
            block.append(chunk)
            let wholeCount = block.count / 3 * 3
            if wholeCount > 0 {
                try writer.write(contentsOf: block.prefix(wholeCount).base64EncodedData())
            }
            carry = block.suffix(block.count - wholeCount)
            processed += chunk.count
            progress(Double(processed) / Double(total))
        }
        if !carry.isEmpty { try writer.write(contentsOf: carry.base64EncodedData()) }
    }

    private static func decode(_ url: URL, to writer: FileHandle, progress: (Double) -> Void) throws {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let total = max(1, try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 1)
        var accumulator = 0
        var bits = 0
        var padding = 0
        var decoded = Data()
        decoded.reserveCapacity(chunkSize)
        var processed = 0

        while let chunk = try reader.readChunk(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            for byte in chunk {
                if byte == 0x20 || (0x09...0x0D).contains(byte) { continue }
                if byte == 0x3D {
                    padding += 1
                    guard padding <= 2 else { throw invalidBase64() }
                    continue
                }
                guard padding == 0, let value = value(of: byte) else { throw invalidBase64() }
                accumulator = (accumulator << 6) | Int(value)
                bits += 6
                if bits >= 8 {
                    bits -= 8
                    decoded.append(UInt8((accumulator >> bits) & 0xFF))
                    accumulator &= (1 << bits) - 1
                }
                if decoded.count == chunkSize {
                    try writer.write(contentsOf: decoded)
                    decoded.removeAll(keepingCapacity: true)
                }
            }
            processed += chunk.count
            progress(Double(processed) / Double(total))
        }

        let validEnd =
            switch padding {
            case 0: bits == 0
            case 1: bits == 2
            case 2: bits == 4
            default: false
            }
        guard validEnd, accumulator & ((1 << bits) - 1) == 0 else { throw invalidBase64() }
        if !decoded.isEmpty { try writer.write(contentsOf: decoded) }
    }

    private static func value(of byte: UInt8) -> UInt8? {
        switch byte {
        case 0x41...0x5A: byte - 0x41
        case 0x61...0x7A: byte - 0x61 + 26
        case 0x30...0x39: byte - 0x30 + 52
        case 0x2B: 62
        case 0x2F: 63
        default: nil
        }
    }

    private static func invalidBase64() -> EngineError {
        .invalidInput(
            .malformed(
                String(localized: "This file is not valid Base64.", comment: "Rejects malformed Base64 input")))
    }
}
