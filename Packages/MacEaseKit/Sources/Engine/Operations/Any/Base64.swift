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
        var pending = Data()
        var paddingCount = 0
        var processed = 0
        while let chunk = try reader.readChunk(upToCount: chunkSize), !chunk.isEmpty {
            try Task.checkCancellation()
            pending.append(
                contentsOf: try chunk.filter { byte in
                    if byte == 0x20 || (0x09...0x0D).contains(byte) { return false }
                    if byte == UInt8(ascii: "=") {
                        paddingCount += 1
                        guard paddingCount <= 2 else { throw invalidBase64() }
                    } else if paddingCount > 0 {
                        throw invalidBase64()
                    }
                    return true
                })
            let quads = pending.prefix(pending.count / 4 * 4)
            guard let decoded = Data(base64Encoded: quads) else { throw invalidBase64() }
            try writer.write(contentsOf: decoded)
            pending = Data(pending.suffix(pending.count - quads.count))
            processed += chunk.count
            progress(Double(processed) / Double(total))
        }
        guard pending.isEmpty else { throw invalidBase64() }
    }

    private static func invalidBase64() -> EngineError {
        .invalidInput(
            .malformed(
                String(localized: "This file is not valid Base64.", comment: "Rejects malformed Base64 input")))
    }
}
