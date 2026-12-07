import CoreImage
import Foundation
import Testing

@testable import Engine

struct MediaWarmthTests {
    private static let side = 8
    private let context = CIContext(options: [.cacheIntermediates: false])

    private static func randomImage(using random: inout SeededRandom) throws -> CIImage {
        let pixels = (0..<(side * side * 4)).map { index in
            index % 4 == 3 ? Float(1) : Float.random(in: 0.1...0.9, using: &random)
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return CIImage(
            bitmapData: data, bytesPerRow: side * 4 * MemoryLayout<Float>.size,
            size: CGSize(width: side, height: side), format: .RGBAf, colorSpace: space)
    }

    /// Mean red over mean blue.
    private func redToBlue(_ image: CIImage) throws -> Double {
        var pixels = [Float](repeating: 0, count: Self.side * Self.side * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        context.render(
            image, toBitmap: &pixels, rowBytes: Self.side * 4 * MemoryLayout<Float>.size,
            bounds: CGRect(x: 0, y: 0, width: Self.side, height: Self.side), format: .RGBAf, colorSpace: space)
        let red = stride(from: 0, to: pixels.count, by: 4).reduce(0.0) { $0 + Double(pixels[$1]) }
        let blue = stride(from: 2, to: pixels.count, by: 4).reduce(0.0) { $0 + Double(pixels[$1]) }
        return red / blue
    }

    private func redToBlue(_ image: CIImage, warmth: Double) throws -> Double {
        var adjustments = MediaAdjustments()
        adjustments[.warmth] = warmth
        return try redToBlue(adjustments.applying(to: image))
    }

    @Test func moreWarmthNeverMakesAPictureBluer() throws {
        let seed: UInt64 = 8_500
        var random = SeededRandom(seed: seed)
        for index in 0..<40 {
            let label: Comment = "seed \(seed) case \(index)"
            let image = try Self.randomImage(using: &random)
            let lower = Double.random(in: -1...1, using: &random)
            let higher = Double.random(in: lower...1, using: &random)
            let cooler = try redToBlue(image, warmth: lower)
            let warmer = try redToBlue(image, warmth: higher)
            #expect(warmer >= cooler - 1e-6, label)
            if higher - lower > 0.1 {
                #expect(warmer > cooler, label)
            }
            let neutral = try redToBlue(image)
            #expect(try redToBlue(image, warmth: 0.5) > neutral, label)
            #expect(try redToBlue(image, warmth: -0.5) < neutral, label)
        }
    }

    @Test func warmStyleEndsWarmerThanOriginalAndCoolCooler() throws {
        var random = SeededRandom(seed: 4_500)
        for index in 0..<10 {
            let label: Comment = "case \(index)"
            let image = try Self.randomImage(using: &random)
            let original = try redToBlue(image)
            for (style, warmer) in [(MediaStyle.warm, true), (.cool, false)] {
                var adjustments = MediaAdjustments()
                adjustments.style = style
                let styled = try redToBlue(adjustments.applying(to: image))
                #expect((styled > original) == warmer, "\(style) \(label)")
            }
        }
    }
}
