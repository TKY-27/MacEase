import CoreGraphics
import Foundation
import ImageIO
import MenuCatalog
import Testing
import UniformTypeIdentifiers

@testable import Engine

@Suite(TestTemporaryFolders(), .serialized) struct ImageJoinTests {
    private typealias Fixture = ImageFixtures

    private func solid(_ width: Int, _ height: Int, _ color: CGColor) throws -> CGImage {
        try Fixture.canvas(width: width, height: height) { canvas in
            canvas.setFillColor(color)
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    @Test func orientedPixelsAreOrderedByNameAndUndoRemovesOnlyTheNumberedCopy() async throws {
        let folder = try TestVolume.makeFolder()
        let strip = try Fixture.canvas(width: 2, height: 1) { canvas in
            canvas.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            canvas.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            canvas.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
            canvas.fill(CGRect(x: 1, y: 0, width: 1, height: 1))
        }
        let first = try Fixture.write(
            [strip], as: .tiff, to: folder.appending(path: "frame2.tif"),
            frameProperties: [kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue])
        let second = try Fixture.write(
            [solid(2, 2, CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5))],
            as: .png, to: folder.appending(path: "frame10.png"))
        let collision = folder.appending(path: "frame2_joined.png")
        try Data([1, 2, 3]).write(to: collision)
        let preserved = [first, second, collision]
        let originals = try preserved.map { try Data(contentsOf: $0) }
        let engine = try Fixture.engine()
        let settings = Settings()
        let options = try #require(OperationPlanner.options(for: .imageJoin, preset: "vertical", settings: settings))
        let request = OperationRequest(op: .imageJoin, options: options, inputs: [second, first])
        let outcome = await engine.run(OperationPlanner.batch(for: request, settings: settings), settings: settings) {
            _ in
        }
        let output = try Fixture.output(of: outcome)
        #expect(output == folder.appending(path: "frame2_joined (2).png"))
        let pixels = try Fixture.image(output)
        #expect(pixels.width == 1 && pixels.height == 3)
        #expect(try Fixture.pixel(pixels, x: 0, y: 0) == [255, 0, 0, 255])
        #expect(try Fixture.pixel(pixels, x: 0, y: 1) == [0, 255, 0, 255])
        #expect(try Fixture.pixel(pixels, x: 0, y: 2) == [0, 0, 128, 128])
        #expect(try preserved.map { try Data(contentsOf: $0) } == originals)
        #expect(try await engine.undo(outcome.batchID) == [.restored])
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try preserved.map { try Data(contentsOf: $0) } == originals)
    }

    @Test func opaquePhotosUseJPEGUnlessTheGridHasTransparentSpace() async throws {
        let folder = try TestVolume.makeFolder()
        let photo = try Fixture.photo(width: 32, height: 32)
        let p3 = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let wide = try #require(photo.copy(colorSpace: p3))
        let inputs = try [photo, wide, photo].enumerated().map { index, image in
            try Fixture.write([image], as: .jpeg, to: folder.appending(path: "\(index).jpg"))
        }
        for (preset, count, type, space) in [
            ("horizontal", 2, UTType.jpeg, CGColorSpace.displayP3),
            ("grid", 3, UTType.png, CGColorSpace.displayP3),
        ] {
            let result = try await Fixture.run(.imageJoin, preset: preset, inputs: Array(inputs.prefix(count)))
            let url = try Fixture.output(of: result)
            #expect(CGImageSourceGetType(try Fixture.source(url)) as String? == type.identifier)
            let image = try Fixture.image(url)
            #expect(image.colorSpace?.name == space)
            if type == .png { #expect(try Fixture.pixel(image, x: 48, y: 48) == [0, 0, 0, 0]) }
        }
        let opaque = try Fixture.write([photo], as: .png, to: folder.appending(path: "opaque.png"))
        let result = try await Fixture.run(.imageJoin, preset: "horizontal", inputs: [inputs[0], opaque])
        let output = try Fixture.output(of: result)
        #expect(CGImageSourceGetType(try Fixture.source(output)) as String? == UTType.png.identifier)
        #expect(try Fixture.image(output).colorSpace?.name == CGColorSpace.sRGB)
    }

    @Test func mixedProfilesKeepTheAppearanceOfBothSources() async throws {
        let folder = try TestVolume.makeFolder()
        let srgb = try solid(8, 8, CGColor(srgbRed: 0.8, green: 0.35, blue: 0.2, alpha: 1))
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let p3 = try #require(srgb.copy(colorSpace: space))
        let inputs = try [srgb, p3].enumerated().map { index, chip in
            try Fixture.write([chip], as: .png, to: folder.appending(path: "chip\(index).png"))
        }
        let result = try await Fixture.run(.imageJoin, preset: "horizontal", inputs: inputs)
        let raster = try Fixture.image(Fixture.output(of: result))
        #expect(raster.colorSpace?.name == CGColorSpace.displayP3)
        for (index, url) in inputs.enumerated() {
            let expected = try Fixture.pixel(Fixture.image(url), x: 0, y: 0)
            let actual = try Fixture.pixel(raster, x: index * 8, y: 0)
            #expect(zip(actual, expected).allSatisfy { abs(Int($0) - Int($1)) <= 2 })
        }
    }

    @Test func sequencesHDRAndOversizedCanvasesFailWithoutPublishing() async throws {
        let folder = try TestVolume.makeFolder()
        let square = try solid(4096, 4096, CGColor(gray: 1, alpha: 1))
        let first = try Fixture.write([square], as: .png, to: folder.appending(path: "first.png"))
        var inputs = [first]
        for index in 1..<16 {
            let url = folder.appending(path: "\(index).png")
            try FileManager.default.linkItem(at: first, to: url)
            inputs.append(url)
        }
        let limited = try await Fixture.run(.imageJoin, preset: "grid", inputs: inputs)
        #expect(limited.outcomes == [.failed(.invalidInput(.joinedImageTooLarge))])
        let other = folder.appending(path: "notes.txt")
        try Data("notes".utf8).write(to: other)
        let mixed = try await Fixture.run(.imageJoin, preset: "grid", inputs: [inputs[0], other, inputs[1]])
        #expect(mixed.outcomes == [.failed(.invalidInput(.unsupportedFileType))])
        let frames = try [solid(8, 8, CGColor(gray: 0, alpha: 1)), solid(8, 8, CGColor(gray: 1, alpha: 1))]
        let sequence = try Fixture.write(
            frames, as: .png, to: folder.appending(path: "sequence.png"),
            frameProperties: [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.2]])
        var refusals = [(sequence, EngineError.imageJoinSequence(sequence.lastPathComponent))]
        for (index, spaceName) in [CGColorSpace.itur_2100_PQ, CGColorSpace.itur_2100_HLG, CGColorSpace.sRGB]
            .enumerated()
        {
            let hdr = folder.appending(path: "hdr\(index).png")
            let space = try #require(CGColorSpace(name: spaceName))
            if spaceName == CGColorSpace.sRGB {
                try ImageSDRTests.writeRamp(hdr, colorSpace: space)
            } else {
                try Fixture.write([ImageSDRTests.ramp(space)], as: .png, to: hdr)
            }
            refusals.append((hdr, .imageJoinHDR(hdr.lastPathComponent)))
        }
        for (input, failure) in refusals {
            let result = try await Fixture.run(.imageJoin, preset: "vertical", inputs: [first, input])
            #expect(result.outcomes == [.failed(failure)])
            #expect(result.record == nil)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!names.contains { $0.contains("_joined") })
    }

    @Test func seededSizesCoverEveryOutputPixelInEachLayout() async throws {
        var seed: UInt64 = 0xA11CE
        func next(_ upper: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1
            return Int((seed >> 32) % UInt64(upper))
        }
        for _ in 0..<8 {
            let folder = try TestVolume.makeFolder()
            let count = 2 + next(7)
            let sizes = (0..<count).map { _ in (width: 2 + next(8), height: 2 + next(8)) }
            let cellWidth = try #require(sizes.map(\.width).min())
            let cellHeight = try #require(sizes.map(\.height).min())
            let inputs = try sizes.enumerated().map { index, size in
                let level = CGFloat(index + 1) / 10
                let image = try solid(size.width, size.height, CGColor(srgbRed: level, green: 0, blue: 0, alpha: 1))
                return try Fixture.write([image], as: .png, to: folder.appending(path: "page\(index).png"))
            }
            let colors = try inputs.map { try Fixture.pixel(Fixture.image($0), x: 0, y: 0) }
            for layout in ["vertical", "horizontal", "grid"] {
                let output = try await Fixture.run(.imageJoin, preset: layout, inputs: Array(inputs.reversed()))
                let raster = try Fixture.image(Fixture.output(of: output))
                let columns = try #require((1...count).first { $0 * $0 >= count })
                var owners: [SIMD2<Int>: Int] = [:]
                var offset = 0
                for (index, size) in sizes.enumerated() {
                    let byWidth =
                        layout == "vertical" || (layout == "grid" && cellWidth * size.height <= cellHeight * size.width)
                    let width =
                        byWidth ? cellWidth : max(1, (2 * size.width * cellHeight + size.height) / (2 * size.height))
                    let height =
                        byWidth ? max(1, (2 * size.height * cellWidth + size.width) / (2 * size.width)) : cellHeight
                    let (left, top): (Int, Int)
                    switch layout {
                    case "vertical": (left, top) = (0, offset)
                    case "horizontal": (left, top) = (offset, 0)
                    default:
                        left = index % columns * cellWidth + (cellWidth - width) / 2
                        top = index / columns * cellHeight + (cellHeight - height) / 2
                    }
                    for y in top..<(top + height) {
                        for x in left..<(left + width) { owners[SIMD2(x, y)] = index }
                    }
                    offset += layout == "vertical" ? height : width
                }
                let (width, height): (Int, Int)
                switch layout {
                case "vertical": (width, height) = (cellWidth, offset)
                case "horizontal": (width, height) = (offset, cellHeight)
                default: (width, height) = (columns * cellWidth, ((count + columns - 1) / columns) * cellHeight)
                }
                try #require(raster.width == width && raster.height == height)
                for y in 0..<height {
                    for x in 0..<width {
                        let expected = owners[SIMD2(x, y)].map { colors[$0] } ?? [0, 0, 0, 0]
                        try #require(Fixture.pixel(raster, x: x, y: y) == expected)
                    }
                }
            }
        }
    }

}
