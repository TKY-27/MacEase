import CoreGraphics
import Foundation
import ImageIO
import MenuCatalog
import Testing
import UniformTypeIdentifiers

@testable import Engine

extension ImageJoinTests {
    private func copiedFixture(_ name: String, to folder: URL) throws -> URL {
        let resource = try #require(
            Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources"))
        let copy = folder.appending(path: name)
        try FileManager.default.copyItem(at: resource, to: copy)
        return copy
    }

    @Test(arguments: GainMapFixture.allCases)
    func gainMapPhotosJoinUsingTheirSDRBase(_ fixture: GainMapFixture) async throws {
        let folder = try TestVolume.makeFolder()
        let input = folder.appending(path: fixture.heic ? "photo.heic" : "photo.jpg")
        try ImageGainMapIntegrationTests.fixture(input, variant: fixture.variant, heic: fixture.heic)
        let base = try ImageFixtures.image(input)
        let copy = try ImageFixtures.write([base], as: .png, to: folder.appending(path: "reference.png"))
        let outcome = try await ImageFixtures.run(.imageJoin, preset: "horizontal", inputs: [input, copy])
        let output = try ImageFixtures.output(of: outcome)
        #expect(ImageFixtures.warnings(of: outcome).filter { $0 == .imageToneMappedToSDR }.count == 1)
        try ImageSDR.verify(output)
        let joined = try ImageFixtures.image(output)
        #expect(joined.width == 2 * base.width && joined.height == base.height)
        let bounds = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        let tile = try #require(joined.cropping(to: bounds))
        let expected = try ImageFixtures.canvas(width: base.width, height: base.height) { $0.draw(base, in: bounds) }
        let actual = try ImageFixtures.canvas(width: base.width, height: base.height) { $0.draw(tile, in: bounds) }
        let expectedBytes = try #require(expected.dataProvider?.data as Data?)
        let actualBytes = try #require(actual.dataProvider?.data as Data?)
        #expect(actualBytes == expectedBytes)
    }

    @Test func jpegEdgeLimitSelectsTheWritableFormat() async throws {
        let folder = try TestVolume.makeFolder()
        let first = try ImageFixtures.write(
            [ImageFixtures.photo(width: 2, height: 32_750)], as: .jpeg, to: folder.appending(path: "first.jpg"))
        for (height, type) in [(32_750, UTType.jpeg), (32_751, UTType.png)] {
            let second = try ImageFixtures.write(
                [ImageFixtures.photo(width: 2, height: height)], as: .jpeg, to: folder.appending(path: "second.jpg"))
            let outcome = try await ImageFixtures.run(.imageJoin, preset: "vertical", inputs: [first, second])
            let output = try ImageFixtures.output(of: outcome)
            #expect(CGImageSourceGetType(try ImageFixtures.source(output)) as String? == type.identifier)
            #expect(try ImageFixtures.image(output).height == 32_750 + height)
        }
    }

    @Test func genericLossyHEIFUsesJPEG() async throws {
        let folder = try TestVolume.makeFolder()
        let heif = try copiedFixture("opaque-mif1.heif", to: folder)
        try #require(CGImageSourceGetType(try ImageFixtures.source(heif)) as String? == UTType.heif.identifier)
        let jpeg = try ImageFixtures.write(
            [ImageFixtures.photo(width: 48, height: 48)], as: .jpeg, to: folder.appending(path: "photo.jpg"))
        let result = try await ImageFixtures.run(.imageJoin, preset: "vertical", inputs: [heif, jpeg])
        let output = try ImageFixtures.output(of: result)
        #expect(CGImageSourceGetType(try ImageFixtures.source(output)) as String? == UTType.jpeg.identifier)
    }

    @Test func mpfPreviewDoesNotBecomeASecondPhoto() async throws {
        let folder = try TestVolume.makeFolder()
        let jpeg = try copiedFixture("mpf-preview.jpg", to: folder)
        let png = try ImageFixtures.write(
            [ImageFixtures.photo(width: 48, height: 48)], as: .png, to: folder.appending(path: "other.png"))
        let outcome = try await ImageFixtures.run(.imageJoin, preset: "vertical", inputs: [jpeg, png])
        let joined = try ImageFixtures.image(ImageFixtures.output(of: outcome))
        #expect(joined.width == 48 && joined.height == 96)
        let sample = try ImageFixtures.pixel(joined, x: 24, y: 24)
        #expect(sample[0] > 240 && sample[1] < 16)
    }

    @Test func grayscaleHighDepthAndIndexedPNGKeepTheirColors() async throws {
        let folder = try TestVolume.makeFolder()
        let inputs = try ["join-gray.png", "join-indexed.png", "join-rgb16.png"].map {
            try copiedFixture($0, to: folder)
        }
        let result = try await ImageFixtures.run(.imageJoin, preset: "vertical", inputs: inputs)
        let output = try ImageFixtures.image(ImageFixtures.output(of: result))
        #expect(output.width == 2 && output.height == 3)
        for (y, input) in inputs.enumerated() {
            let source = try ImageFixtures.image(input)
            for x in 0..<2 {
                #expect(try ImageFixtures.pixel(output, x: x, y: y) == ImageFixtures.pixel(source, x: x, y: 0))
            }
        }
    }

    @Test(arguments: UInt32(1)...8)
    func allExifOrientationsPreservePixelOrder(_ orientation: UInt32) async throws {
        let folder = try TestVolume.makeFolder()
        let strip = try ImageFixtures.canvas(width: 3, height: 2) { canvas in
            for index in 0..<6 {
                canvas.setFillColor(CGColor(srgbRed: CGFloat(index + 1) / 8, green: 0, blue: 0, alpha: 1))
                canvas.fill(CGRect(x: index % 3, y: 1 - index / 3, width: 1, height: 1))
            }
        }
        let first = try ImageFixtures.write(
            [strip], as: .tiff, to: folder.appending(path: "a.tif"),
            frameProperties: [kCGImagePropertyOrientation: orientation])
        let width = orientation <= 4 ? 3 : 2
        let second = try ImageFixtures.write(
            [ImageFixtures.photo(width: width, height: 1)], as: .png, to: folder.appending(path: "b.png"))
        let orders = [
            [0, 1, 2, 3, 4, 5], [2, 1, 0, 5, 4, 3], [5, 4, 3, 2, 1, 0], [3, 4, 5, 0, 1, 2],
            [0, 3, 1, 4, 2, 5], [3, 0, 4, 1, 5, 2], [5, 2, 4, 1, 3, 0], [2, 5, 1, 4, 0, 3],
        ]
        let result = try await ImageFixtures.run(.imageJoin, preset: "vertical", inputs: [first, second])
        let output = try ImageFixtures.image(ImageFixtures.output(of: result))
        #expect(output.width == width && output.height == 6 / width + 1)
        for (index, original) in orders[Int(orientation) - 1].enumerated() {
            let expected = try ImageFixtures.pixel(strip, x: original % 3, y: original / 3)
            #expect(try ImageFixtures.pixel(output, x: index % width, y: index / width) == expected)
        }
    }

    @Test func replacedSecondImageFailsBeforeStaging() throws {
        let folder = try TestVolume.makeFolder()
        let photo = try ImageFixtures.photo(width: 100, height: 100)
        let first = try ImageFixtures.write([photo], as: .jpeg, to: folder.appending(path: "a.jpg"))
        let second = try ImageFixtures.write([photo], as: .jpeg, to: folder.appending(path: "b.jpg"))
        let replacement = try ImageFixtures.write(
            [ImageFixtures.photo(width: 200, height: 100)], as: .jpeg, to: folder.appending(path: "wide.jpg"))
        let encoded = try Data(contentsOf: replacement)
        let context = ItemContext(settings: Settings(), staging: StagingArea(supportDirectory: folder)) { fraction in
            if fraction == 0.5 {
                #expect(throws: Never.self) { try encoded.write(to: second, options: .atomic) }
            }
        }
        defer { context.removeStaging() }
        #expect(
            throws: EngineError.invalidInput(
                .malformed(String(localized: "the file changed while it was being processed")))
        ) {
            try ImageJoin.render([first, second], layout: .vertical, context: context)
        }
        #expect(
            try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["a.jpg", "b.jpg", "wide.jpg"])
    }

    @Test(arguments: [false, true])
    func interruptionBetweenDrawsPublishesNothing(cancel: Bool) async throws {
        let folder = try TestVolume.makeFolder()
        let first = try copiedFixture("join-gray.png", to: folder)
        let second = try copiedFixture("join-indexed.png", to: folder)
        let context = ItemContext(settings: Settings(), staging: StagingArea(supportDirectory: folder)) { fraction in
            guard fraction == 0.5 else { return }
            if cancel {
                withUnsafeCurrentTask { $0?.cancel() }
            } else {
                #expect(throws: Never.self) { try FileManager.default.removeItem(at: second) }
            }
        }
        defer { context.removeStaging() }
        let render = Task { try ImageJoin.render([first, second], layout: .vertical, context: context) }
        if cancel {
            await #expect(throws: CancellationError.self) { try await render.value }
        } else {
            await #expect(throws: EngineError.decodeFailed(second.lastPathComponent)) { try await render.value }
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(
            Set(names) == Set(cancel ? [first.lastPathComponent, second.lastPathComponent] : [first.lastPathComponent]))
    }
}
