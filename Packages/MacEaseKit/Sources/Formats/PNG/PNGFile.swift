import Accelerate
import CDeflate
import Darwin
import Dispatch
import Foundation
import simd

public struct PNGChunk: Equatable, Sendable {
    public var type: String
    public var payload: Data

    public init(type: String, payload: Data) {
        self.type = type
        self.payload = payload
    }
}

enum PNGColorType: UInt8 {
    case gray = 0
    case rgb = 2
    case palette = 3
    case grayAlpha = 4
    case rgba = 6

    var channels: Int {
        switch self {
        case .gray, .palette: 1
        case .grayAlpha: 2
        case .rgb: 3
        case .rgba: 4
        }
    }
}

struct PNGRaster {
    var width: Int
    var height: Int
    var colorType: PNGColorType
    var bitDepth: Int
    /// Packed rows without filter bytes.
    var samples: any ContiguousBytes & Sendable
    var palette: [PaletteColor] = []
    var omitsOpaqueAlpha: Bool

    init<Samples: ContiguousBytes & Collection & Sendable>(
        width: Int, height: Int, colorType: PNGColorType, bitDepth: Int, samples: Samples,
        palette: [PaletteColor] = [], omitsOpaqueAlpha: Bool = false
    ) where Samples.Element == UInt8 {
        self.width = width
        self.height = height
        self.colorType = colorType
        self.bitDepth = bitDepth
        self.samples = samples
        self.palette = palette
        self.omitsOpaqueAlpha = omitsOpaqueAlpha
    }

    var sampleCount: Int { samples.withUnsafeBytes { $0.count } }
    var rowBytes: Int { (width * colorType.channels * bitDepth + 7) / 8 }
    var sourceRowBytes: Int { omitsOpaqueAlpha ? width * 4 : rowBytes }
    var bytesPerPixel: Int { max(1, colorType.channels * bitDepth / 8) }
}

enum PNGFilterStrategy: CaseIterable {
    case none
    case adaptive
    case paeth
}

public enum PNGOutputError: Error, Equatable {
    case sizeLimitExceeded
}

public enum PNGFile {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    static let maximumLevel: Int32 = 12
    static let trialLevel: Int32 = 6
    private static let mmapThreshold = 256 * 1024

    struct Prepared: Sendable {
        var filtered: Data
        var chunks: [PNGChunk]
    }

    /// Color-type independent, so copied verbatim.
    static let portableAncillaryTypes: Set<String> = [
        "iCCP", "sRGB", "gAMA", "cHRM", "cICP", "mDCV", "cLLI", "pHYs", "eXIf", "iTXt", "tEXt", "zTXt", "tIME",
    ]

    public static func fixedBytes(in encoded: Data) throws -> Int {
        try chunks(in: encoded).reduce(encoded.count) { total, chunk in
            chunk.type == "IDAT" ? total - chunk.payload.count : total
        }
    }

    package static func removeMetadata(from encoded: NSMutableData) throws {
        let ranges = try chunks(in: encoded as Data).compactMap { chunk -> NSRange? in
            guard ["eXIf", "iTXt", "tEXt", "zTXt"].contains(chunk.type) else { return nil }
            // Include length, type and CRC.
            return NSRange(location: chunk.payload.startIndex - 8, length: chunk.payload.count + 12)
        }
        for range in ranges.reversed() {
            encoded.replaceBytes(in: range, withBytes: nil, length: 0)
        }
    }

    static func chunks(in file: Data) throws -> [PNGChunk] {
        let chunkOverhead = 12
        let lengthWidth = 4
        let payloadOffset = 8
        guard file.starts(with: signature) else { throw FormatError.corrupt("not a PNG") }
        var chunks: [PNGChunk] = []
        var offset = file.startIndex + signature.count
        while file.endIndex - offset >= chunkOverhead {
            let length = file[offset..<(offset + lengthWidth)].reduce(0) { $0 << 8 | Int($1) }
            guard length <= file.endIndex - offset - chunkOverhead else {
                throw FormatError.corrupt("truncated PNG chunk")
            }
            let type = String(decoding: file[(offset + lengthWidth)..<(offset + payloadOffset)], as: UTF8.self)
            chunks.append(
                PNGChunk(type: type, payload: file[(offset + payloadOffset)..<(offset + payloadOffset + length)]))
            offset += chunkOverhead + length
            if type == "IEND" { return chunks }
        }
        throw FormatError.corrupt("PNG ends before IEND")
    }

    static func encode(
        _ raster: PNGRaster,
        transparency: [UInt8]? = nil,
        ancillary: [PNGChunk] = [],
        strategy: PNGFilterStrategy,
        level: Int32,
        maximumCompressedBytes: Int64? = nil,
        cancelled: (() -> Bool)? = nil
    ) throws -> Data {
        let prepared = try prepare(
            raster, transparency: transparency, ancillary: ancillary, strategy: strategy, cancelled: cancelled)
        return try encode(prepared, level: level, maximumCompressedBytes: maximumCompressedBytes)
    }

    static func prepare(
        _ raster: PNGRaster, transparency: [UInt8]? = nil, ancillary: [PNGChunk] = [],
        strategy: PNGFilterStrategy, cancelled: (() -> Bool)? = nil
    ) throws -> Prepared {
        guard raster.width > 0, raster.height > 0,
            UInt32(exactly: raster.width) != nil, UInt32(exactly: raster.height) != nil,
            raster.bitDepth > 0, UInt8(exactly: raster.bitDepth) != nil,
            !raster.omitsOpaqueAlpha || raster.colorType == .rgb && raster.bitDepth == 8
        else {
            throw FormatError.corrupt(String(localized: "PNG raster out of range", comment: "Invalid image metadata"))
        }
        let (sampleBytes, overflow) = raster.sourceRowBytes.multipliedReportingOverflow(by: raster.height)
        guard !overflow, sampleBytes == raster.sampleCount, sampleBytes <= Int.max - raster.height else {
            throw FormatError.corrupt(String(localized: "PNG raster out of range", comment: "Invalid image metadata"))
        }
        var header = Data()
        header.appendBigEndian(UInt32(raster.width))
        header.appendBigEndian(UInt32(raster.height))
        header.append(contentsOf: [UInt8(raster.bitDepth), raster.colorType.rawValue, 0, 0, 0])
        var chunks = [PNGChunk(type: "IHDR", payload: header)] + ancillary
        if raster.colorType == .palette {
            chunks.append(
                PNGChunk(type: "PLTE", payload: Data(raster.palette.flatMap { [$0.red, $0.green, $0.blue] })))
        }
        if let transparency, !transparency.isEmpty {
            chunks.append(PNGChunk(type: "tRNS", payload: Data(transparency)))
        }
        return Prepared(filtered: try filtered(raster, strategy: strategy, cancelled: cancelled), chunks: chunks)
    }

    static func encode(
        _ prepared: Prepared, level: Int32, maximumCompressedBytes: Int64? = nil
    ) throws -> Data {
        var chunks = prepared.chunks
        chunks.append(
            PNGChunk(
                type: "IDAT",
                payload: try compress(
                    prepared.filtered, level: level, maximumBytes: maximumCompressedBytes)))
        chunks.append(PNGChunk(type: "IEND", payload: Data()))
        var count = signature.count
        for chunk in chunks {
            guard chunk.payload.count <= Int(UInt32.max), chunk.type.utf8.count == 4 else {
                throw FormatError.corrupt(
                    String(localized: "PNG chunk too large", comment: "Unrepresentable image chunk"))
            }
            let (next, overflow) = count.addingReportingOverflow(chunk.payload.count + 12)
            guard !overflow else { throw FormatError.encoderFailure("PNG output allocation") }
            count = next
        }
        var output = try mappedBytes(count: count)
        output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) in
            UnsafeMutableRawBufferPointer(rebasing: destination[..<signature.count]).copyBytes(from: signature)
            var offset = signature.count
            for chunk in chunks {
                let end = offset + chunk.payload.count + 12
                write(chunk, to: UnsafeMutableRawBufferPointer(rebasing: destination[offset..<end]))
                offset = end
            }
        }
        return output
    }

    static func serialized(_ chunk: PNGChunk) -> Data {
        var output = Data(count: chunk.payload.count + chunk.type.utf8.count + 8)
        output.withUnsafeMutableBytes { write(chunk, to: $0) }
        return output
    }

    private static func write(_ chunk: PNGChunk, to output: UnsafeMutableRawBufferPointer) {
        withUnsafeBytes(of: UInt32(chunk.payload.count).bigEndian) {
            UnsafeMutableRawBufferPointer(rebasing: output[..<4]).copyBytes(from: $0)
        }
        let typeBytes = Array(chunk.type.utf8)
        let payloadOffset = 4 + typeBytes.count
        let checksumOffset = payloadOffset + chunk.payload.count
        UnsafeMutableRawBufferPointer(rebasing: output[4..<payloadOffset]).copyBytes(from: typeBytes)
        chunk.payload.withUnsafeBytes {
            UnsafeMutableRawBufferPointer(rebasing: output[payloadOffset..<checksumOffset]).copyBytes(from: $0)
        }
        let initial = typeBytes.withUnsafeBytes { libdeflate_crc32(0, $0.baseAddress, $0.count) }
        let crc = chunk.payload.withUnsafeBytes { libdeflate_crc32(initial, $0.baseAddress, $0.count) }
        withUnsafeBytes(of: crc.bigEndian) {
            UnsafeMutableRawBufferPointer(rebasing: output[checksumOffset...]).copyBytes(from: $0)
        }
    }

    static func compress(
        _ input: Data, level: Int32, maximumBytes: Int64? = nil
    ) throws -> Data {
        guard let compressor = libdeflate_alloc_compressor(level) else {
            throw FormatError.encoderFailure("libdeflate allocation")
        }
        defer { libdeflate_free_compressor(compressor) }
        let bound = libdeflate_zlib_compress_bound(compressor, input.count)
        guard bound <= Int(UInt32.max) else {
            throw FormatError.corrupt(String(localized: "PNG chunk too large", comment: "Unrepresentable image chunk"))
        }
        let capacity: Int
        if let maximumBytes {
            guard maximumBytes > 0, let limit = Int(exactly: maximumBytes) else {
                throw PNGOutputError.sizeLimitExceeded
            }
            capacity = min(bound, limit)
        } else {
            capacity = bound
        }
        var output = try mappedBytes(count: capacity)
        let written = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { target in
                libdeflate_zlib_compress(compressor, source.baseAddress, source.count, target.baseAddress, target.count)
            }
        }
        guard written > 0 else {
            if capacity < bound { throw PNGOutputError.sizeLimitExceeded }
            throw FormatError.encoderFailure("deflate output did not fit")
        }
        return output.prefix(written)
    }

    static func mappedBytes(count: Int) throws -> Data {
        if count < mmapThreshold {
            return Data(count: count)
        }
        guard let mapping = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0),
            mapping != MAP_FAILED
        else { throw FormatError.encoderFailure("PNG work allocation") }
        return Data(bytesNoCopy: mapping, count: count, deallocator: .unmap)
    }

    /// For sources that were not PNG.
    public static func metadataChunks(iccProfile: Data?, xmp: Data?) throws -> [PNGChunk] {
        var chunks: [PNGChunk] = []
        if let iccProfile {
            var payload = Data("ICC Profile".utf8)
            payload.append(contentsOf: [0, 0])
            let compressed = try compress(iccProfile, level: maximumLevel)
            guard compressed.count <= Int(UInt32.max) - payload.count else {
                throw FormatError.corrupt(
                    String(localized: "PNG chunk too large", comment: "Unrepresentable image chunk"))
            }
            payload.append(compressed)
            chunks.append(PNGChunk(type: "iCCP", payload: payload))
        }
        if let xmp {
            var payload = Data("XML:com.adobe.xmp".utf8)
            payload.append(contentsOf: [0, 0, 0, 0, 0])
            guard xmp.count <= Int(UInt32.max) - payload.count else {
                throw FormatError.corrupt(
                    String(localized: "PNG chunk too large", comment: "Unrepresentable image chunk"))
            }
            payload.append(xmp)
            chunks.append(PNGChunk(type: "iTXt", payload: payload))
        }
        return chunks
    }

    private static func filtered(
        _ raster: PNGRaster, strategy: PNGFilterStrategy, cancelled: (() -> Bool)?
    ) throws -> Data {
        let width = raster.width
        let height = raster.height
        let rowBytes = raster.rowBytes
        let sourceRowBytes = raster.sourceRowBytes
        let bpp = raster.bytesPerPixel
        let omitsOpaqueAlpha = raster.omitsOpaqueAlpha
        let bitDepth = raster.bitDepth
        let outStride = rowBytes + 1
        let count = outStride * height
        var filtered = try mappedBytes(count: count)

        let totalWork = rowBytes * height
        let stripeCount =
            (height >= 64 && totalWork >= 131_072)
            ? min(8, min(height / 16, max(1, ProcessInfo.processInfo.activeProcessorCount))) : 1
        var wasCancelled = false

        filtered.withUnsafeMutableBytes { outRaw in
            raster.samples.withUnsafeBytes { inRaw in
                guard let outBase = outRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    let inBase = inRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return }

                if stripeCount == 1 {
                    wasCancelled = !filterStripe(
                        startRow: 0, endRow: height, width: width, rowBytes: rowBytes,
                        sourceRowBytes: sourceRowBytes, bpp: bpp, bitDepth: bitDepth,
                        omitsOpaqueAlpha: omitsOpaqueAlpha, strategy: strategy,
                        inBase: inBase, outBase: outBase, cancelled: cancelled)
                } else {
                    if cancelled?() == true {
                        wasCancelled = true
                        return
                    }
                    let rawIn = UInt(bitPattern: inBase)
                    let rawOut = UInt(bitPattern: outBase)
                    let rowsPerStripe = (height + stripeCount - 1) / stripeCount
                    DispatchQueue.concurrentPerform(iterations: stripeCount) { stripe in
                        let startRow = stripe * rowsPerStripe
                        let endRow = min(height, startRow + rowsPerStripe)
                        guard startRow < endRow,
                            let srcPtr = UnsafePointer<UInt8>(bitPattern: rawIn),
                            let dstPtr = UnsafeMutablePointer<UInt8>(bitPattern: rawOut)
                        else { return }
                        _ = filterStripe(
                            startRow: startRow, endRow: endRow, width: width, rowBytes: rowBytes,
                            sourceRowBytes: sourceRowBytes, bpp: bpp, bitDepth: bitDepth,
                            omitsOpaqueAlpha: omitsOpaqueAlpha, strategy: strategy,
                            inBase: srcPtr, outBase: dstPtr, cancelled: nil)
                    }
                    if cancelled?() == true { wasCancelled = true }
                }
            }
        }
        if wasCancelled { throw CancellationError() }
        return filtered
    }

    private static func filterStripe(
        startRow: Int, endRow: Int, width: Int, rowBytes: Int, sourceRowBytes: Int,
        bpp: Int, bitDepth: Int, omitsOpaqueAlpha: Bool, strategy: PNGFilterStrategy,
        inBase: UnsafePointer<UInt8>, outBase: UnsafeMutablePointer<UInt8>,
        cancelled: (() -> Bool)?
    ) -> Bool {
        let outStride = rowBytes + 1
        let zeroRow = [UInt8](repeating: 0, count: rowBytes)
        let stripeRows = endRow - startRow
        var strippedRGB: [UInt8] = []
        let hasPriorRow = startRow > 0
        let rgbStartRow = hasPriorRow ? startRow - 1 : startRow
        let rgbRowCount = endRow - rgbStartRow
        if omitsOpaqueAlpha {
            strippedRGB = [UInt8](unsafeUninitializedCapacity: rgbRowCount * rowBytes) { buffer, initialized in
                var src = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: inBase + rgbStartRow * sourceRowBytes),
                    height: vImagePixelCount(rgbRowCount), width: vImagePixelCount(width), rowBytes: sourceRowBytes)
                var dst = vImage_Buffer(
                    data: buffer.baseAddress, height: vImagePixelCount(rgbRowCount),
                    width: vImagePixelCount(width), rowBytes: rowBytes)
                vImageConvert_RGBA8888toRGB888(&src, &dst, vImage_Flags(kvImageNoFlags))
                initialized = rgbRowCount * rowBytes
            }
        }

        let effectiveNone = strategy == .none || (strategy == .adaptive && bitDepth < 8)
        var cand1 = effectiveNone || strategy == .paeth ? [] : [UInt8](repeating: 0, count: rowBytes)
        var cand2 = effectiveNone || strategy == .paeth ? [] : [UInt8](repeating: 0, count: rowBytes)
        var cand3 = effectiveNone || strategy == .paeth ? [] : [UInt8](repeating: 0, count: rowBytes)
        var cand4 = effectiveNone || strategy == .paeth ? [] : [UInt8](repeating: 0, count: rowBytes)

        return zeroRow.withUnsafeBufferPointer { zeroBuf in
            guard let zeroPtr = zeroBuf.baseAddress else { return true }
            return cand1.withUnsafeMutableBufferPointer { c1 in
                cand2.withUnsafeMutableBufferPointer { c2 in
                    cand3.withUnsafeMutableBufferPointer { c3 in
                        cand4.withUnsafeMutableBufferPointer { c4 in
                            strippedRGB.withUnsafeBufferPointer { rgbBuf in
                                let rgbPtr = rgbBuf.baseAddress
                                for localRow in 0..<stripeRows {
                                    if cancelled?() == true { return false }
                                    let y = startRow + localRow
                                    let cur: UnsafePointer<UInt8>
                                    let prev: UnsafePointer<UInt8>
                                    if omitsOpaqueAlpha, let rgbPtr {
                                        let idx = y - rgbStartRow
                                        cur = rgbPtr + idx * rowBytes
                                        prev = y == 0 ? zeroPtr : rgbPtr + (idx - 1) * rowBytes
                                    } else {
                                        cur = inBase + y * rowBytes
                                        prev = y == 0 ? zeroPtr : inBase + (y - 1) * rowBytes
                                    }
                                    let dst = outBase + y * outStride
                                    if effectiveNone {
                                        dst[0] = 0
                                        memcpy(dst + 1, cur, rowBytes)
                                        continue
                                    }
                                    if strategy == .paeth {
                                        dst[0] = 4
                                        _ = filterPaeth(
                                            cur: cur, prev: prev, count: rowBytes, bpp: bpp, dst: dst + 1, score: false)
                                        continue
                                    }
                                    guard let p1 = c1.baseAddress, let p2 = c2.baseAddress,
                                        let p3 = c3.baseAddress, let p4 = c4.baseAddress
                                    else { continue }
                                    // Adaptive evaluates all five filters via SIMD.
                                    var bestFilter: UInt8 = 0
                                    var bestScore = scoreNone(cur: cur, count: rowBytes)
                                    let s1 = filterSub(cur: cur, count: rowBytes, bpp: bpp, dst: p1)
                                    if s1 < bestScore {
                                        bestScore = s1
                                        bestFilter = 1
                                    }
                                    let s2 = filterUp(cur: cur, prev: prev, count: rowBytes, dst: p2)
                                    if s2 < bestScore {
                                        bestScore = s2
                                        bestFilter = 2
                                    }
                                    let s3 = filterAverage(cur: cur, prev: prev, count: rowBytes, bpp: bpp, dst: p3)
                                    if s3 < bestScore {
                                        bestScore = s3
                                        bestFilter = 3
                                    }
                                    let s4 = filterPaeth(
                                        cur: cur, prev: prev, count: rowBytes, bpp: bpp, dst: p4, score: true)
                                    if s4 < bestScore {
                                        bestScore = s4
                                        bestFilter = 4
                                    }
                                    dst[0] = bestFilter
                                    switch bestFilter {
                                    case 0: memcpy(dst + 1, cur, rowBytes)
                                    case 1: memcpy(dst + 1, p1, rowBytes)
                                    case 2: memcpy(dst + 1, p2, rowBytes)
                                    case 3: memcpy(dst + 1, p3, rowBytes)
                                    default: memcpy(dst + 1, p4, rowBytes)
                                    }
                                }
                                return true
                            }
                        }
                    }
                }
            }
        }
    }

    @inline(__always)
    private static func load16(_ ptr: UnsafePointer<UInt8>) -> SIMD16<UInt8> {
        var value = SIMD16<UInt8>.zero
        withUnsafeMutableBytes(of: &value) { dst in
            _ = memcpy(dst.baseAddress, ptr, 16)
        }
        return value
    }

    @inline(__always)
    private static func store16(_ value: SIMD16<UInt8>, to ptr: UnsafeMutablePointer<UInt8>) {
        var copy = value
        withUnsafeBytes(of: &copy) { src in
            _ = memcpy(ptr, src.baseAddress, 16)
        }
    }

    @inline(__always)
    private static func load8(_ ptr: UnsafePointer<UInt8>) -> SIMD8<UInt8> {
        var value = SIMD8<UInt8>.zero
        withUnsafeMutableBytes(of: &value) { dst in
            _ = memcpy(dst.baseAddress, ptr, 8)
        }
        return value
    }

    @inline(__always)
    private static func store8(_ value: SIMD8<UInt8>, to ptr: UnsafeMutablePointer<UInt8>) {
        var copy = value
        withUnsafeBytes(of: &copy) { src in
            _ = memcpy(ptr, src.baseAddress, 8)
        }
    }

    @inline(__always)
    private static func accumulateAbs(_ v: SIMD16<UInt8>, into acc: inout SIMD8<UInt32>) {
        let mag = pointwiseMin(v, SIMD16<UInt8>.zero &- v)
        acc &+= SIMD8<UInt32>(truncatingIfNeeded: mag.lowHalf) &+ SIMD8<UInt32>(truncatingIfNeeded: mag.highHalf)
    }

    @inline(__always)
    private static func accumulateAbs(_ v: SIMD8<UInt8>, into acc: inout SIMD8<UInt32>) {
        let mag = pointwiseMin(v, SIMD8<UInt8>.zero &- v)
        acc &+= SIMD8<UInt32>(truncatingIfNeeded: mag)
    }

    private static func scoreNone(cur: UnsafePointer<UInt8>, count: Int) -> Int {
        var acc = SIMD8<UInt32>.zero
        var i = 0
        while i + 16 <= count {
            accumulateAbs(load16(cur + i), into: &acc)
            i += 16
        }
        var score = Int(acc.wrappedSum())
        while i < count {
            score &+= Int(Int8(bitPattern: cur[i]).magnitude)
            i += 1
        }
        return score
    }

    private static func filterSub(
        cur: UnsafePointer<UInt8>, count: Int, bpp: Int, dst: UnsafeMutablePointer<UInt8>
    ) -> Int {
        var score = 0
        let prefix = min(bpp, count)
        for i in 0..<prefix {
            let v = cur[i]
            dst[i] = v
            score &+= Int(Int8(bitPattern: v).magnitude)
        }
        var acc = SIMD8<UInt32>.zero
        var i = prefix
        while i + 16 <= count {
            let v = load16(cur + i) &- load16(cur + i - bpp)
            store16(v, to: dst + i)
            accumulateAbs(v, into: &acc)
            i += 16
        }
        score &+= Int(acc.wrappedSum())
        while i < count {
            let v = cur[i] &- cur[i - bpp]
            dst[i] = v
            score &+= Int(Int8(bitPattern: v).magnitude)
            i += 1
        }
        return score
    }

    private static func filterUp(
        cur: UnsafePointer<UInt8>, prev: UnsafePointer<UInt8>, count: Int, dst: UnsafeMutablePointer<UInt8>
    ) -> Int {
        var acc = SIMD8<UInt32>.zero
        var i = 0
        while i + 16 <= count {
            let v = load16(cur + i) &- load16(prev + i)
            store16(v, to: dst + i)
            accumulateAbs(v, into: &acc)
            i += 16
        }
        var score = Int(acc.wrappedSum())
        while i < count {
            let v = cur[i] &- prev[i]
            dst[i] = v
            score &+= Int(Int8(bitPattern: v).magnitude)
            i += 1
        }
        return score
    }

    private static func filterAverage(
        cur: UnsafePointer<UInt8>, prev: UnsafePointer<UInt8>, count: Int, bpp: Int, dst: UnsafeMutablePointer<UInt8>
    ) -> Int {
        var score = 0
        let prefix = min(bpp, count)
        for i in 0..<prefix {
            let v = cur[i] &- (prev[i] >> 1)
            dst[i] = v
            score &+= Int(Int8(bitPattern: v).magnitude)
        }
        var acc = SIMD8<UInt32>.zero
        var i = prefix
        while i + 16 <= count {
            let a = load16(cur + i - bpp)
            let b = load16(prev + i)
            let avg = (a & b) &+ ((a ^ b) &>> 1)
            let v = load16(cur + i) &- avg
            store16(v, to: dst + i)
            accumulateAbs(v, into: &acc)
            i += 16
        }
        score &+= Int(acc.wrappedSum())
        while i < count {
            let a = cur[i - bpp]
            let b = prev[i]
            let avg = (a & b) &+ ((a ^ b) >> 1)
            let v = cur[i] &- avg
            dst[i] = v
            score &+= Int(Int8(bitPattern: v).magnitude)
            i += 1
        }
        return score
    }

    private static func filterPaeth(
        cur: UnsafePointer<UInt8>, prev: UnsafePointer<UInt8>, count: Int, bpp: Int,
        dst: UnsafeMutablePointer<UInt8>, score computeScore: Bool
    ) -> Int {
        var score = 0
        let prefix = min(bpp, count)
        for i in 0..<prefix {
            let v = cur[i] &- paeth(0, prev[i], 0)
            dst[i] = v
            if computeScore { score &+= Int(Int8(bitPattern: v).magnitude) }
        }
        var acc = SIMD8<UInt32>.zero
        var i = prefix
        while i + 8 <= count {
            let a = SIMD8<Int16>(truncatingIfNeeded: load8(cur + i - bpp))
            let b = SIMD8<Int16>(truncatingIfNeeded: load8(prev + i))
            let c = SIMD8<Int16>(truncatingIfNeeded: load8(prev + i - bpp))
            let dA = b &- c
            let dB = a &- c
            let dC = dA &+ dB
            let pa = absInt16(dA)
            let pb = absInt16(dB)
            let pc = absInt16(dC)
            let useA = (pa .<= pb) .& (pa .<= pc)
            let useB = pb .<= pc
            let pred = c.replacing(with: b, where: useB).replacing(with: a, where: useA)
            let v = load8(cur + i) &- SIMD8<UInt8>(truncatingIfNeeded: pred)
            store8(v, to: dst + i)
            if computeScore { accumulateAbs(v, into: &acc) }
            i += 8
        }
        if computeScore { score &+= Int(acc.wrappedSum()) }
        while i < count {
            let v = cur[i] &- paeth(cur[i - bpp], prev[i], prev[i - bpp])
            dst[i] = v
            if computeScore { score &+= Int(Int8(bitPattern: v).magnitude) }
            i += 1
        }
        return score
    }

    @inline(__always)
    private static func absInt16(_ x: SIMD8<Int16>) -> SIMD8<Int16> {
        let mask = x &>> 15
        return (x ^ mask) &- mask
    }

    @inline(__always)
    private static func paeth(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        let ia = Int(a)
        let ib = Int(b)
        let ic = Int(c)
        let p = ia + ib - ic
        let pa = abs(p - ia)
        let pb = abs(p - ib)
        let pc = abs(p - ic)
        if pa <= pb && pa <= pc { return a }
        return pb <= pc ? b : c
    }
}
