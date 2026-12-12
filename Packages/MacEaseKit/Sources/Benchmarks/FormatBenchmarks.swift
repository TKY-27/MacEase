import CoreGraphics
import Formats
import Foundation

func benchmarkFormats() throws {
    let rgbaLarge = makeTestImage(width: 2_048, height: 1_536, opaque: true)
    let rgbaAlpha = makeTestImage(width: 1_024, height: 768, opaque: false)
    let rgbaSVG = makeGeometricImage(width: 512, height: 512)
    let gifFrames = (0..<12).map { index in
        GIFFrame(pixels: makeAnimatedFrame(width: 640, height: 480, step: index), duration: 1.0 / 15.0)
    }

    try measureSync("formats.pixelBuffer.isOpaque (3MP)") {
        var opaqueCount = 0
        for _ in 0..<20 {
            if rgbaLarge.isOpaque { opaqueCount += 1 }
        }
        guard opaqueCount == 20 else { throw BenchError(description: "Unexpected opacity") }
    }

    try measureSync("formats.png.encodeLossless (3MP)") {
        let data = try PNGOptimizer.encodeLossless(
            rgbaLarge, ancillary: [], allowsGray: true, maximumCompression: false)
        guard data.count > 1_000 else { throw BenchError(description: "PNG too small") }
    }

    try measureSync("formats.png.quantize256 (0.8MP alpha)") {
        let data = try PNGQuantizer.encode(rgbaAlpha, colors: 256, dithering: .floydSteinberg)
        guard data.count > 1_000 else { throw BenchError(description: "Quantized PNG too small") }
    }

    try measureSync("formats.gif.encode (12x 640x480)") {
        let data = try GIFEncoder.encode(gifFrames, options: GIFOptions(colors: 256, dithering: .ordered))
        guard data.count > 1_000 else { throw BenchError(description: "GIF too small") }
    }

    try measureSync("formats.svg.trace8 (512x512)") {
        let layers = SVGTracer.trace(rgbaSVG, colors: 8)
        let svg = SVGTracer.svg(layers, width: rgbaSVG.width, height: rgbaSVG.height)
        guard svg.utf8.count > 500 else { throw BenchError(description: "SVG too small") }
    }

    try measureSync("formats.loudness (60s 48kHz stereo)") {
        let meter = try LoudnessMeter(sampleRate: 48_000, channels: 2)
        let chunkFrames = 4_800
        var chunk = [Float](repeating: 0, count: chunkFrames * 2)
        for index in 0..<chunkFrames {
            let sample = Float(sin(2 * Double.pi * 440 * Double(index) / 48_000) * 0.5)
            chunk[index * 2] = sample
            chunk[index * 2 + 1] = sample
        }
        for _ in 0..<600 { meter.add(chunk) }
        guard meter.integratedLoudness != nil else { throw BenchError(description: "Missing loudness") }
    }
}

private func measureSync(_ label: String, _ body: () throws -> Void) throws {
    let start = ContinuousClock.now
    try body()
    let seconds = (ContinuousClock.now - start) / .seconds(1)
    let column = label.padding(toLength: 40, withPad: " ", startingAt: 0)
    print(column + String(format: "%8.4f s", seconds))
    fflush(stdout)
}

private func makeTestImage(width: Int, height: Int, opaque: Bool) -> PixelBuffer {
    var rgba = [UInt8](repeating: 255, count: width * height * 4)
    var state: UInt64 = 0x1234_5678_9ABC_DEF0
    for y in 0..<height {
        for x in 0..<width {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Int((state >> 58) & 0x1F)
            let base = (y * width + x) * 4
            rgba[base] = UInt8(clamping: (x * 255 / max(1, width - 1)) + noise - 16)
            rgba[base + 1] = UInt8(clamping: (y * 255 / max(1, height - 1)) + noise - 16)
            rgba[base + 2] = UInt8(clamping: ((x ^ y) & 0xFF))
            rgba[base + 3] = opaque ? 255 : UInt8(clamping: ((x + y) % 256))
        }
    }
    return PixelBuffer(width: width, height: height, rgba: rgba)
}

private func makeAnimatedFrame(width: Int, height: Int, step: Int) -> PixelBuffer {
    var rgba = [UInt8](repeating: 255, count: width * height * 4)
    let centerX = width / 4 + step * 20
    let centerY = height / 2
    for y in 0..<height {
        for x in 0..<width {
            let base = (y * width + x) * 4
            let dx = x - centerX
            let dy = y - centerY
            if dx * dx + dy * dy < 8_000 {
                rgba[base] = UInt8((x + step * 11) & 0xFF)
                rgba[base + 1] = UInt8((y + step * 7) & 0xFF)
                rgba[base + 2] = 200
            } else {
                rgba[base] = UInt8(x * 255 / width)
                rgba[base + 1] = UInt8(y * 255 / height)
                rgba[base + 2] = 96
            }
        }
    }
    return PixelBuffer(width: width, height: height, rgba: rgba)
}

private func makeGeometricImage(width: Int, height: Int) -> PixelBuffer {
    var rgba = [UInt8](repeating: 255, count: width * height * 4)
    let palette: [(UInt8, UInt8, UInt8)] = [
        (240, 240, 245), (20, 48, 80), (230, 80, 20), (40, 160, 120),
        (200, 170, 40), (140, 60, 180), (60, 130, 220), (30, 30, 35),
    ]
    for y in 0..<height {
        for x in 0..<width {
            let dx = x - width / 2
            let dy = y - height / 2
            let radius = dx * dx + dy * dy
            let ring = (radius / 4_000 + (x / 64 + y / 64)) % palette.count
            let color = palette[ring]
            let base = (y * width + x) * 4
            rgba[base] = color.0
            rgba[base + 1] = color.1
            rgba[base + 2] = color.2
        }
    }
    return PixelBuffer(width: width, height: height, rgba: rgba)
}
