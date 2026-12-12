import Dispatch
import Foundation

/// Bitmap to stacked, filled cubic-Bézier SVG paths.
public enum SVGTracer {
    public static let maximumColors = 8
    private static let simplification = 0.8
    private static let fitError = 0.6
    private static let cornerAngle = Double.pi / 3.2
    private static let minimumArea = 3.0

    public struct Layer: Sendable {
        public var color: PaletteColor
        public var contours: [[BezierSegment]]
    }

    /// One means a single dark layer.
    public static func trace(_ pixels: PixelBuffer, colors: Int) -> [Layer] {
        let labels = colors <= 1 ? monochromeLabels(pixels) : colorLabels(pixels, count: min(colors, maximumColors))
        let order = labels.palette.indices.sorted { labels.counts[$0] > labels.counts[$1] }
            .filter { labels.counts[$0] > 0 }
        guard !order.isEmpty else { return [] }
        var rankOf = [Int16](repeating: -1, count: labels.palette.count)
        for (position, label) in order.enumerated() { rankOf[label] = Int16(position) }
        let pixelCount = pixels.pixelCount
        var ranks = [Int16](repeating: -1, count: pixelCount)
        labels.map.withUnsafeBufferPointer { mapBuf in
            ranks.withUnsafeMutableBufferPointer { rankBuf in
                rankOf.withUnsafeBufferPointer { lookupBuf in
                    guard let m = mapBuf.baseAddress, let r = rankBuf.baseAddress, let l = lookupBuf.baseAddress else {
                        return
                    }
                    for pixel in 0..<pixelCount {
                        let label = Int(m[pixel])
                        if label >= 0 { r[pixel] = l[label] }
                    }
                }
            }
        }
        let width = pixels.width
        let height = pixels.height
        let layerCount = order.count
        var layers = [Layer](
            repeating: Layer(color: PaletteColor(red: 0, green: 0, blue: 0, alpha: 0), contours: []), count: layerCount)
        let palette = labels.palette
        let rankMap = ranks
        let buildLayer: @Sendable (Int) -> Layer = { position in
            let threshold = Int16(position)
            var mask = [UInt8](repeating: 0, count: pixelCount)
            rankMap.withUnsafeBufferPointer { rBuf in
                mask.withUnsafeMutableBufferPointer { mBuf in
                    guard let r = rBuf.baseAddress, let m = mBuf.baseAddress else { return }
                    for pixel in 0..<pixelCount where r[pixel] >= threshold {
                        m[pixel] = 1
                    }
                }
            }
            let contours = Contours.trace(mask, width: width, height: height)
                .filter { abs(Contours.signedArea($0)) >= minimumArea }
                .map { fit($0) }
            return Layer(color: palette[order[position]], contours: contours)
        }
        if layerCount == 1 {
            layers[0] = buildLayer(0)
        } else {
            layers.withUnsafeMutableBufferPointer { outBuf in
                let rawOut = UInt(bitPattern: outBuf.baseAddress)
                DispatchQueue.concurrentPerform(iterations: layerCount) { position in
                    guard let ptr = UnsafeMutablePointer<Layer>(bitPattern: rawOut) else { return }
                    ptr[position] = buildLayer(position)
                }
            }
        }
        return layers
    }

    public static func svg(_ layers: [Layer], width: Int, height: Int) -> String {
        var lines = [
            #"<?xml version="1.0" encoding="UTF-8"?>"#,
            #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(width)" height="\#(height)" viewBox="0 0 \#(width) \#(height)">"#,
        ]
        for layer in layers where !layer.contours.isEmpty {
            let color = String(format: "#%02x%02x%02x", layer.color.red, layer.color.green, layer.color.blue)
            let opacity = layer.color.alpha < 255 ? #" fill-opacity="\#(Double(layer.color.alpha) / 255)""# : ""
            lines.append(#"<path fill="\#(color)"\#(opacity) fill-rule="evenodd" d="\#(pathData(layer.contours))"/>"#)
        }
        lines.append("</svg>")
        return lines.joined(separator: "\n") + "\n"
    }

    static func pathData(_ contours: [[BezierSegment]]) -> String {
        var result = ""
        result.reserveCapacity(contours.count * 64)
        for segments in contours {
            guard let first = segments.first else { continue }
            result += "M"
            appendNumber(first.start.x, to: &result)
            result += " "
            appendNumber(first.start.y, to: &result)
            for segment in segments {
                result += "C"
                appendNumber(segment.control1.x, to: &result)
                result += " "
                appendNumber(segment.control1.y, to: &result)
                result += " "
                appendNumber(segment.control2.x, to: &result)
                result += " "
                appendNumber(segment.control2.y, to: &result)
                result += " "
                appendNumber(segment.end.x, to: &result)
                result += " "
                appendNumber(segment.end.y, to: &result)
            }
            result += "Z"
        }
        return result
    }

    private static func appendNumber(_ value: Double, to output: inout String) {
        guard value.isFinite else {
            output += "0"
            return
        }
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded(), let integer = Int(exactly: rounded) {
            output += String(integer)
            return
        }
        output += String(rounded)
    }

    struct Labels {
        var map: [Int16]
        var palette: [PaletteColor]
        var counts: [Int]
    }

    private static func monochromeLabels(_ pixels: PixelBuffer) -> Labels {
        let pixelCount = pixels.pixelCount
        var luma = [UInt8](repeating: 0, count: pixelCount)
        var histogram = [Int](repeating: 0, count: 256)
        let cutoff = PaletteColor.opacityCutoff
        pixels.rgba.withUnsafeBufferPointer { srcBuf in
            luma.withUnsafeMutableBufferPointer { lumaBuf in
                guard let src = srcBuf.baseAddress, let dst = lumaBuf.baseAddress else { return }
                for pixel in 0..<pixelCount {
                    let base = pixel * 4
                    let value = (299 * Int(src[base]) + 587 * Int(src[base + 1]) + 114 * Int(src[base + 2])) / 1000
                    dst[pixel] = UInt8(value)
                    if src[base + 3] >= cutoff { histogram[value] += 1 }
                }
            }
        }
        let threshold = otsuThreshold(histogram)
        var map = [Int16](repeating: -1, count: pixelCount)
        var count = 0
        pixels.rgba.withUnsafeBufferPointer { srcBuf in
            luma.withUnsafeBufferPointer { lumaBuf in
                map.withUnsafeMutableBufferPointer { mapBuf in
                    guard let src = srcBuf.baseAddress, let lum = lumaBuf.baseAddress, let out = mapBuf.baseAddress
                    else { return }
                    for pixel in 0..<pixelCount where src[pixel * 4 + 3] >= cutoff && Int(lum[pixel]) < threshold {
                        out[pixel] = 0
                        count += 1
                    }
                }
            }
        }
        return Labels(map: map, palette: [PaletteColor(red: 0, green: 0, blue: 0, alpha: 255)], counts: [count])
    }

    private static func otsuThreshold(_ histogram: [Int]) -> Int {
        var total = 0.0
        var sum = 0.0
        for value in 0..<256 {
            let count = Double(histogram[value])
            total += count
            sum += Double(value) * count
        }
        var backgroundWeight = 0.0
        var backgroundSum = 0.0
        var best = (threshold: 128, variance: -1.0)
        for value in 0..<256 {
            let count = Double(histogram[value])
            backgroundWeight += count
            let foregroundWeight = total - backgroundWeight
            guard backgroundWeight > 0, foregroundWeight > 0 else { continue }
            backgroundSum += Double(value) * count
            let meanBackground = backgroundSum / backgroundWeight
            let meanForeground = (sum - backgroundSum) / foregroundWeight
            let diff = meanBackground - meanForeground
            let variance = backgroundWeight * foregroundWeight * diff * diff
            if variance > best.variance { best = (value + 1, variance) }
        }
        return best.threshold
    }

    private static func colorLabels(_ pixels: PixelBuffer, count: Int) -> Labels {
        let quantizer = ColorQuantizer(includesAlpha: false)
        let cutoff = PaletteColor.opacityCutoff
        let transparent = { (pixel: Int) in pixels.rgba[pixel * 4 + 3] < cutoff }
        let palette =
            ColorQuantizer.exactPalette(of: pixels.rgba, limit: count, includesAlpha: false, skip: transparent)
            ?? quantizer.palette(
                from: ColorQuantizer.samples(of: pixels.rgba, includesAlpha: false, skip: transparent), count: count)
        var mapper = PaletteMapper(palette: palette, includesAlpha: false, dithering: .none)
        let pixelCount = pixels.pixelCount
        var map = [Int16](repeating: -1, count: pixelCount)
        var counts = [Int](repeating: 0, count: palette.count)
        pixels.rgba.withUnsafeBufferPointer { srcBuf in
            map.withUnsafeMutableBufferPointer { mapBuf in
                guard let src = srcBuf.baseAddress, let out = mapBuf.baseAddress else { return }
                for pixel in 0..<pixelCount {
                    let base = pixel * 4
                    guard src[base + 3] >= cutoff else { continue }
                    let index = mapper.index(red: src[base], green: src[base + 1], blue: src[base + 2], alpha: 255)
                    out[pixel] = Int16(index)
                    counts[index] += 1
                }
            }
        }
        return Labels(map: map, palette: palette, counts: counts)
    }

    /// Splits at Douglas–Peucker corners, then fits.
    static func fit(_ loop: [Point]) -> [BezierSegment] {
        let kept = Simplifier.closedLoop(loop, epsilon: simplification)
        let corners = kept.filter { index in
            let previous = loop[(index - 2 + loop.count) % loop.count]
            let next = loop[(index + 2) % loop.count]
            return turningAngle(previous, loop[index], next) > cornerAngle
        }
        let anchors = corners.isEmpty ? [kept.first ?? 0] : corners
        var segments: [BezierSegment] = []
        var run: [Point] = []
        for (position, start) in anchors.enumerated() {
            let end = anchors[(position + 1) % anchors.count]
            run.removeAll(keepingCapacity: true)
            var index = start
            repeat {
                run.append(loop[index])
                index = (index + 1) % loop.count
            } while index != end
            run.append(loop[end])
            let smoothJoin = corners.isEmpty
            let reach = min(3, run.count - 1)
            let startTangent = smoothJoin ? centerTangent(loop, at: start) : (run[reach] - run[0]).normalized
            let endTangent =
                smoothJoin
                ? -centerTangent(loop, at: end) : (run[run.count - 1 - reach] - run[run.count - 1]).normalized
            CurveFitter.fit(run, startTangent: startTangent, endTangent: endTangent, error: fitError, into: &segments)
        }
        return segments
    }

    private static func turningAngle(_ a: Point, _ b: Point, _ c: Point) -> Double {
        let first = (b - a).normalized
        let second = (c - b).normalized
        return acos(min(max(first.dot(second), -1), 1))
    }

    private static func centerTangent(_ loop: [Point], at index: Int) -> Point {
        (loop[(index + 2) % loop.count] - loop[(index - 2 + loop.count) % loop.count]).normalized
    }
}
