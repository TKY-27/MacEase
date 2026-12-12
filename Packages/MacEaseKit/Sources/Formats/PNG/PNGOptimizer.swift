import CoreGraphics
import Foundation
import ImageIO

public enum PNGOptimizer {
    private static let cancellationCheckMask = 4_095
    /// Never larger than `original`; pixels stay identical.
    public static func optimize(
        _ original: Data, maximumBytes: Int64? = nil, maximumCompression: Bool = true,
        cancelled: (() -> Bool)? = nil
    ) throws -> Data {
        if cancelled?() == true { throw CancellationError() }
        let chunks = try PNGFile.chunks(in: original)
        guard !chunks.contains(where: { $0.type == "acTL" }),
            let source = CGImageSourceCreateWithData(original as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return original }
        let hasProfile = chunks.contains { $0.type == "iCCP" }
        guard image.colorSpace?.model == .rgb || !hasProfile,
            let pixels = PixelBuffer(exactly: image)
        else { return original }
        let ancillary = chunks.filter { PNGFile.portableAncillaryTypes.contains($0.type) }
        // Gray PNGs cannot carry RGB profiles.
        let allowsGray = !chunks.contains { $0.type == "iCCP" }
        let candidate = try encodeLossless(
            pixels, ancillary: ancillary, allowsGray: allowsGray, maximumBytes: maximumBytes,
            maximumCompression: maximumCompression, cancelled: cancelled)
        guard candidate.count < original.count, try decodesIdentically(candidate, to: pixels) else { return original }
        return candidate
    }

    public static func encodeLossless(
        _ pixels: PixelBuffer, ancillary: [PNGChunk], allowsGray: Bool,
        maximumBytes: Int64? = nil, maximumCompression: Bool = true, cancelled: (() -> Bool)? = nil
    ) throws -> Data {
        guard pixels.pixelCount > 0 else { throw FormatError.encoderFailure("empty image") }
        var best: (size: Int, raster: PNGRaster, transparency: [UInt8]?, strategy: PNGFilterStrategy)?
        for (raster, transparency) in try rasters(for: pixels, allowsGray: allowsGray, cancelled: cancelled) {
            let strategies: [PNGFilterStrategy] = raster.colorType == .palette ? [.none] : PNGFilterStrategy.allCases
            for strategy in strategies {
                let trial = try PNGFile.encode(
                    sampled(raster), transparency: transparency, strategy: strategy, level: PNGFile.trialLevel,
                    cancelled: cancelled
                )
                if trial.count < best?.size ?? .max { best = (trial.count, raster, transparency, strategy) }
            }
        }
        guard let best else { throw FormatError.encoderFailure("no PNG candidate") }
        let prepared = try PNGFile.prepare(
            best.raster, transparency: best.transparency, ancillary: ancillary, strategy: best.strategy,
            cancelled: cancelled)
        if maximumBytes != nil || !maximumCompression {
            do {
                if cancelled?() == true { throw CancellationError() }
                let balanced = try PNGFile.encode(
                    prepared, level: PNGFile.trialLevel, maximumCompressedBytes: maximumBytes)
                if !maximumCompression || maximumBytes.map({ Int64(balanced.count) <= $0 }) == true { return balanced }
            } catch PNGOutputError.sizeLimitExceeded {
                if !maximumCompression { throw PNGOutputError.sizeLimitExceeded }
            }
        }
        if cancelled?() == true { throw CancellationError() }
        return try PNGFile.encode(
            prepared, level: PNGFile.maximumLevel, maximumCompressedBytes: maximumBytes)
    }

    static func sampled(_ raster: PNGRaster) -> PNGRaster {
        let maximumRows = 64
        guard raster.height > maximumRows else { return raster }
        var sample = raster
        sample.height = maximumRows
        var samples = [UInt8]()
        samples.reserveCapacity(raster.sourceRowBytes * maximumRows)
        raster.samples.withUnsafeBytes { bytes in
            for row in 0..<maximumRows {
                let sourceRow = row * (raster.height - 1) / (maximumRows - 1)
                let offset = sourceRow * raster.sourceRowBytes
                samples.append(contentsOf: bytes[offset..<(offset + raster.sourceRowBytes)])
            }
        }
        sample.samples = samples
        return sample
    }

    static func decodesIdentically(_ candidate: Data, to pixels: PixelBuffer) throws -> Bool {
        guard let source = CGImageSourceCreateWithData(candidate as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return false }
        return try PixelBuffer(cgImage: image).rgba == pixels.rgba
    }

    private static func rasters(
        for pixels: PixelBuffer, allowsGray: Bool, cancelled: (() -> Bool)?
    ) throws -> [(PNGRaster, [UInt8]?)] {
        let pixelCount = pixels.pixelCount
        var opaque = true
        var gray = allowsGray
        var paletteFits = true
        let tableMask = 511
        var tableKeys = [UInt32](repeating: 0, count: 512)
        var tableCounts = [Int](repeating: 0, count: 512)
        var tableOrder: [Int] = []
        tableOrder.reserveCapacity(256)
        var hasLast = false
        var lastKey: UInt32 = 0
        var lastSlot = 0

        try pixels.rgba.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for pixel in 0..<pixelCount {
                if pixel & Self.cancellationCheckMask == 0, cancelled?() == true { throw CancellationError() }
                let offset = pixel * 4
                let r = base[offset]
                let g = base[offset + 1]
                let b = base[offset + 2]
                let a = base[offset + 3]
                if opaque, a != 255 { opaque = false }
                if gray, r != g || r != b { gray = false }
                if paletteFits {
                    let key = UInt32(r) << 24 | UInt32(g) << 16 | UInt32(b) << 8 | UInt32(a)
                    if hasLast, key == lastKey {
                        tableCounts[lastSlot] += 1
                    } else {
                        var slot = Int((key &* 2_654_435_761) >> 23) & tableMask
                        while tableCounts[slot] != 0 {
                            if tableKeys[slot] == key { break }
                            slot = (slot + 1) & tableMask
                        }
                        if tableCounts[slot] == 0 {
                            if tableOrder.count >= 256 {
                                paletteFits = false
                            } else {
                                tableKeys[slot] = key
                                tableCounts[slot] = 1
                                tableOrder.append(slot)
                                hasLast = true
                                lastKey = key
                                lastSlot = slot
                            }
                        } else {
                            tableCounts[slot] += 1
                            hasLast = true
                            lastKey = key
                            lastSlot = slot
                        }
                    }
                }
                if !opaque && !gray && !paletteFits { break }
            }
        }

        var candidates: [(PNGRaster, [UInt8]?)] = []
        if paletteFits {
            let entries = tableOrder.map { (key: tableKeys[$0], count: tableCounts[$0]) }
            let ordered = entries.sorted { lhs, rhs in
                let (leftAlpha, rightAlpha) = (lhs.key & 0xFF, rhs.key & 0xFF)
                if (leftAlpha == 255) != (rightAlpha == 255) { return leftAlpha != 255 }
                return lhs.count != rhs.count ? lhs.count > rhs.count : lhs.key < rhs.key
            }
            var lookupKeys = [UInt32](repeating: 0, count: 512)
            var lookupUsed = [UInt8](repeating: 0, count: 512)
            var lookupValues = [UInt8](repeating: 0, count: 512)
            var palette: [PaletteColor] = []
            palette.reserveCapacity(ordered.count)
            for (index, entry) in ordered.enumerated() {
                var slot = Int((entry.key &* 2_654_435_761) >> 23) & tableMask
                while lookupUsed[slot] != 0 { slot = (slot + 1) & tableMask }
                lookupUsed[slot] = 1
                lookupKeys[slot] = entry.key
                lookupValues[slot] = UInt8(index)
                palette.append(
                    PaletteColor(
                        red: UInt8(entry.key >> 24), green: UInt8(entry.key >> 16 & 0xFF),
                        blue: UInt8(entry.key >> 8 & 0xFF), alpha: UInt8(entry.key & 0xFF)))
            }
            var indices = [UInt8](repeating: 0, count: pixelCount)
            try pixels.rgba.withUnsafeBufferPointer { srcBuf in
                try indices.withUnsafeMutableBufferPointer { dstBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    var prevKey: UInt32 = 0
                    var prevIndex: UInt8 = 0
                    var hasPrev = false
                    for pixel in 0..<pixelCount {
                        if pixel & Self.cancellationCheckMask == 0, cancelled?() == true { throw CancellationError() }
                        let offset = pixel * 4
                        let key =
                            UInt32(src[offset]) << 24 | UInt32(src[offset + 1]) << 16
                            | UInt32(src[offset + 2]) << 8 | UInt32(src[offset + 3])
                        if hasPrev, key == prevKey {
                            dst[pixel] = prevIndex
                            continue
                        }
                        var slot = Int((key &* 2_654_435_761) >> 23) & tableMask
                        while lookupUsed[slot] != 0 && lookupKeys[slot] != key {
                            slot = (slot + 1) & tableMask
                        }
                        guard lookupUsed[slot] != 0 else { throw FormatError.encoderFailure("palette lookup") }
                        let idx = lookupValues[slot]
                        dst[pixel] = idx
                        prevKey = key
                        prevIndex = idx
                        hasPrev = true
                    }
                }
            }
            candidates.append(
                try paletteRaster(
                    indices: indices, palette: palette, width: pixels.width, height: pixels.height, cancelled: cancelled
                ))
        }
        if gray {
            let channels = opaque ? 1 : 2
            var samples = [UInt8](repeating: 0, count: pixelCount * channels)
            try pixels.rgba.withUnsafeBufferPointer { srcBuf in
                try samples.withUnsafeMutableBufferPointer { dstBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    if opaque {
                        for pixel in 0..<pixelCount {
                            if pixel & Self.cancellationCheckMask == 0, cancelled?() == true {
                                throw CancellationError()
                            }
                            dst[pixel] = src[pixel * 4]
                        }
                    } else {
                        for pixel in 0..<pixelCount {
                            if pixel & Self.cancellationCheckMask == 0, cancelled?() == true {
                                throw CancellationError()
                            }
                            dst[pixel * 2] = src[pixel * 4]
                            dst[pixel * 2 + 1] = src[pixel * 4 + 3]
                        }
                    }
                }
            }
            let depth = opaque ? try grayDepth(samples, cancelled: cancelled) : 8
            var packed = samples
            if depth < 8 {
                let levels: Int = (1 << depth) - 1
                let step = UInt8(255 / levels)
                for index in packed.indices {
                    if index & Self.cancellationCheckMask == 0, cancelled?() == true { throw CancellationError() }
                    packed[index] /= step
                }
                packed = try pack(packed, depth: depth, width: pixels.width, cancelled: cancelled)
            }
            let raster = PNGRaster(
                width: pixels.width, height: pixels.height, colorType: opaque ? .gray : .grayAlpha, bitDepth: depth,
                samples: packed
            )
            candidates.append((raster, nil))
        } else {
            let raster: PNGRaster
            if opaque {
                raster = PNGRaster(
                    width: pixels.width, height: pixels.height, colorType: .rgb, bitDepth: 8,
                    samples: pixels.rgba, omitsOpaqueAlpha: true)
            } else {
                raster = PNGRaster(
                    width: pixels.width, height: pixels.height, colorType: .rgba, bitDepth: 8, samples: pixels.rgba)
            }
            candidates.append((raster, nil))
        }
        return candidates
    }

    private static func grayDepth(_ samples: [UInt8], cancelled: (() -> Bool)?) throws -> Int {
        for depth in [1, 2, 4] {
            let step = UInt8(255 / ((1 << depth) - 1))
            var matches = true
            for index in samples.indices {
                if index & Self.cancellationCheckMask == 0, cancelled?() == true { throw CancellationError() }
                if samples[index] % step != 0 { matches = false; break }
            }
            if matches { return depth }
        }
        return 8
    }

    static func paletteRaster<Indices: ContiguousBytes & Collection & Sendable>(
        indices: Indices, palette: [PaletteColor], width: Int, height: Int, cancelled: (() -> Bool)? = nil
    ) throws -> (
        PNGRaster, [UInt8]?
    ) where Indices.Element == UInt8 {
        let depth = palette.count <= 2 ? 1 : palette.count <= 4 ? 2 : palette.count <= 16 ? 4 : 8
        let raster: PNGRaster
        if depth == 8 {
            raster = PNGRaster(
                width: width, height: height, colorType: .palette, bitDepth: depth, samples: indices, palette: palette)
        } else {
            raster = PNGRaster(
                width: width, height: height, colorType: .palette, bitDepth: depth,
                samples: try pack(indices, depth: depth, width: width, cancelled: cancelled), palette: palette)
        }
        let transparency = palette.prefix { $0.alpha < 255 }.map(\.alpha)
        return (raster, transparency.isEmpty ? nil : transparency)
    }

    static func pack<Values: ContiguousBytes & Collection>(
        _ values: Values, depth: Int, width: Int, cancelled: (() -> Bool)? = nil
    ) throws -> [UInt8] where Values.Element == UInt8 {
        guard depth < 8 else { return Array(values) }
        let perByte = 8 / depth
        let rowBytes = (width * depth + 7) / 8
        let height = values.count / width
        var output = [UInt8](repeating: 0, count: rowBytes * height)
        try values.withUnsafeBytes { bytes in
            for y in 0..<height {
                if cancelled?() == true { throw CancellationError() }
                for x in 0..<width {
                    let value = bytes[y * width + x]
                    let shift = 8 - depth * (x % perByte + 1)
                    output[y * rowBytes + x / perByte] |= value << shift
                }
            }
        }
        return output
    }
}
