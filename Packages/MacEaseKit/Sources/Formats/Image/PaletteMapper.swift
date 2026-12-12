import Darwin
import Dispatch
import Foundation
import simd

/// Nearest-color lookup, memoized per color.
struct PaletteMapper {
    static let bayer: [Float] = {
        let matrix: [Int] = [
            0, 32, 8, 40, 2, 34, 10, 42, 48, 16, 56, 24, 50, 18, 58, 26, 12, 44, 4, 36, 14, 46, 6, 38, 60, 28, 52, 20,
            62, 30, 54, 22, 3, 35, 11, 43, 1, 33, 9, 41, 51, 19, 59, 27, 49, 17, 57, 25, 15, 47, 7, 39, 13, 45, 5, 37,
            63, 31, 55, 23, 61, 29, 53, 21,
        ]
        return matrix.map { Float($0) / 64 - 0.5 }
    }()

    /// Threshold scale; larger patterns cost SSIM.
    static let orderedAmplitude: Float = 4
    /// Partial diffusion keeps dither noise low.
    static let diffusion: Float = 0.75
    let palette: [PaletteColor]
    private let quantizer: ColorQuantizer
    private let exactPalette: [UInt32: Int]
    private let transparentIndex: Int?
    /// Dithered colors share 6-bit cells.
    private let coarse: Bool
    private var cells: [UInt16]
    private static let cacheCount = 1 << 18
    private static let cacheShift = 14
    private static let cacheMultiplier: UInt32 = 2_654_435_761
    private static let cancellationCheckMask = 4_095
    private var exactKeys: [UInt32]
    private var exactValues: [UInt16]
    private let search: PaletteSearch
    private var lastKey: UInt32 = 0
    private var lastValue: Int = -1

    /// `transparentIndex` receives pixels below the opacity cutoff.
    init(palette: [PaletteColor], includesAlpha: Bool, dithering: Dithering, transparentIndex: Int? = nil) {
        self.palette = palette
        let quantizer = ColorQuantizer(includesAlpha: includesAlpha)
        self.quantizer = quantizer
        self.transparentIndex = transparentIndex
        var exact: [UInt32: Int] = [:]
        exact.reserveCapacity(palette.count)
        for (index, color) in palette.enumerated() where index != transparentIndex {
            let key = Self.packedKey(red: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
            if exact[key] == nil { exact[key] = index }
        }
        exactPalette = exact
        let points = palette.enumerated().map { index, color in
            index == transparentIndex ? SIMD4(repeating: .greatestFiniteMagnitude) : quantizer.point(color)
        }
        search = PaletteSearch(points: points)
        coarse = dithering != .none
        exactKeys = dithering == .none ? [UInt32](repeating: 0, count: Self.cacheCount) : []
        exactValues = dithering == .none ? [UInt16](repeating: .max, count: Self.cacheCount) : []
        cells = coarse ? [UInt16](repeating: .max, count: 1 << (includesAlpha ? 22 : 18)) : []
    }

    @inline(__always)
    private static func packedKey(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) -> UInt32 {
        UInt32(red) << 24 | UInt32(green) << 16 | UInt32(blue) << 8 | UInt32(alpha)
    }

    @inline(__always)
    mutating func index(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) -> Int {
        if let transparentIndex, alpha < PaletteColor.opacityCutoff { return transparentIndex }
        let opacity = quantizer.includesAlpha ? alpha : 255
        if coarse {
            var key = Int(red >> 2) << 12 | Int(green >> 2) << 6 | Int(blue >> 2)
            if quantizer.includesAlpha { key = key << 4 | Int(alpha >> 4) }
            let cached = cells[key]
            if cached != .max { return Int(cached) }
            let nearest = nearestIndex(red: red, green: green, blue: blue, alpha: opacity)
            cells[key] = UInt16(nearest)
            return nearest
        }
        let key = Self.packedKey(red: red, green: green, blue: blue, alpha: opacity)
        if lastValue >= 0, lastKey == key { return lastValue }
        let slot = Int((key &* Self.cacheMultiplier) >> Self.cacheShift)
        if exactValues[slot] != .max, exactKeys[slot] == key {
            let result = Int(exactValues[slot])
            lastKey = key
            lastValue = result
            return result
        }
        let nearest = nearestIndex(red: red, green: green, blue: blue, alpha: opacity)
        exactKeys[slot] = key
        exactValues[slot] = UInt16(nearest)
        lastKey = key
        lastValue = nearest
        return nearest
    }

    @inline(__always)
    private func nearestIndex(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) -> Int {
        let key = Self.packedKey(red: red, green: green, blue: blue, alpha: alpha)
        if let hit = exactPalette[key] { return hit }
        return search.nearest(quantizer.point(PaletteColor(red: red, green: green, blue: blue, alpha: alpha)))
    }

    mutating func map(_ pixels: [UInt8], width: Int, height: Int, dithering: Dithering, cancelled: (() -> Bool)? = nil)
        -> [UInt8]
    {
        var indices = [UInt8](repeating: 0, count: pixels.count / 4)
        let completed = indices.withUnsafeMutableBytes { destination in
            map(pixels, width: width, height: height, dithering: dithering, into: destination, cancelled: cancelled)
        }
        return completed ? indices : []
    }

    mutating func map(
        _ pixels: [UInt8], width: Int, height: Int, dithering: Dithering,
        into indices: UnsafeMutableRawBufferPointer, cancelled: (() -> Bool)? = nil
    ) -> Bool {
        switch dithering {
        case .none: mapDirect(pixels, into: indices, cancelled: cancelled)
        case .ordered: mapOrdered(pixels, width: width, height: height, into: indices, cancelled: cancelled)
        case .floydSteinberg:
            mapDiffused(pixels, width: width, height: height, into: indices, cancelled: cancelled)
        }
    }

    private mutating func mapDirect(
        _ pixels: [UInt8], into indices: UnsafeMutableRawBufferPointer, cancelled: (() -> Bool)?
    ) -> Bool {
        let pixelCount = pixels.count / 4
        if pixelCount >= 65_536 {
            if cancelled?() == true { return false }
            let stripes = min(8, max(1, ProcessInfo.processInfo.activeProcessorCount))
            let chunk = (pixelCount + stripes - 1) / stripes
            let searchTree = self.search
            let exact = self.exactPalette
            let quantizer = self.quantizer
            let transparent = self.transparentIndex
            pixels.withUnsafeBufferPointer { source in
                guard let src = source.baseAddress,
                    let dst = indices.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return }
                let rawSrc = UInt(bitPattern: src)
                let rawDst = UInt(bitPattern: dst)
                DispatchQueue.concurrentPerform(iterations: stripes) { stripe in
                    let start = stripe * chunk
                    let end = min(pixelCount, start + chunk)
                    guard start < end,
                        let sPtr = UnsafePointer<UInt8>(bitPattern: rawSrc),
                        let dPtr = UnsafeMutablePointer<UInt8>(bitPattern: rawDst)
                    else { return }
                    let localMask = (1 << 15) - 1
                    var keys = [UInt32](repeating: 0, count: localMask + 1)
                    var values = [UInt16](repeating: .max, count: localMask + 1)
                    var prevKey: UInt32 = 0
                    var prevVal: UInt8 = 0
                    var hasPrev = false
                    let includesAlpha = quantizer.includesAlpha
                    for pixel in start..<end {
                        let base = pixel * 4
                        let r = sPtr[base]
                        let g = sPtr[base + 1]
                        let b = sPtr[base + 2]
                        let a = sPtr[base + 3]
                        if let transparent, a < PaletteColor.opacityCutoff {
                            dPtr[pixel] = UInt8(transparent)
                            continue
                        }
                        let opacity = includesAlpha ? a : 255
                        let key = UInt32(r) << 24 | UInt32(g) << 16 | UInt32(b) << 8 | UInt32(opacity)
                        if hasPrev, key == prevKey {
                            dPtr[pixel] = prevVal
                            continue
                        }
                        let slot = Int((key &* Self.cacheMultiplier) >> 17) & localMask
                        let mapped: UInt8
                        if values[slot] != .max, keys[slot] == key {
                            mapped = UInt8(values[slot])
                        } else {
                            let idx =
                                exact[key]
                                ?? searchTree.nearest(
                                    quantizer.point(PaletteColor(red: r, green: g, blue: b, alpha: opacity)))
                            keys[slot] = key
                            values[slot] = UInt16(idx)
                            mapped = UInt8(idx)
                        }
                        dPtr[pixel] = mapped
                        prevKey = key
                        prevVal = mapped
                        hasPrev = true
                    }
                }
            }
            return cancelled?() != true
        }
        return pixels.withUnsafeBufferPointer { source in
            guard let src = source.baseAddress,
                let dst = indices.baseAddress?.assumingMemoryBound(to: UInt8.self)
            else { return true }
            for pixel in 0..<pixelCount {
                if pixel & Self.cancellationCheckMask == 0, cancelled?() == true { return false }
                let base = pixel * 4
                dst[pixel] = UInt8(
                    index(red: src[base], green: src[base + 1], blue: src[base + 2], alpha: src[base + 3]))
            }
            return true
        }
    }

    private mutating func mapOrdered(
        _ pixels: [UInt8], width: Int, height: Int, into indices: UnsafeMutableRawBufferPointer,
        cancelled: (() -> Bool)?
    ) -> Bool {
        let amplitude = Self.orderedAmplitude
        return pixels.withUnsafeBufferPointer { source in
            guard let src = source.baseAddress,
                let dst = indices.baseAddress?.assumingMemoryBound(to: UInt8.self)
            else { return true }
            for y in 0..<height {
                if y & 15 == 0, cancelled?() == true { return false }
                let bayerRow = (y & 7) * 8
                let rowOffset = y * width
                for x in 0..<width {
                    let pixel = rowOffset + x
                    let base = pixel * 4
                    let threshold = Self.bayer[bayerRow + (x & 7)] * amplitude
                    let r = UInt8(min(max(Float(src[base]) + threshold, 0), 255))
                    let g = UInt8(min(max(Float(src[base + 1]) + threshold, 0), 255))
                    let b = UInt8(min(max(Float(src[base + 2]) + threshold, 0), 255))
                    dst[pixel] = UInt8(index(red: r, green: g, blue: b, alpha: src[base + 3]))
                }
            }
            return true
        }
    }

    private mutating func mapDiffused(
        _ pixels: [UInt8], width: Int, height: Int, into indices: UnsafeMutableRawBufferPointer,
        cancelled: (() -> Bool)?
    ) -> Bool {
        var current = [SIMD4<Float>](repeating: .zero, count: width + 2)
        var next = [SIMD4<Float>](repeating: .zero, count: width + 2)
        let paletteVectors = palette.map {
            SIMD4<Float>(Float($0.red), Float($0.green), Float($0.blue), Float($0.alpha))
        }
        let includesAlpha = quantizer.includesAlpha
        let transparent = transparentIndex
        let w7: Float = 7.0 / 16.0
        let w3: Float = 3.0 / 16.0
        let w5: Float = 5.0 / 16.0
        let w1: Float = 1.0 / 16.0
        let upperBound = SIMD4<Float>(repeating: 255)
        return pixels.withUnsafeBufferPointer { source in
            guard let src = source.baseAddress,
                let dst = indices.baseAddress?.assumingMemoryBound(to: UInt8.self)
            else { return true }
            for y in 0..<height {
                if cancelled?() == true { return false }
                let leftToRight = (y & 1) == 0
                let rowBase = y * width
                let forward = leftToRight ? 1 : -1
                for step in 0..<width {
                    let x = leftToRight ? step : width - 1 - step
                    let pixel = rowBase + x
                    let base = pixel * 4
                    let original = SIMD4<Float>(
                        Float(src[base]), Float(src[base + 1]), Float(src[base + 2]), Float(src[base + 3]))
                    let wanted = pointwiseMin(pointwiseMax(original + current[x + 1], .zero), upperBound)
                    let chosen = index(
                        red: UInt8(wanted.x + 0.5), green: UInt8(wanted.y + 0.5),
                        blue: UInt8(wanted.z + 0.5), alpha: UInt8(wanted.w + 0.5))
                    dst[pixel] = UInt8(chosen)
                    guard chosen != transparent else { continue }
                    var error = (wanted - paletteVectors[chosen]) * Self.diffusion
                    if !includesAlpha { error.w = 0 }
                    current[x + 1 + forward] += error * w7
                    next[x + 1 - forward] += error * w3
                    next[x + 1] += error * w5
                    next[x + 1 + forward] += error * w1
                }
                swap(&current, &next)
                next.withUnsafeMutableBytes { raw in
                    if let ptr = raw.baseAddress { memset(ptr, 0, raw.count) }
                }
            }
            return true
        }
    }
}

/// Flat iterative KD-tree with embedded coordinates.
private struct PaletteSearch {
    private struct Node {
        let point: SIMD4<Float>
        let index: Int32
        let axis: Int32
        let left: Int32
        let right: Int32
    }
    private var nodes: [Node] = []
    private var root: Int32 = -1

    init(points: [SIMD4<Float>]) {
        nodes.reserveCapacity(points.count)
        root = build(points: points, indices: Array(points.indices))
    }

    private mutating func build(points: [SIMD4<Float>], indices: [Int]) -> Int32 {
        guard !indices.isEmpty else { return -1 }
        var minimum = SIMD4<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD4<Float>(repeating: -.greatestFiniteMagnitude)
        for index in indices {
            minimum = pointwiseMin(minimum, points[index])
            maximum = pointwiseMax(maximum, points[index])
        }
        let spans = maximum - minimum
        let axis = (0..<4).max { spans[$0] < spans[$1] } ?? 0
        let ordered = indices.sorted { points[$0][axis] < points[$1][axis] }
        let middle = ordered.count / 2
        let left = build(points: points, indices: Array(ordered[..<middle]))
        let right = build(points: points, indices: Array(ordered[(middle + 1)...]))
        let chosen = ordered[middle]
        nodes.append(
            Node(
                point: points[chosen], index: Int32(chosen), axis: Int32(axis), left: left, right: right))
        return Int32(nodes.count - 1)
    }

    func nearest(_ point: SIMD4<Float>) -> Int {
        guard root >= 0 else { return 0 }
        var best = 0
        var bestDistance = Float.greatestFiniteMagnitude
        // Max depth for 256 points is 9.
        withUnsafeTemporaryAllocation(of: (Int32, Float).self, capacity: 32) { stack in
            var top = 0
            stack[0] = (root, 0)
            top = 1
            nodes.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                while top > 0 {
                    top -= 1
                    let (branch, minDistSq) = stack[top]
                    if minDistSq > bestDistance { continue }
                    let node = base[Int(branch)]
                    let candidate = simd_distance_squared(point, node.point)
                    let idx = Int(node.index)
                    if candidate < bestDistance || (candidate == bestDistance && idx < best) {
                        best = idx
                        bestDistance = candidate
                    }
                    let delta = point[Int(node.axis)] - node.point[Int(node.axis)]
                    let near = delta < 0 ? node.left : node.right
                    let far = delta < 0 ? node.right : node.left
                    let deltaSq = delta * delta
                    if far >= 0, deltaSq <= bestDistance {
                        stack[top] = (far, deltaSq)
                        top += 1
                    }
                    if near >= 0 {
                        stack[top] = (near, 0)
                        top += 1
                    }
                }
            }
        }
        return best
    }
}
