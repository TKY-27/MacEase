import AppKit
import Engine
import XCTest

@testable import MacEase

extension MediaEditorModelTests {
    private func centre(_ image: CGImage) throws -> [Double] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(
            CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(
            image,
            in: CGRect(
                x: -Double(image.width / 2), y: -Double(image.height / 2), width: Double(image.width),
                height: Double(image.height)))
        return pixel.prefix(3).map { Double($0) / 255 }
    }

    private func styleEventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out")
    }

    func testStylesShowEachStyleOnTheCurrentPhotoCachedPerPhoto() async throws {
        let model = try await photoModel(additionalPhoto: true)
        model.category = .styles
        await model.loadStyleThumbnails()
        let tiles = model.styleThumbnails
        XCTAssertEqual(Set(tiles.keys), Set(MediaStyle.allCases))
        for image in tiles.values {
            XCTAssertEqual(max(image.width, image.height), 80, "never larger than the photo")
            XCTAssertEqual(image.width * 60, image.height * 80)
        }
        let original = try centre(try XCTUnwrap(tiles[.original]))
        let monochrome = try centre(try XCTUnwrap(tiles[.monochrome]))
        XCTAssertGreaterThan(original[0] - original[1], 0.5, "the red photo")
        XCTAssertEqual(monochrome[0], monochrome[1], accuracy: 0.03, "Mono is grey")

        model.adjustmentBinding(\.style).wrappedValue = .vivid
        model.adjustmentBinding(\.styleIntensity).wrappedValue = 0.3
        XCTAssertTrue(model.styleThumbnails[.original] === tiles[.original], "choosing a style renders nothing")

        model.change { $0.photo.geometry.crop = EditCrop(x: 0, y: 0, width: 0.5, height: 1) }
        XCTAssertTrue(model.styleThumbnails.isEmpty, "a crop shows no stale tiles")
        await model.loadStyleThumbnails()
        let cropped = try XCTUnwrap(model.styleThumbnails[.warm])
        XCTAssertEqual(cropped.width * 60, cropped.height * 40, "the grid follows the crop")

        let first = model.url
        let second = try XCTUnwrap(model.photoURLs.last)
        model.showPhoto(second)
        XCTAssertTrue(model.styleThumbnails.isEmpty, "the next photo shows no tiles from this one")
        try await styleEventually { model.styleThumbnailSubject != nil }
        let switched = Task { await model.loadStyleThumbnails() }
        switched.cancel()
        await switched.value
        XCTAssertTrue(model.styleThumbnails.isEmpty, "a cancelled load stores nothing")
        await model.loadStyleThumbnails()
        XCTAssertEqual(model.styleThumbnails.count, MediaStyle.allCases.count)
        model.showPhoto(first)
        try await styleEventually { model.styleThumbnailSubject != nil }
        XCTAssertTrue(model.styleThumbnails[.warm] === cropped, "returning reuses the first photo's tiles")
    }

    func testVideoStylesUseTheSelectedSegmentsFrame() async throws {
        let model = try await videoModel()
        model.category = .styles
        try await styleEventually { model.styleThumbnailSubject != nil }
        await model.loadStyleThumbnails()
        XCTAssertEqual(Set(model.styleThumbnails.keys), Set(MediaStyle.allCases))
    }
}
