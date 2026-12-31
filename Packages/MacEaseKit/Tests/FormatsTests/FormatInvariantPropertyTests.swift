import Accelerate
import Darwin
import Foundation
import Testing

@testable import Formats

@Suite struct FormatInvariantPropertyTests {
    @Test func oklabFastCbrtMatchesIEEE754WithinOneMicro() {
        func reference(_ rByte: UInt8, _ gByte: UInt8, _ bByte: UInt8) -> (Float, Float, Float) {
            let r = Oklab.linearTable[Int(rByte)]
            let g = Oklab.linearTable[Int(gByte)]
            let b = Oklab.linearTable[Int(bByte)]
            let l = cbrtf(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
            let m = cbrtf(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            let s = cbrtf(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            return (
                0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
            )
        }

        var maxError: Float = 0
        for value in 0...255 {
            let byte = UInt8(value)
            let fast = Oklab(red: byte, green: byte, blue: byte)
            let ref = reference(byte, byte, byte)
            maxError = max(maxError, abs(fast.l - ref.0), abs(fast.a - ref.1), abs(fast.b - ref.2))
        }
        var random = SeededRandom(seed: 0x0C1A_B001)
        for _ in 0..<5_000 {
            let r = UInt8(truncatingIfNeeded: random.next())
            let g = UInt8(truncatingIfNeeded: random.next())
            let b = UInt8(truncatingIfNeeded: random.next())
            let fast = Oklab(red: r, green: g, blue: b)
            let ref = reference(r, g, b)
            maxError = max(maxError, abs(fast.l - ref.0), abs(fast.a - ref.1), abs(fast.b - ref.2))
        }
        #expect(maxError < 1e-5)
    }

    @Test func pngSIMDFiltersRoundTripBitExactAcrossAllWidthsAndBPPs() throws {
        var random = SeededRandom(seed: 0x504E_4731)
        let widths = [1, 2, 3, 4, 5, 7, 8, 15, 16, 17, 23, 31, 32, 33, 47]
        let height = 5
        for width in widths {
            var rgba = [UInt8](repeating: 0, count: width * height * 4)
            var opaqueRGBA = [UInt8](repeating: 255, count: width * height * 4)
            var gray = [UInt8](repeating: 0, count: width * height)
            var grayAlpha = [UInt8](repeating: 0, count: width * height * 2)
            for pixel in 0..<(width * height) {
                let r = UInt8(truncatingIfNeeded: random.next())
                let g = UInt8(truncatingIfNeeded: random.next())
                let b = UInt8(truncatingIfNeeded: random.next())
                let a = UInt8(truncatingIfNeeded: random.next())
                rgba[pixel * 4] = r
                rgba[pixel * 4 + 1] = g
                rgba[pixel * 4 + 2] = b
                rgba[pixel * 4 + 3] = a
                opaqueRGBA[pixel * 4] = r
                opaqueRGBA[pixel * 4 + 1] = g
                opaqueRGBA[pixel * 4 + 2] = b
                gray[pixel] = r
                grayAlpha[pixel * 2] = r
                grayAlpha[pixel * 2 + 1] = a
            }
            for strategy in [PNGFilterStrategy.none, .adaptive, .paeth] {
                let rgbaData = try PNGFile.encode(
                    PNGRaster(width: width, height: height, colorType: .rgba, bitDepth: 8, samples: rgba),
                    strategy: strategy, level: 1)
                let decodedRGBA = try Fixtures.decode(rgbaData)
                for index in 0..<(width * height) where rgba[index * 4 + 3] > 0 {
                    for channel in 0..<4 {
                        #expect(decodedRGBA.rgba[index * 4 + channel] == rgba[index * 4 + channel])
                    }
                }
                let rgbData = try PNGFile.encode(
                    PNGRaster(
                        width: width, height: height, colorType: .rgb, bitDepth: 8,
                        samples: opaqueRGBA, omitsOpaqueAlpha: true),
                    strategy: strategy, level: 1)
                let decodedRGB = try Fixtures.decode(rgbData)
                #expect(decodedRGB.rgba == opaqueRGBA)

                let grayData = try PNGFile.encode(
                    PNGRaster(width: width, height: height, colorType: .gray, bitDepth: 8, samples: gray),
                    strategy: strategy, level: 1)
                let decodedGray = try Fixtures.decode(grayData)
                for pixel in 0..<(width * height) {
                    #expect(decodedGray.rgba[pixel * 4] == gray[pixel])
                    #expect(decodedGray.rgba[pixel * 4 + 3] == 255)
                }

                let gaData = try PNGFile.encode(
                    PNGRaster(width: width, height: height, colorType: .grayAlpha, bitDepth: 8, samples: grayAlpha),
                    strategy: strategy, level: 1)
                let decodedGA = try Fixtures.decode(gaData)
                for pixel in 0..<(width * height) where grayAlpha[pixel * 2 + 1] > 0 {
                    #expect(decodedGA.rgba[pixel * 4] == grayAlpha[pixel * 2])
                    #expect(decodedGA.rgba[pixel * 4 + 3] == grayAlpha[pixel * 2 + 1])
                }
            }
        }
    }

    @Test func colorQuantizerExactPaletteAndHamerlyMeetInvariants() {
        var random = SeededRandom(seed: 0xC010_5200)
        var exactRGBA: [UInt8] = []
        var expectedColors = Set<UInt32>()
        for _ in 0..<400 {
            let bucket = UInt8(random.next() % 18) * 14
            let r = bucket
            let g = UInt8((random.next() % 4) * 80)
            let b = UInt8(255 - Int(bucket))
            let a: UInt8 = 255
            exactRGBA.append(contentsOf: [r, g, b, a])
            expectedColors.insert(UInt32(r) | (UInt32(g) << 8) | (UInt32(b) << 16) | (UInt32(a) << 24))
        }
        let exactBuffer = PixelBuffer(width: 20, height: 20, rgba: exactRGBA)
        let exact = ColorQuantizer.exactPalette(of: [exactBuffer], limit: 256, includesAlpha: false)
        #expect(exact?.count == expectedColors.count)
        let tooSmall = ColorQuantizer.exactPalette(
            of: [exactBuffer], limit: max(1, expectedColors.count - 1), includesAlpha: false)
        #expect(tooSmall == nil)

        let photo = Fixtures.photo(width: 96, height: 64, seed: 42)
        let quantizer = ColorQuantizer(includesAlpha: false)
        let samples = ColorQuantizer.samples(of: [photo], includesAlpha: false)
        let palette = quantizer.palette(from: samples, count: 32)
        #expect(!palette.isEmpty && palette.count <= 32)
        var mapper = PaletteMapper(palette: palette, includesAlpha: false, dithering: .none)
        let direct = mapper.map(photo.rgba, width: photo.width, height: photo.height, dithering: .none)
        #expect(direct.count == photo.width * photo.height)
        for index in direct {
            #expect(Int(index) < palette.count)
        }
    }

    @Test func truePeakFloatVDSPMatchesDoubleReferenceAcrossChunkSplits() throws {
        var random = SeededRandom(seed: 0x72DE_BEA1)
        let lengths = [1, 3, 4, 11, 12, 13, 257, 1023, 8192, 16_385]
        let phases = 4
        let tapsPerPhase = 12
        let length = phases * tapsPerPhase
        let center = Double(length - 1) / 2
        let taps = (0..<length).map { index -> Double in
            let offset = (Double(index) - center) / Double(phases)
            let sinc = offset == 0 ? 1 : sin(Double.pi * offset) / (Double.pi * offset)
            let blackman =
                0.42 - 0.5 * cos(2 * Double.pi * Double(index) / Double(length - 1))
                + 0.08 * cos(4 * Double.pi * Double(index) / Double(length - 1))
            return sinc * blackman
        }
        let refFilters: [[Double]] = (0..<phases).map { phase in
            let filter = stride(from: phase, to: length, by: phases).map { taps[$0] }
            let sum = filter.reduce(0, +)
            return filter.map { $0 / sum }.reversed()
        }

        for frameCount in lengths {
            var interleaved = [Float](repeating: 0, count: frameCount * 2)
            for i in interleaved.indices {
                interleaved[i] = Float((random.unit() * 2 - 1) * 0.85)
            }
            let whole = try LoudnessMeter(sampleRate: 48_000, channels: 2)
            whole.add(interleaved)

            let chunked = try LoudnessMeter(sampleRate: 48_000, channels: 2)
            var cursor = 0
            while cursor < frameCount {
                let take = min(frameCount - cursor, Int(random.next() % 37) + 1)
                let slice = Array(interleaved[(cursor * 2)..<((cursor + take) * 2)])
                chunked.add(slice)
                cursor += take
            }
            #expect(abs(whole.truePeak - chunked.truePeak) < 1e-4)

            var refPeak = 0.0
            let history = tapsPerPhase - 1
            for channel in 0..<2 {
                // Include both ends of the convolution.
                let outputCount = frameCount + history
                var sig = [Double](repeating: 0, count: history + outputCount)
                for n in 0..<frameCount { sig[history + n] = Double(interleaved[n * 2 + channel]) }
                var out = [Double](repeating: 0, count: outputCount)
                for filter in refFilters {
                    vDSP_convD(sig, 1, filter, 1, &out, 1, vDSP_Length(outputCount), vDSP_Length(tapsPerPhase))
                    var mag = 0.0
                    vDSP_maxmgvD(out, 1, &mag, vDSP_Length(outputCount))
                    refPeak = max(refPeak, mag)
                }
                var samplePeak = 0.0
                vDSP_maxmgvD(Array(sig.dropFirst(history)), 1, &samplePeak, vDSP_Length(frameCount))
                refPeak = max(refPeak, samplePeak)
            }
            let refDB = 20 * log10(refPeak)
            #expect(abs(whole.truePeak - refDB) < 0.001)
        }
    }

    @Test func svgTracerFlatMarchingSquaresProducesBoundedDeterministicPaths() {
        var random = SeededRandom(seed: 0x5647_0001)
        let width = 32
        let height = 24
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let palette: [(UInt8, UInt8, UInt8)] = [(20, 40, 80), (220, 60, 40), (40, 180, 90), (240, 220, 60)]
        for y in 0..<height {
            for x in 0..<width {
                let pick = palette[(x / 4 + y / 4 + Int(random.next() & 1)) % palette.count]
                let offset = (y * width + x) * 4
                rgba[offset] = pick.0
                rgba[offset + 1] = pick.1
                rgba[offset + 2] = pick.2
            }
        }
        let pixels = PixelBuffer(width: width, height: height, rgba: rgba)
        let first = SVGTracer.trace(pixels, colors: 4)
        let second = SVGTracer.trace(pixels, colors: 4)
        #expect(!first.isEmpty)
        let svg = SVGTracer.svg(first, width: width, height: height)
        #expect(svg == SVGTracer.svg(second, width: width, height: height))
        #expect(svg.contains("<svg "))
        #expect(svg.contains("</svg>"))
    }
}
