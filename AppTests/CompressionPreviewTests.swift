import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import XCTest

@testable import Engine

final class CompressionPreviewTests: XCTestCase {
    func testImageTrialMeasuresCompressedBytesWithoutReplacingSource() async throws {
        let directory = try PreviewImageFixtures.directory()
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "pattern.jpg")
        let image = try PreviewImageFixtures.bitmap(width: 320, height: 192) { canvas in
            for y in 0..<192 {
                for x in 0..<320 {
                    canvas.setFillColor(gray: CGFloat((x * y + x + y) % 251) / 250, alpha: 1)
                    canvas.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
        }
        try PreviewImageFixtures.write(
            [image], to: url, type: .jpeg, frame: [kCGImageDestinationLossyCompressionQuality: 1])
        let original = try Data(contentsOf: url)
        let target = Int64(original.count / 2)
        let compression = ImageCompression(
            goal: .bytes(target), allowsDownscale: false, allowsFrameRateReduction: false, stripsGPS: true)
        var settings = Settings()
        settings.outputMode = .replace
        let rendered = try await CompressionPreview.render(
            url, options: .image(.compress(compression)), settings: settings,
            staging: StagingArea(supportDirectory: directory))
        let preview = try XCTUnwrap(rendered)
        let frame = try XCTUnwrap(preview.frames.first)
        XCTAssertNil(preview.sampleDuration)
        XCTAssertEqual(preview.originalBytes, Int64(original.count))
        XCTAssertGreaterThan(preview.outputBytes, 0)
        XCTAssertLessThanOrEqual(preview.outputBytes, target)
        XCTAssertEqual(frame.original.width, 320)
        XCTAssertEqual(frame.output.width, 320)
        let before = try XCTUnwrap(frame.original.dataProvider?.data as Data?)
        let after = try XCTUnwrap(frame.output.dataProvider?.data as Data?)
        XCTAssertNotEqual(before, after)
        XCTAssertEqual(try Data(contentsOf: url), original)
        try assertStagingEmpty(in: directory)
    }

    func testVideoPreviewSamplesOnlyTheFirstThreeSeconds() async throws {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: 320, height: 180, codecType: kCMVideoCodecType_HEVC,
            encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        if let session { VTCompressionSessionInvalidate(session) }
        try XCTSkipUnless(status == noErr && session != nil, "HEVC encoder unavailable")
        let directory = try PreviewImageFixtures.directory()
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "clip.mp4")
        let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ffmpeg-h264-aac", withExtension: "mp4"))
        let repeatClip = Process()
        repeatClip.executableURL = try XCTUnwrap(Bundle.main.resourceURL).appending(path: "media-tools/bin/ffmpeg")
        repeatClip.arguments = [
            "-nostdin", "-v", "error", "-stream_loop", "2", "-i", fixture.path, "-c", "copy", url.path,
        ]
        try repeatClip.run()
        repeatClip.waitUntilExit()
        XCTAssertEqual(repeatClip.terminationStatus, 0)
        let original = try Data(contentsOf: url)
        let media = try await MediaPreview(videoAt: url)
        XCTAssertGreaterThan(media.durationSeconds, 5)
        let compression = VideoCompression(goal: .bytes(Int64(original.count * 3 / 4)))
        let rendered = try await CompressionPreview.render(
            url, options: .video(.compress(compression)), settings: Settings(),
            staging: StagingArea(supportDirectory: directory))
        let preview = try XCTUnwrap(rendered)
        XCTAssertEqual(preview.sampleDuration, 3)
        XCTAssertGreaterThan(preview.frames.count, 1)
        XCTAssertTrue(preview.frames.allSatisfy { (0..<3).contains($0.second) })
        XCTAssertGreaterThan(preview.outputBytes, 0)
        XCTAssertEqual(try Data(contentsOf: url), original)
        try assertStagingEmpty(in: directory)
    }

    private func assertStagingEmpty(in directory: URL) throws {
        let registry = try Data(contentsOf: directory.appending(path: "staging.json"))
        XCTAssertEqual(try JSONDecoder().decode([String].self, from: registry), [])
    }
}
