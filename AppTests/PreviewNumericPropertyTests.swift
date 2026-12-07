import AppKit
import Engine
import Testing

@testable import MacEase

@MainActor
struct PreviewNumericPropertyTests {
    @Test func fitAndPinchRespectDisplayBounds() {
        let seed: UInt64 = 7005
        var random = SeededRandom(seed: seed)
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let model = MediaEditorModel(
            url: url, isVideo: false, settings: Engine.Settings(), staging: StagingArea(supportDirectory: url))
        for index in 0..<128 {
            let label: Comment = "seed \(seed) case \(index)"
            let fit = Double.random(in: 0.01...20, using: &random)
            model.setPhotoZoomStep(.fit)
            model.updatePhotoFitScale(fit)
            #expect(model.photoZoomStep == .fit && model.photoMagnification == fit, label)
            let pinch =
                index.isMultiple(of: 2)
                ? Double(bitPattern: random.next()) : Double.random(in: 0.001...24, using: &random)
            let zoom = model.livePhotoZoom(pinch: pinch)
            #expect(zoom.isFinite && model.photoZoomBounds.contains(zoom), label)
            #expect(model.livePhotoMagnification(pinch: pinch) == zoom * fit, label)
        }
    }

    @Test func nextFrameReachesTheEndOfTheSource() async throws {
        let seed: UInt64 = 7007
        var random = SeededRandom(seed: seed)
        let url = try #require(
            Bundle(for: MediaEditorModelTests.self).url(forResource: "ffmpeg-h264-aac", withExtension: "mp4"))
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let staging = StagingArea(supportDirectory: folder)
        let source = try await VideoEditorSource.open(url, staging: staging)
        let model = MediaEditorModel(url: url, isVideo: true, settings: Engine.Settings(), staging: staging)
        let duration = await source.details.duration
        model.duration = duration
        for index in 0..<24 {
            let label: Comment = "seed \(seed) case \(index)"
            let time = index == 0 ? duration : Double.random(in: 0..<duration, using: &random)
            let next = try await model.nextFrameTimeOrEnd(after: time, sourceIndex: 0, source: source)
            #expect(next <= duration && (time == duration ? next == duration : next > time), label)
        }
        await source.close()
    }
}
