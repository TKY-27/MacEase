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

    private func pixels(_ image: CIImage) throws -> [Float] {
        var pixels = [Float](repeating: 0, count: Self.side * Self.side * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        context.render(
            image, toBitmap: &pixels, rowBytes: Self.side * 4 * MemoryLayout<Float>.size,
            bounds: CGRect(x: 0, y: 0, width: Self.side, height: Self.side), format: .RGBAf, colorSpace: space)
        return pixels
    }

    private func channelSum(_ pixels: [Float], _ channel: Int) -> Double {
        stride(from: channel, to: pixels.count, by: 4).reduce(0.0) { $0 + Double(pixels[$1]) }
    }

    /// Mean red over mean blue.
    private func redToBlue(_ image: CIImage) throws -> Double {
        let pixels = try pixels(image)
        return channelSum(pixels, 0) / channelSum(pixels, 2)
    }

    /// Red and blue against green.
    private func magentaToGreen(_ image: CIImage) throws -> Double {
        let pixels = try pixels(image)
        return (channelSum(pixels, 0) + channelSum(pixels, 2)) / 2 / channelSum(pixels, 1)
    }

    private func adjusted(_ image: CIImage, warmth: Double = 0, tint: Double = 0) -> CIImage {
        var adjustments = MediaAdjustments()
        adjustments[.warmth] = warmth
        adjustments[.tint] = tint
        return adjustments.applying(to: image)
    }

    private func redToBlue(_ image: CIImage, warmth: Double) throws -> Double {
        try redToBlue(adjusted(image, warmth: warmth))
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

    @Test func moreTintNeverMakesAPictureGreener() throws {
        let seed: UInt64 = 6_500
        var random = SeededRandom(seed: seed)
        for index in 0..<40 {
            let label: Comment = "seed \(seed) case \(index)"
            let image = try Self.randomImage(using: &random)
            let warmth = Double.random(in: -1...1, using: &random)
            let lower = Double.random(in: -1...1, using: &random)
            let higher = Double.random(in: lower...1, using: &random)
            let greener = try magentaToGreen(adjusted(image, warmth: warmth, tint: lower))
            let pinker = try magentaToGreen(adjusted(image, warmth: warmth, tint: higher))
            #expect(pinker >= greener - 1e-6, label)
            if higher - lower > 0.1 {
                #expect(pinker > greener, label)
            }
            let neutral = try magentaToGreen(image)
            #expect(try magentaToGreen(adjusted(image, tint: 0.5)) > neutral, label)
            #expect(try magentaToGreen(adjusted(image, tint: -0.5)) < neutral, label)
        }
    }

    @Test func tintNeverReversesWarmth() throws {
        var random = SeededRandom(seed: 2_500)
        for index in 0..<20 {
            let label: Comment = "case \(index)"
            let image = try Self.randomImage(using: &random)
            let tint = Double.random(in: -1...1, using: &random)
            let cooler = try redToBlue(adjusted(image, warmth: -0.5, tint: tint))
            let warmer = try redToBlue(adjusted(image, warmth: 0.5, tint: tint))
            #expect(warmer > cooler, label)
        }
    }

    @Test func zeroWarmthAndTintLeavePixelsUnchanged() throws {
        var random = SeededRandom(seed: 0)
        let image = try Self.randomImage(using: &random)
        #expect(try pixels(adjusted(image)) == pixels(image))
    }
}
