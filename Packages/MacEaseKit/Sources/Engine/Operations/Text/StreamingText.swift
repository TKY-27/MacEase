import Darwin
import Formats
import Foundation

enum StreamingText {
    static let chunkBytes = 64 * 1024
    private static let maximumIncompleteBytes = 3
    static let maximumGraphemeBytes = 1024 * 1024

    private struct Source {
        let encoding: SourceTextEncoding
        let prefix: Data
    }

    static func transcode(
        _ input: URL, to output: URL, target: TextEncodingTarget, source: SourceTextEncoding?, settings: TextSettings
    ) throws -> (encoding: String.Encoding, replaced: Bool) {
        let detected = try identify(input, assuming: source, allowingAmbiguity: false)
        let header = try TextEncoding.encode(
            "", as: target, unmappable: settings.unmappable, substitute: settings.shiftJISSubstitute)
        try header.data.write(to: output, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: output)
        try writer.seekToEnd()
        var pending = ""
        var replaced = false
        var line = 1
        func append(_ text: String) throws {
            let encoded = try TextEncoding.encode(
                text, as: target, unmappable: settings.unmappable, substitute: settings.shiftJISSubstitute,
                startingLine: line)
            try writer.write(contentsOf: encoded.data.dropFirst(header.data.count))
            replaced = replaced || encoded.replaced
            if target == .shiftJIS { line += text.lazy.filter(\.isNewline).count }
        }
        try chunks(input, encoding: detected.encoding.foundation, skipping: detected.prefix.count) { _, text in
            if target == .shiftJIS {
                pending += text
                if pending.utf8.count > maximumGraphemeBytes,
                    pending.contains(where: { $0.utf8.count > maximumGraphemeBytes })
                {
                    throw EngineError.invalidInput(.malformed("A text character exceeds 1 MiB"))
                }
                guard let last = pending.indices.last else { return }
                try append(String(pending[..<last]))
                pending = String(pending[last...])
            } else {
                try append(text)
            }
        }
        try append(pending)
        try writer.close()
        return (header.encoding, replaced)
    }

    static func normalize(_ input: URL, to output: URL, ending: LineEnding) throws -> String.Encoding {
        let detected = try identify(input, assuming: nil, allowingAmbiguity: true)
        try detected.prefix.write(to: output, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: output)
        try writer.seekToEnd()
        var afterCarriageReturn = false
        let wide = detected.encoding == .utf16LittleEndian || detected.encoding == .utf16BigEndian
        let bigEndian = detected.encoding == .utf16BigEndian
        let carriageReturn = UInt8(ascii: "\r")
        let lineFeed = UInt8(ascii: "\n")
        let endingBytes = ending == .crlf ? [carriageReturn, lineFeed] : [lineFeed]
        try chunks(input, encoding: detected.encoding.foundation, skipping: detected.prefix.count) { bytes, text in
            if wide {
                let normalized: [UInt16] = TextEncoding.normalized(
                    text.utf16, ending: endingBytes.map(UInt16.init), afterCarriageReturn: &afterCarriageReturn)
                let encoded = TextEncoding.utf16Data(normalized, bigEndian: bigEndian)
                try writer.write(contentsOf: encoded.dropFirst(detected.prefix.count))
            } else {
                let normalized: [UInt8] = TextEncoding.normalized(
                    Array(bytes), ending: endingBytes, afterCarriageReturn: &afterCarriageReturn)
                try writer.write(contentsOf: normalized)
            }
        }
        try writer.close()
        return detected.encoding.foundation
    }

    static func lines(_ input: URL, to output: URL, operation: LineOperation) throws -> String.Encoding {
        let detected = try identify(input, assuming: nil, allowingAmbiguity: true)
        if detected.encoding == .utf8 {
            try linesUTF8(input, prefix: detected.prefix, to: output, operation: operation)
            return .utf8
        }
        var text = ""
        try chunks(input, encoding: detected.encoding.foundation, skipping: detected.prefix.count) { _, part in
            text += part
        }
        let isBreak: (Character) -> Bool = { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }
        let ending = text.first(where: isBreak).map(String.init) ?? "\n"
        let endsWithNewline = text.last.map(isBreak) ?? false
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: isBreak).map(String.init)
        // A final break leaves one empty piece.
        if endsWithNewline || text.isEmpty { lines.removeLast() }

        switch operation {
        case .sort:
            lines.sort {
                let order = $0.compare($1, options: .numeric, locale: nil)
                return order == .orderedAscending
                    || order == .orderedSame && $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars)
            }
        case .dedupe:
            var seen = Set<String>()
            lines = lines.filter { seen.insert($0).inserted }
        case .removeEmpty:
            lines = lines.filter { !$0.allSatisfy(\.isWhitespace) }
        case .trim:
            lines = lines.map { String($0.reversed().drop(while: \.isWhitespace).reversed()) }
        }

        try detected.prefix.write(to: output, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: output)
        try writer.seekToEnd()
        let separator = try encoded(ending, as: detected.encoding)
        var buffer = Data()
        buffer.reserveCapacity(chunkBytes)
        func append(_ bytes: Data) throws {
            if bytes.count > chunkBytes - buffer.count, !buffer.isEmpty {
                try writer.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
            if bytes.count >= chunkBytes {
                try writer.write(contentsOf: bytes)
            } else {
                buffer.append(bytes)
            }
        }
        for (index, line) in lines.enumerated() {
            try Task.checkCancellation()
            if index > 0 { try append(separator) }
            try append(encoded(line, as: detected.encoding))
        }
        if endsWithNewline, !lines.isEmpty { try append(separator) }
        if !buffer.isEmpty { try writer.write(contentsOf: buffer) }
        try writer.close()
        return detected.encoding.foundation
    }

    /// Raw UTF-8 fast path avoids per-line Strings.
    private static func linesUTF8(
        _ input: URL, prefix: Data, to output: URL, operation: LineOperation
    ) throws {
        let mapped = try Data(contentsOf: input, options: .mappedIfSafe)
        let bodyStart = prefix.count
        let total = mapped.count
        let outFD = open(output.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard outFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(outFD) }
        var outBuf: [UInt8] = []
        outBuf.reserveCapacity(chunkBytes)

        func flush() throws {
            guard !outBuf.isEmpty else { return }
            try writeAll(outBuf, to: outFD)
            outBuf.removeAll(keepingCapacity: true)
        }

        func emitBytes(_ ptr: UnsafePointer<UInt8>, count: Int) throws {
            guard count > 0 else { return }
            if count > chunkBytes - outBuf.count { try flush() }
            if count >= chunkBytes {
                try writeAll(UnsafeRawBufferPointer(start: ptr, count: count), to: outFD)
            } else {
                outBuf.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))
            }
        }

        if !prefix.isEmpty {
            try prefix.withUnsafeBytes { raw in
                if let p = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                    try emitBytes(p, count: raw.count)
                }
            }
        }

        guard bodyStart < total else {
            try flush()
            return
        }

        try mapped.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let lf: UInt8 = 0x0A
            let cr: UInt8 = 0x0D
            var endingFirst: UInt8 = lf
            var endingSecond: UInt8 = 0
            var foundEnding = false
            var ranges: [(start: Int, end: Int)] = []
            ranges.reserveCapacity(max(64, (total - bodyStart) / 32))
            var cursor = bodyStart
            var endsWithNewline = false
            while cursor < total {
                let lineStart = cursor
                while cursor < total {
                    let b = base[cursor]
                    if b == lf || b == cr { break }
                    cursor += 1
                }
                let lineEnd = cursor
                ranges.append((lineStart, lineEnd))
                if cursor < total {
                    let b = base[cursor]
                    if b == cr, cursor + 1 < total, base[cursor + 1] == lf {
                        if !foundEnding {
                            endingFirst = cr
                            endingSecond = lf
                            foundEnding = true
                        }
                        cursor += 2
                    } else {
                        if !foundEnding {
                            endingFirst = b
                            foundEnding = true
                        }
                        cursor += 1
                    }
                    if cursor == total { endsWithNewline = true }
                }
            }

            @inline(__always) func emitSeparator() throws {
                if outBuf.count + 2 > chunkBytes { try flush() }
                outBuf.append(endingFirst)
                if endingSecond != 0 { outBuf.append(endingSecond) }
            }

            @inline(__always) func isASCIIWhitespace(_ b: UInt8) -> Bool {
                b == 0x20 || b == 0x09 || b == 0x0B || b == 0x0C
            }

            switch operation {
            case .trim:
                var emitted = 0
                for (index, range) in ranges.enumerated() {
                    if index & 4095 == 0 { try Task.checkCancellation() }
                    var end = range.end
                    while end > range.start {
                        let b = base[end - 1]
                        if b < 0x80 {
                            if isASCIIWhitespace(b) {
                                end -= 1
                            } else {
                                break
                            }
                        } else {
                            let s = String(
                                decoding: UnsafeBufferPointer(start: base + range.start, count: end - range.start),
                                as: UTF8.self)
                            let trimmed = String(s.reversed().drop(while: \.isWhitespace).reversed())
                            if emitted > 0 { try emitSeparator() }
                            var copy = trimmed
                            try copy.withUTF8 { buf in
                                if let ptr = buf.baseAddress { try emitBytes(ptr, count: buf.count) }
                            }
                            emitted += 1
                            end = -1
                            break
                        }
                    }
                    if end >= 0 {
                        if emitted > 0 { try emitSeparator() }
                        try emitBytes(base + range.start, count: end - range.start)
                        emitted += 1
                    }
                }
                if endsWithNewline, emitted > 0 { try emitSeparator() }

            case .removeEmpty:
                var emitted = 0
                for (index, range) in ranges.enumerated() {
                    if index & 4095 == 0 { try Task.checkCancellation() }
                    var isEmpty = true
                    var pos = range.start
                    while pos < range.end {
                        let b = base[pos]
                        if b < 0x80 {
                            if !isASCIIWhitespace(b) {
                                isEmpty = false
                                break
                            }
                            pos += 1
                        } else {
                            let s = String(
                                decoding: UnsafeBufferPointer(start: base + pos, count: range.end - pos), as: UTF8.self)
                            isEmpty = s.allSatisfy(\.isWhitespace)
                            break
                        }
                    }
                    if !isEmpty {
                        if emitted > 0 { try emitSeparator() }
                        try emitBytes(base + range.start, count: range.end - range.start)
                        emitted += 1
                    }
                }
                if endsWithNewline, emitted > 0 { try emitSeparator() }

            case .dedupe:
                var seen = Set<UTF8LineKey>()
                seen.reserveCapacity(ranges.count)
                var emitted = 0
                for (index, range) in ranges.enumerated() {
                    if index & 4095 == 0 { try Task.checkCancellation() }
                    let key = UTF8LineKey(base: base + range.start, count: range.end - range.start)
                    if seen.insert(key).inserted {
                        if emitted > 0 { try emitSeparator() }
                        try emitBytes(base + range.start, count: range.end - range.start)
                        emitted += 1
                    }
                }
                if endsWithNewline, emitted > 0 { try emitSeparator() }

            case .sort:
                var strings = ranges.map { range in
                    String(
                        decoding: UnsafeBufferPointer(start: base + range.start, count: range.end - range.start),
                        as: UTF8.self)
                }
                strings.sort {
                    let order = $0.compare($1, options: .numeric, locale: nil)
                    return order == .orderedAscending
                        || order == .orderedSame && $0.unicodeScalars.lexicographicallyPrecedes($1.unicodeScalars)
                }
                for (index, line) in strings.enumerated() {
                    if index & 4095 == 0 { try Task.checkCancellation() }
                    if index > 0 { try emitSeparator() }
                    var copy = line
                    try copy.withUTF8 { buf in
                        if let ptr = buf.baseAddress { try emitBytes(ptr, count: buf.count) }
                    }
                }
                if endsWithNewline, !strings.isEmpty { try emitSeparator() }
            }
        }
        try flush()
    }

    private struct UTF8LineKey: Hashable {
        let base: UnsafePointer<UInt8>
        let count: Int

        func hash(into hasher: inout Hasher) {
            hasher.combine(bytes: UnsafeRawBufferPointer(start: base, count: count))
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.count == rhs.count && (lhs.count == 0 || memcmp(lhs.base, rhs.base, lhs.count) == 0)
        }
    }

    private static func writeAll(_ bytes: [UInt8], to fd: Int32) throws {
        try bytes.withUnsafeBytes { try writeAll($0, to: fd) }
    }

    private static func writeAll(_ bytes: UnsafeRawBufferPointer, to fd: Int32) throws {
        guard let base = bytes.baseAddress else { return }
        var written = 0
        while written < bytes.count {
            let n = Darwin.write(fd, base.advanced(by: written), bytes.count - written)
            if n < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            written += n
        }
    }

    private static func encoded(_ text: String, as source: SourceTextEncoding) throws -> Data {
        let bytes: Data?
        switch source {
        case .utf8:
            bytes = Data(text.utf8)
        case .utf16LittleEndian, .utf16BigEndian:
            bytes = TextEncoding.utf16Data(text.utf16, bigEndian: source == .utf16BigEndian).dropFirst(2)
        case .cp932:
            bytes = text.data(using: TextEncoding.cp932)
        case .eucJP:
            bytes = text.data(using: .japaneseEUC)
        }
        guard let bytes else { throw EngineError.unexpected("source encoding did not round-trip") }
        return bytes
    }

    static func validate(_ url: URL, encoding: String.Encoding) throws {
        if encoding == .utf8 {
            guard try isValidUTF8File(url) else { throw EngineError.invalidInput(.textEncodingUndetected) }
            return
        }
        if encoding == .utf16 {
            let prefix = try prefix(of: url)
            if let (source, count) = TextEncoding.byteOrderMark(of: prefix),
                source == .utf16LittleEndian || source == .utf16BigEndian
            {
                try chunks(url, encoding: source.foundation, skipping: count) { _, _ in }
                return
            }
        }
        try chunks(url, encoding: encoding) { _, _ in }
    }

    /// Size check avoids reading mismatched files.
    static func equalContents(_ first: URL, _ second: URL) throws -> Bool {
        let fd1 = open(first.path, O_RDONLY)
        guard fd1 >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd1) }
        let fd2 = open(second.path, O_RDONLY)
        guard fd2 >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd2) }
        var st1 = stat()
        var st2 = stat()
        guard fstat(fd1, &st1) == 0, fstat(fd2, &st2) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if st1.st_size != st2.st_size { return false }
        if st1.st_size == 0 { return true }
        let bufSize = min(chunkBytes, Int(st1.st_size))
        let buf1 = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 64)
        let buf2 = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 64)
        defer {
            buf1.deallocate()
            buf2.deallocate()
        }
        while true {
            try Task.checkCancellation()
            let n1 = readExact(fd1, into: buf1, upTo: bufSize)
            if n1 < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let n2 = readExact(fd2, into: buf2, upTo: bufSize)
            if n2 < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if n1 != n2 { return false }
            if n1 == 0 { return true }
            if memcmp(buf1, buf2, n1) != 0 { return false }
        }
    }

    private static func readExact(_ fd: Int32, into buf: UnsafeMutableRawPointer, upTo count: Int) -> Int {
        var total = 0
        while total < count {
            let n = read(fd, buf.advanced(by: total), count - total)
            if n == 0 { break }
            if n < 0 {
                if errno == EINTR { continue }
                return -1
            }
            total += n
        }
        return total
    }

    private static func prefix(of url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var bytes = [UInt8](repeating: 0, count: maximumIncompleteBytes)
        let count = bytes.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { return 0 }
            return readExact(fd, into: base, upTo: maximumIncompleteBytes)
        }
        if count < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return Data(bytes.prefix(count))
    }

    private static func identify(
        _ url: URL, assuming chosen: SourceTextEncoding?, allowingAmbiguity: Bool
    ) throws -> Source {
        let prefix = try prefix(of: url)
        if let (source, count) = TextEncoding.byteOrderMark(of: prefix) {
            return Source(encoding: source, prefix: prefix.prefix(count))
        }
        if let chosen { return Source(encoding: chosen, prefix: Data()) }
        if try isValidUTF8File(url) { return Source(encoding: .utf8, prefix: Data()) }
        let cp932 = try accepts(url, as: .cp932)
        let eucJP = try accepts(url, as: .eucJP)
        if cp932, !eucJP || allowingAmbiguity { return Source(encoding: .cp932, prefix: Data()) }
        if eucJP, !cp932 { return Source(encoding: .eucJP, prefix: Data()) }
        throw EngineError.invalidInput(.textEncodingUndetected)
    }

    /// Zero-allocation byte-level UTF-8 validator.
    private static func isValidUTF8File(_ url: URL) throws -> Bool {
        let mapped = try Data(contentsOf: url, options: .mappedIfSafe)
        return try isValidUTF8(mapped)
    }

    static func isValidUTF8(_ data: Data) throws -> Bool {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return true }
            let count = raw.count
            var i = 0
            while i < count {
                if i & 65_535 == 0 { try Task.checkCancellation() }
                // ASCII 8-byte fast path.
                while i + 8 <= count {
                    let word = raw.loadUnaligned(fromByteOffset: i, as: UInt64.self)
                    if (word & 0x8080_8080_8080_8080) != 0 { break }
                    i += 8
                }
                if i >= count { break }
                let b0 = base[i]
                if b0 < 0x80 {
                    i += 1
                    continue
                }
                if b0 >= 0xC2 && b0 <= 0xDF {
                    guard i + 1 < count, (base[i + 1] & 0xC0) == 0x80 else { return false }
                    i += 2
                } else if b0 == 0xE0 {
                    guard i + 2 < count, base[i + 1] >= 0xA0 && base[i + 1] <= 0xBF, (base[i + 2] & 0xC0) == 0x80
                    else { return false }
                    i += 3
                } else if (b0 >= 0xE1 && b0 <= 0xEC) || (b0 >= 0xEE && b0 <= 0xEF) {
                    guard i + 2 < count, (base[i + 1] & 0xC0) == 0x80, (base[i + 2] & 0xC0) == 0x80 else {
                        return false
                    }
                    i += 3
                } else if b0 == 0xED {
                    guard i + 2 < count, base[i + 1] >= 0x80 && base[i + 1] <= 0x9F, (base[i + 2] & 0xC0) == 0x80
                    else { return false }
                    i += 3
                } else if b0 == 0xF0 {
                    guard i + 3 < count, base[i + 1] >= 0x90 && base[i + 1] <= 0xBF,
                        (base[i + 2] & 0xC0) == 0x80, (base[i + 3] & 0xC0) == 0x80
                    else { return false }
                    i += 4
                } else if b0 >= 0xF1 && b0 <= 0xF3 {
                    guard i + 3 < count, (base[i + 1] & 0xC0) == 0x80,
                        (base[i + 2] & 0xC0) == 0x80, (base[i + 3] & 0xC0) == 0x80
                    else { return false }
                    i += 4
                } else if b0 == 0xF4 {
                    guard i + 3 < count, base[i + 1] >= 0x80 && base[i + 1] <= 0x8F,
                        (base[i + 2] & 0xC0) == 0x80, (base[i + 3] & 0xC0) == 0x80
                    else { return false }
                    i += 4
                } else {
                    return false
                }
            }
            return true
        }
    }

    private static func accepts(_ url: URL, as source: SourceTextEncoding) throws -> Bool {
        do {
            try chunks(url, encoding: source.foundation) { _, _ in }
            return true
        } catch EngineError.invalidInput(.textEncodingUndetected) {
            return false
        }
    }

    private static func chunks(
        _ url: URL, encoding: String.Encoding, skipping: Int = 0, consume: (Data, String) throws -> Void
    ) throws {
        try Task.checkCancellation()
        let reader = try FileHandle(forReadingFrom: url)
        try reader.seek(toOffset: UInt64(skipping))
        let wide = encoding == .utf16 || encoding == .utf16LittleEndian || encoding == .utf16BigEndian
        var pending = Data()
        while let bytes = try reader.readChunk(upToCount: chunkBytes), !bytes.isEmpty {
            try Task.checkCancellation()
            try autoreleasepool {
                pending.append(bytes)
                for suffix in 0...min(maximumIncompleteBytes, pending.count) {
                    let prefix = pending.prefix(pending.count - suffix)
                    if wide, !prefix.count.isMultiple(of: MemoryLayout<UInt16>.size) { continue }
                    let decoded =
                        encoding == .utf8
                        ? String(validating: prefix, as: UTF8.self) : String(data: prefix, encoding: encoding)
                    if let text = decoded {
                        try consume(prefix, text)
                        pending = Data(pending.suffix(suffix))
                        return
                    }
                }
                throw EngineError.invalidInput(.textEncodingUndetected)
            }
        }
        guard pending.isEmpty else { throw EngineError.invalidInput(.textEncodingUndetected) }
        try reader.close()
        try Task.checkCancellation()
    }
}
