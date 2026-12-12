import Dispatch
import Foundation
import simd

public struct PaletteColor: Hashable, Sendable {
    /// Lower alpha counts as transparent.
    public static let opacityCutoff: UInt8 = 128

    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    public var alpha: UInt8
}

/// Wu seeds the palette; k-means refines it.
struct ColorQuantizer {
    struct Sample {
        var color: PaletteColor
        var weight: Double
    }

    /// Alpha weight in premultiplied Oklab distances.
    private static let alphaScale: Float = 1.2
    /// Luma-heavy distances favor lightness steps.
    private static let lightnessScale: Float = 6
    private static let kMeansIterations = 10
    private static let convergence: Float = 1e-10
    private static let cancellationCheckMask = 4_095

    let includesAlpha: Bool

    static func samples(
        of buffers: [PixelBuffer], includesAlpha: Bool, skipTransparent: Bool = false,
        cancelled: (() -> Bool)? = nil
    ) -> [Sample] {
        collectSamples(
            slices: buffers.map(\.rgba), includesAlpha: includesAlpha,
            skipTransparent: skipTransparent, skip: nil, cancelled: cancelled)
    }

    static func samples(
        of pixels: [UInt8], includesAlpha: Bool, skip: ((Int) -> Bool)? = nil,
        cancelled: (() -> Bool)? = nil
    ) -> [Sample] {
        collectSamples(
            slices: [pixels], includesAlpha: includesAlpha,
            skipTransparent: false, skip: skip, cancelled: cancelled)
    }

    private static func collectSamples(
        slices: [[UInt8]], includesAlpha: Bool, skipTransparent: Bool,
        skip: ((Int) -> Bool)?, cancelled: (() -> Bool)?
    ) -> [Sample] {
        let cutoff = PaletteColor.opacityCutoff
        for shift in [2, 3] {
            let bits = 8 - shift
            let alphaBits = includesAlpha ? 4 : 0
            let bucketCount = 1 << (3 * bits + alphaBits)
            var counts = [UInt32](repeating: 0, count: bucketCount)
            var active: [Int32] = []
            active.reserveCapacity(min(bucketCount, 65_536))
            var overflowed = false
            for slice in slices {
                let pixelCount = slice.count / 4
                let aborted = slice.withUnsafeBufferPointer { ptr -> Bool in
                    guard let base = ptr.baseAddress else { return false }
                    for pixel in 0..<pixelCount {
                        if pixel & Self.cancellationCheckMask == 0, cancelled?() == true { return true }
                        let offset = pixel * 4
                        if skipTransparent, base[offset + 3] < cutoff { continue }
                        if let skip, skip(pixel) { continue }
                        var key =
                            Int(base[offset] >> shift) << (2 * bits)
                            | Int(base[offset + 1] >> shift) << bits
                            | Int(base[offset + 2] >> shift)
                        if alphaBits > 0 { key = key << alphaBits | Int(base[offset + 3] >> 4) }
                        if counts[key] == 0 {
                            if shift == 2, active.count >= 65_536 {
                                overflowed = true
                                return false
                            }
                            active.append(Int32(key))
                        }
                        counts[key] &+= 1
                    }
                    return false
                }
                if aborted { return [] }
                if overflowed { break }
            }
            if overflowed { continue }
            active.sort()
            var samples: [Sample] = []
            samples.reserveCapacity(active.count)
            for (index, rawKey) in active.enumerated() {
                if index & Self.cancellationCheckMask == 0, cancelled?() == true { return [] }
                let key = Int(rawKey)
                samples.append(
                    Sample(color: binCenter(key, shift: shift, alphaBits: alphaBits), weight: Double(counts[key])))
            }
            return samples
        }
        return []
    }

    @inline(__always)
    private static func binCenter(_ key: Int, shift: Int, alphaBits: Int) -> PaletteColor {
        let bits = 8 - shift
        let mask = (1 << bits) - 1
        let rgbKey = key >> alphaBits
        let half = (1 << shift) / 2
        let channel = { (value: Int) in UInt8(min(255, value << shift + half)) }
        let alpha: UInt8
        if alphaBits > 0 {
            let level = key & 0xF
            alpha = level == 0xF ? 255 : level == 0 ? 0 : UInt8(level << 4 + 8)
        } else {
            alpha = 255
        }
        return PaletteColor(
            red: channel(rgbKey >> (2 * bits) & mask), green: channel(rgbKey >> bits & mask),
            blue: channel(rgbKey & mask), alpha: alpha
        )
    }

    @inline(__always)
    func point(_ color: PaletteColor) -> SIMD4<Float> {
        let lab = Oklab(red: color.red, green: color.green, blue: color.blue)
        let l = lab.l * Self.lightnessScale
        guard includesAlpha else { return SIMD4(l, lab.a, lab.b, 0) }
        let alpha = Float(color.alpha) / 255
        return SIMD4(l * alpha, lab.a * alpha, lab.b * alpha, alpha * Self.alphaScale)
    }

    func color(of point: SIMD4<Float>) -> PaletteColor {
        guard includesAlpha else {
            let (r, g, b) = Oklab(l: point.x / Self.lightnessScale, a: point.y, b: point.z).srgb
            return PaletteColor(red: r, green: g, blue: b, alpha: 255)
        }
        let alpha = min(max(point.w / Self.alphaScale, 0), 1)
        guard alpha > 0.001 else { return PaletteColor(red: 0, green: 0, blue: 0, alpha: 0) }
        let (r, g, b) = Oklab(l: point.x / alpha / Self.lightnessScale, a: point.y / alpha, b: point.z / alpha).srgb
        return PaletteColor(red: r, green: g, blue: b, alpha: UInt8((alpha * 255).rounded()))
    }

    static func exactPalette(
        of buffers: [PixelBuffer], limit: Int, includesAlpha: Bool, skipTransparent: Bool = false,
        cancelled: (() -> Bool)? = nil
    ) -> [PaletteColor]? {
        collectExactPalette(
            slices: buffers.map(\.rgba), limit: limit, includesAlpha: includesAlpha,
            skipTransparent: skipTransparent, skip: nil, cancelled: cancelled)
    }

    /// Every distinct color, when they fit.
    static func exactPalette(
        of pixels: [UInt8],
        limit: Int,
        includesAlpha: Bool,
        skip: ((Int) -> Bool)? = nil,
        cancelled: (() -> Bool)? = nil
    ) -> [PaletteColor]? {
        collectExactPalette(
            slices: [pixels], limit: limit, includesAlpha: includesAlpha,
            skipTransparent: false, skip: skip, cancelled: cancelled)
    }

    private static func collectExactPalette(
        slices: [[UInt8]], limit: Int, includesAlpha: Bool, skipTransparent: Bool,
        skip: ((Int) -> Bool)?, cancelled: (() -> Bool)?
    ) -> [PaletteColor]? {
        guard limit > 0 else { return nil }
        var tableSize = 512
        while tableSize < limit * 2 { tableSize <<= 1 }
        let mask = tableSize - 1
        var keys = [UInt32](repeating: 0, count: tableSize)
        var used = [UInt8](repeating: 0, count: tableSize)
        var distinct: [UInt32] = []
        distinct.reserveCapacity(min(limit, 256))
        var hasLast = false
        var lastKey: UInt32 = 0
        let cutoff = PaletteColor.opacityCutoff

        for slice in slices {
            let pixelCount = slice.count / 4
            let completed = slice.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return true }
                for pixel in 0..<pixelCount {
                    if pixel & Self.cancellationCheckMask == 0, cancelled?() == true { return false }
                    let offset = pixel * 4
                    let a = base[offset + 3]
                    if skipTransparent, a < cutoff { continue }
                    if let skip, skip(pixel) { continue }
                    let alpha: UInt32 = includesAlpha ? UInt32(a) : 255
                    let key =
                        UInt32(base[offset]) | (UInt32(base[offset + 1]) << 8)
                        | (UInt32(base[offset + 2]) << 16) | (alpha << 24)
                    if hasLast, key == lastKey { continue }
                    hasLast = true
                    lastKey = key
                    var slot = Int((key &* 2_654_435_761) >> 20) & mask
                    while used[slot] != 0 {
                        if keys[slot] == key { break }
                        slot = (slot + 1) & mask
                    }
                    if used[slot] == 0 {
                        if distinct.count >= limit { return false }
                        used[slot] = 1
                        keys[slot] = key
                        distinct.append(key)
                    }
                }
                return true
            }
            guard completed else { return nil }
        }
        return distinct.map { key in
            PaletteColor(
                red: UInt8(key & 0xFF), green: UInt8((key >> 8) & 0xFF),
                blue: UInt8((key >> 16) & 0xFF), alpha: UInt8(key >> 24))
        }.sorted { ($0.alpha, $0.red, $0.green, $0.blue) < ($1.alpha, $1.red, $1.green, $1.blue) }
    }

    func palette(from samples: [Sample], count: Int, cancelled: (() -> Bool)? = nil) -> [PaletteColor] {
        guard !samples.isEmpty, count > 0 else { return [] }
        if samples.count <= count { return samples.map(\.color) }
        let points = samples.map { point($0.color) }
        let weights = samples.map(\.weight)
        var centers = WuSplitter(points: points, weights: weights).centers(count: count)
        if cancelled?() == true { return [] }
        centers = refine(centers, points: points, weights: weights, cancelled: cancelled)
        return Array(Set(centers.map(color(of:)))).sorted {
            ($0.alpha, $0.red, $0.green, $0.blue) < ($1.alpha, $1.red, $1.green, $1.blue)
        }
    }

    /// One Lloyd step on full-resolution pixels.
    func refined<Indices: ContiguousBytes & Collection>(
        _ palette: [PaletteColor], pixels: [UInt8], indices: Indices, cancelled: (() -> Bool)? = nil
    ) -> [PaletteColor] where Indices.Element == UInt8 {
        let paletteCount = palette.count
        guard paletteCount > 0 else { return palette }
        let pixelCount = indices.count
        let stripes = pixelCount >= 32_768 ? min(8, max(1, ProcessInfo.processInfo.activeProcessorCount)) : 1
        var stripeSums = [[SIMD4<Double>]](
            repeating: [SIMD4<Double>](repeating: .zero, count: paletteCount), count: stripes)
        var stripeCounts = [[Double]](repeating: [Double](repeating: 0, count: paletteCount), count: stripes)
        var aborted = false
        let includesAlpha = self.includesAlpha

        pixels.withUnsafeBufferPointer { pixelBuffer in
            indices.withUnsafeBytes { indexRaw in
                guard let pixelBase = pixelBuffer.baseAddress,
                    let indexBase = indexRaw.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return }
                let rawPixels = UInt(bitPattern: pixelBase)
                let rawIndices = UInt(bitPattern: indexBase)
                if stripes == 1 {
                    aborted = !Self.accumulateStripe(
                        start: 0, end: pixelCount, pixels: pixelBase, indices: indexBase,
                        includesAlpha: includesAlpha, sums: &stripeSums[0], counts: &stripeCounts[0],
                        cancelled: cancelled)
                } else {
                    if cancelled?() == true {
                        aborted = true
                        return
                    }
                    stripeSums.withUnsafeMutableBufferPointer { sumsBuf in
                        stripeCounts.withUnsafeMutableBufferPointer { countsBuf in
                            let rawSums = UInt(bitPattern: sumsBuf.baseAddress)
                            let rawCounts = UInt(bitPattern: countsBuf.baseAddress)
                            let chunk = (pixelCount + stripes - 1) / stripes
                            DispatchQueue.concurrentPerform(iterations: stripes) { stripe in
                                let start = stripe * chunk
                                let end = min(pixelCount, start + chunk)
                                guard start < end,
                                    let pPtr = UnsafePointer<UInt8>(bitPattern: rawPixels),
                                    let iPtr = UnsafePointer<UInt8>(bitPattern: rawIndices),
                                    let sPtr = UnsafeMutablePointer<[SIMD4<Double>]>(bitPattern: rawSums),
                                    let cPtr = UnsafeMutablePointer<[Double]>(bitPattern: rawCounts)
                                else { return }
                                _ = Self.accumulateStripe(
                                    start: start, end: end, pixels: pPtr, indices: iPtr,
                                    includesAlpha: includesAlpha, sums: &sPtr[stripe], counts: &cPtr[stripe],
                                    cancelled: nil)
                            }
                        }
                    }
                    if cancelled?() == true { aborted = true }
                }
            }
        }
        guard !aborted else { return palette }
        var totalSums = stripeSums[0]
        var totalCounts = stripeCounts[0]
        for stripe in 1..<stripes {
            for index in 0..<paletteCount {
                totalSums[index] += stripeSums[stripe][index]
                totalCounts[index] += stripeCounts[stripe][index]
            }
        }
        return palette.indices.map { index in
            totalCounts[index] > 0 ? color(of: SIMD4<Float>(totalSums[index] / totalCounts[index])) : palette[index]
        }
    }

    private static func accumulateStripe(
        start: Int, end: Int, pixels: UnsafePointer<UInt8>, indices: UnsafePointer<UInt8>,
        includesAlpha: Bool, sums: inout [SIMD4<Double>], counts: inout [Double],
        cancelled: (() -> Bool)?
    ) -> Bool {
        let quantizer = ColorQuantizer(includesAlpha: includesAlpha)
        for pixel in start..<end {
            if pixel & Self.cancellationCheckMask == 0, cancelled?() == true { return false }
            let base = pixel * 4
            let slot = Int(indices[pixel])
            let color = PaletteColor(
                red: pixels[base], green: pixels[base + 1], blue: pixels[base + 2], alpha: pixels[base + 3])
            sums[slot] += SIMD4<Double>(quantizer.point(color))
            counts[slot] += 1
        }
        return true
    }

    /// Exact Hamerly k-means with SoA SIMD4 scan.
    private func refine(
        _ initial: [SIMD4<Float>], points: [SIMD4<Float>], weights: [Double], cancelled: (() -> Bool)?
    ) -> [SIMD4<Float>] {
        let k = initial.count
        let n = points.count
        guard k > 1, n > 0 else { return initial }
        var centers = initial
        let padded = (k + 3) & ~3
        var cx = [Float](repeating: Float.greatestFiniteMagnitude, count: padded)
        var cy = [Float](repeating: Float.greatestFiniteMagnitude, count: padded)
        var cz = [Float](repeating: Float.greatestFiniteMagnitude, count: padded)
        var cw = [Float](repeating: Float.greatestFiniteMagnitude, count: padded)
        var halfNearest = [Float](repeating: 0, count: k)
        var assignments = [Int](repeating: 0, count: n)
        var upper = [Float](repeating: .greatestFiniteMagnitude, count: n)
        var lower = [Float](repeating: 0, count: n)

        func packCenters() {
            for index in 0..<k {
                cx[index] = centers[index].x
                cy[index] = centers[index].y
                cz[index] = centers[index].z
                cw[index] = centers[index].w
            }
            for index in k..<padded {
                cx[index] = 1e18
                cy[index] = 1e18
                cz[index] = 1e18
                cw[index] = 1e18
            }
        }

        func updateHalfNearest() {
            for i in 0..<k {
                let ci = centers[i]
                var minDistSq = Float.greatestFiniteMagnitude
                for j in 0..<k where j != i {
                    let d = simd_distance_squared(ci, centers[j])
                    if d < minDistSq { minDistSq = d }
                }
                halfNearest[i] = 0.5 * minDistSq.squareRoot()
            }
        }

        let stripes = n >= 4_096 ? min(8, max(1, ProcessInfo.processInfo.activeProcessorCount)) : 1
        var stripeSums = [[SIMD4<Double>]](repeating: [SIMD4<Double>](repeating: .zero, count: k), count: stripes)
        var stripeTotals = [[Double]](repeating: [Double](repeating: 0, count: k), count: stripes)
        var shifts = [Float](repeating: 0, count: k)

        for iteration in 0..<Self.kMeansIterations {
            if cancelled?() == true { return centers }
            packCenters()
            updateHalfNearest()
            let checkHalf = iteration > 0
            let chunk = (n + stripes - 1) / stripes
            points.withUnsafeBufferPointer { pts in
                weights.withUnsafeBufferPointer { wts in
                    centers.withUnsafeBufferPointer { cnts in
                        halfNearest.withUnsafeBufferPointer { halfBuf in
                            cx.withUnsafeBufferPointer { cxp in
                                cy.withUnsafeBufferPointer { cyp in
                                    cz.withUnsafeBufferPointer { czp in
                                        cw.withUnsafeBufferPointer { cwp in
                                            assignments.withUnsafeMutableBufferPointer { aBuf in
                                                upper.withUnsafeMutableBufferPointer { uBuf in
                                                    lower.withUnsafeMutableBufferPointer { lBuf in
                                                        stripeSums.withUnsafeMutableBufferPointer { ssBuf in
                                                            stripeTotals.withUnsafeMutableBufferPointer { stBuf in
                                                                guard let pBase = pts.baseAddress,
                                                                    let wBase = wts.baseAddress,
                                                                    let cBase = cnts.baseAddress,
                                                                    let hBase = halfBuf.baseAddress,
                                                                    let xBase = cxp.baseAddress,
                                                                    let yBase = cyp.baseAddress,
                                                                    let zBase = czp.baseAddress,
                                                                    let wCBase = cwp.baseAddress,
                                                                    let aBase = aBuf.baseAddress,
                                                                    let uBase = uBuf.baseAddress,
                                                                    let lBase = lBuf.baseAddress,
                                                                    let ssBase = ssBuf.baseAddress,
                                                                    let stBase = stBuf.baseAddress
                                                                else { return }
                                                                let rP = UInt(bitPattern: pBase)
                                                                let rW = UInt(bitPattern: wBase)
                                                                let rC = UInt(bitPattern: cBase)
                                                                let rH = UInt(bitPattern: hBase)
                                                                let rX = UInt(bitPattern: xBase)
                                                                let rY = UInt(bitPattern: yBase)
                                                                let rZ = UInt(bitPattern: zBase)
                                                                let rWC = UInt(bitPattern: wCBase)
                                                                let rA = UInt(bitPattern: aBase)
                                                                let rU = UInt(bitPattern: uBase)
                                                                let rL = UInt(bitPattern: lBase)
                                                                let rSS = UInt(bitPattern: ssBase)
                                                                let rST = UInt(bitPattern: stBase)
                                                                DispatchQueue.concurrentPerform(iterations: stripes) {
                                                                    stripe in
                                                                    let start = stripe * chunk
                                                                    let end = min(n, start + chunk)
                                                                    guard start < end,
                                                                        let pPtr = UnsafePointer<SIMD4<Float>>(
                                                                            bitPattern: rP),
                                                                        let wPtr = UnsafePointer<Double>(
                                                                            bitPattern: rW),
                                                                        let cPtr = UnsafePointer<SIMD4<Float>>(
                                                                            bitPattern: rC),
                                                                        let hPtr = UnsafePointer<Float>(bitPattern: rH),
                                                                        let xPtr = UnsafePointer<Float>(bitPattern: rX),
                                                                        let yPtr = UnsafePointer<Float>(bitPattern: rY),
                                                                        let zPtr = UnsafePointer<Float>(bitPattern: rZ),
                                                                        let wcPtr = UnsafePointer<Float>(
                                                                            bitPattern: rWC),
                                                                        let aPtr = UnsafeMutablePointer<Int>(
                                                                            bitPattern: rA),
                                                                        let uPtr = UnsafeMutablePointer<Float>(
                                                                            bitPattern: rU),
                                                                        let lPtr = UnsafeMutablePointer<Float>(
                                                                            bitPattern: rL),
                                                                        let ssPtr = UnsafeMutablePointer<
                                                                            [SIMD4<Double>]
                                                                        >(bitPattern: rSS),
                                                                        let stPtr = UnsafeMutablePointer<[Double]>(
                                                                            bitPattern: rST)
                                                                    else { return }
                                                                    for idx in 0..<k {
                                                                        ssPtr[stripe][idx] = .zero
                                                                        stPtr[stripe][idx] = 0
                                                                    }
                                                                    for i in start..<end {
                                                                        let p = pPtr[i]
                                                                        var assigned = aPtr[i]
                                                                        if checkHalf {
                                                                            let bound = max(hPtr[assigned], lPtr[i])
                                                                            if uPtr[i] <= bound {
                                                                                let weight = wPtr[i]
                                                                                ssPtr[stripe][assigned] +=
                                                                                    SIMD4<Double>(p) * weight
                                                                                stPtr[stripe][assigned] += weight
                                                                                continue
                                                                            }
                                                                            let exact = simd_distance_squared(
                                                                                p, cPtr[assigned]
                                                                            ).squareRoot()
                                                                            uPtr[i] = exact
                                                                            if exact <= bound {
                                                                                let weight = wPtr[i]
                                                                                ssPtr[stripe][assigned] +=
                                                                                    SIMD4<Double>(p) * weight
                                                                                stPtr[stripe][assigned] += weight
                                                                                continue
                                                                            }
                                                                        }
                                                                        let px = SIMD4<Float>(repeating: p.x)
                                                                        let py = SIMD4<Float>(repeating: p.y)
                                                                        let pz = SIMD4<Float>(repeating: p.z)
                                                                        let pw = SIMD4<Float>(repeating: p.w)
                                                                        var bestIdx = 0
                                                                        var bestSq = Float.greatestFiniteMagnitude
                                                                        var secondSq = Float.greatestFiniteMagnitude
                                                                        var j = 0
                                                                        while j < padded {
                                                                            let dx =
                                                                                SIMD4<Float>(
                                                                                    xPtr[j], xPtr[j + 1], xPtr[j + 2],
                                                                                    xPtr[j + 3]) - px
                                                                            let dy =
                                                                                SIMD4<Float>(
                                                                                    yPtr[j], yPtr[j + 1], yPtr[j + 2],
                                                                                    yPtr[j + 3]) - py
                                                                            let dz =
                                                                                SIMD4<Float>(
                                                                                    zPtr[j], zPtr[j + 1], zPtr[j + 2],
                                                                                    zPtr[j + 3]) - pz
                                                                            let dw =
                                                                                SIMD4<Float>(
                                                                                    wcPtr[j], wcPtr[j + 1],
                                                                                    wcPtr[j + 2], wcPtr[j + 3]) - pw
                                                                            let dSq =
                                                                                dx * dx + dy * dy + dz * dz + dw * dw
                                                                            if dSq.min() < secondSq {
                                                                                let limit = min(4, k - j)
                                                                                for lane in 0..<limit {
                                                                                    let d = dSq[lane]
                                                                                    if d < bestSq {
                                                                                        secondSq = bestSq
                                                                                        bestSq = d
                                                                                        bestIdx = j + lane
                                                                                    } else if d < secondSq {
                                                                                        secondSq = d
                                                                                    }
                                                                                }
                                                                            }
                                                                            j += 4
                                                                        }
                                                                        assigned = bestIdx
                                                                        aPtr[i] = assigned
                                                                        uPtr[i] = bestSq.squareRoot()
                                                                        lPtr[i] = secondSq.squareRoot()
                                                                        let weight = wPtr[i]
                                                                        ssPtr[stripe][assigned] +=
                                                                            SIMD4<Double>(p) * weight
                                                                        stPtr[stripe][assigned] += weight
                                                                    }
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if cancelled?() == true { return centers }
            var moved = false
            var maxShift: Float = 0
            var secondMaxShift: Float = 0
            var maxShiftIndex = 0
            for index in 0..<k {
                var sum = SIMD4<Double>.zero
                var total = 0.0
                for stripe in 0..<stripes {
                    sum += stripeSums[stripe][index]
                    total += stripeTotals[stripe][index]
                }
                if total > 0 {
                    let updated = SIMD4<Float>(sum / total)
                    let deltaSq = simd_distance_squared(updated, centers[index])
                    if deltaSq > Self.convergence { moved = true }
                    let shift = deltaSq.squareRoot()
                    shifts[index] = shift
                    if shift > maxShift {
                        secondMaxShift = maxShift
                        maxShift = shift
                        maxShiftIndex = index
                    } else if shift > secondMaxShift {
                        secondMaxShift = shift
                    }
                    centers[index] = updated
                } else {
                    shifts[index] = 0
                }
            }
            if !moved { break }
            for i in 0..<n {
                let assigned = assignments[i]
                upper[i] += shifts[assigned]
                let shrink = assigned == maxShiftIndex ? secondMaxShift : maxShift
                lower[i] = max(0, lower[i] - shrink)
            }
        }
        return centers
    }

    static func nearest(_ point: SIMD4<Float>, in centers: [SIMD4<Float>]) -> Int {
        var best = 0
        var bestDistance = Float.greatestFiniteMagnitude
        for (index, center) in centers.enumerated() {
            let distance = simd_distance_squared(center, point)
            if distance < bestDistance {
                bestDistance = distance
                best = index
            }
        }
        return best
    }
}

/// Xiaolin Wu's variance-minimizing box split.
private struct WuSplitter {
    private static let side = 33
    private struct Box {
        var lower: SIMD3<Int>
        var upper: SIMD3<Int>
    }

    private var weight: [Double]
    private var moments: [SIMD4<Double>]
    private var squares: [Double]
    private let minimum: SIMD3<Float>
    private let range: SIMD3<Float>

    init(points: [SIMD4<Float>], weights: [Double]) {
        let count = Self.side * Self.side * Self.side
        weight = [Double](repeating: 0, count: count)
        moments = [SIMD4<Double>](repeating: .zero, count: count)
        squares = [Double](repeating: 0, count: count)
        var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var high = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for point in points {
            let xyz = SIMD3(point.x, point.y, point.z)
            low = pointwiseMin(low, xyz)
            high = pointwiseMax(high, xyz)
        }
        minimum = low
        range = pointwiseMax(high - low, SIMD3(repeating: 1e-6))
        for (point, pointWeight) in zip(points, weights) {
            let coordinates = SIMD4<Double>(point)
            let index = Self.index(bin(point))
            weight[index] += pointWeight
            moments[index] += coordinates * pointWeight
            squares[index] += (coordinates * coordinates).sum() * pointWeight
        }
        accumulate()
    }

    @inline(__always)
    private func bin(_ point: SIMD4<Float>) -> SIMD3<Int> {
        let normalized = (SIMD3(point.x, point.y, point.z) - minimum) / range
        let scaled = SIMD3<Int>((normalized * 31.999).rounded(.down)) &+ 1
        return pointwiseMin(pointwiseMax(scaled, SIMD3(repeating: 1)), SIMD3(repeating: 32))
    }

    @inline(__always)
    private static func index(_ x: Int, _ y: Int, _ z: Int) -> Int {
        (x * side + y) * side + z
    }

    @inline(__always)
    private static func index(_ position: SIMD3<Int>) -> Int {
        (position.x * side + position.y) * side + position.z
    }

    /// Three separable 1D prefix sums, zero allocations.
    private mutating func accumulate() {
        let s = Self.side
        for x in 1..<s {
            let xBase = x * s * s
            for y in 1..<s {
                let row = xBase + y * s
                for z in 1..<s {
                    weight[row + z] += weight[row + z - 1]
                    moments[row + z] += moments[row + z - 1]
                    squares[row + z] += squares[row + z - 1]
                }
            }
        }
        for x in 1..<s {
            let xBase = x * s * s
            for y in 1..<s {
                let row = xBase + y * s
                let prev = row - s
                for z in 1..<s {
                    weight[row + z] += weight[prev + z]
                    moments[row + z] += moments[prev + z]
                    squares[row + z] += squares[prev + z]
                }
            }
        }
        let plane = s * s
        for x in 1..<s {
            let xBase = x * plane
            let prevX = xBase - plane
            for y in 1..<s {
                let row = xBase + y * s
                let prevRow = prevX + y * s
                for z in 1..<s {
                    weight[row + z] += weight[prevRow + z]
                    moments[row + z] += moments[prevRow + z]
                    squares[row + z] += squares[prevRow + z]
                }
            }
        }
    }

    @inline(__always)
    private func volume(_ box: Box, _ table: [Double]) -> Double {
        let l = box.lower
        let u = box.upper
        let s = Self.side
        let ux = u.x * s * s
        let lx = l.x * s * s
        let uy = u.y * s
        let ly = l.y * s
        return table[ux + uy + u.z] - table[ux + uy + l.z] - table[ux + ly + u.z] + table[ux + ly + l.z]
            - table[lx + uy + u.z] + table[lx + uy + l.z] + table[lx + ly + u.z] - table[lx + ly + l.z]
    }

    @inline(__always)
    private func volume(_ box: Box, _ table: [SIMD4<Double>]) -> SIMD4<Double> {
        let l = box.lower
        let u = box.upper
        let s = Self.side
        let ux = u.x * s * s
        let lx = l.x * s * s
        let uy = u.y * s
        let ly = l.y * s
        return table[ux + uy + u.z] - table[ux + uy + l.z] - table[ux + ly + u.z] + table[ux + ly + l.z]
            - table[lx + uy + u.z] + table[lx + uy + l.z] + table[lx + ly + u.z] - table[lx + ly + l.z]
    }

    private func variance(_ box: Box) -> Double {
        let boxWeight = volume(box, weight)
        guard boxWeight > 0 else { return 0 }
        let moment = volume(box, moments)
        return volume(box, squares) - (moment * moment).sum() / boxWeight
    }

    private func split(_ box: Box) -> (Box, Box)? {
        let totalWeight = volume(box, weight)
        let totalMoment = volume(box, moments)
        var best: (score: Double, axis: Int, cut: Int)?
        for axis in 0..<3 {
            for cut in (box.lower[axis] + 1)..<box.upper[axis] {
                var lowerHalf = box
                lowerHalf.upper[axis] = cut
                let lowerWeight = volume(lowerHalf, weight)
                let upperWeight = totalWeight - lowerWeight
                guard lowerWeight > 0, upperWeight > 0 else { continue }
                let lowerMoment = volume(lowerHalf, moments)
                let upperMoment = totalMoment - lowerMoment
                let score =
                    (lowerMoment * lowerMoment).sum() / lowerWeight
                    + (upperMoment * upperMoment).sum() / upperWeight
                if score > best?.score ?? -1 { best = (score, axis, cut) }
            }
        }
        guard let best else { return nil }
        var first = box
        var second = box
        first.upper[best.axis] = best.cut
        second.lower[best.axis] = best.cut
        return (first, second)
    }

    func centers(count: Int) -> [SIMD4<Float>] {
        var boxes = [Box(lower: SIMD3(repeating: 0), upper: SIMD3(repeating: 32))]
        var variances = [variance(boxes[0])]
        while boxes.count < count {
            guard let target = variances.indices.max(by: { variances[$0] < variances[$1] }), variances[target] > 0
            else { break }
            guard let (first, second) = split(boxes[target]) else {
                variances[target] = 0
                continue
            }
            boxes[target] = first
            variances[target] = variance(first)
            boxes.append(second)
            variances.append(variance(second))
        }
        return boxes.compactMap { box -> SIMD4<Float>? in
            let boxWeight = volume(box, weight)
            guard boxWeight > 0 else { return nil }
            return SIMD4<Float>(volume(box, moments) / boxWeight)
        }
    }
}
