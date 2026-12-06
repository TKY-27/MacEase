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
}
