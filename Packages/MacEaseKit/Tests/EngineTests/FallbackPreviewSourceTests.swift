import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct FallbackPreviewSourceTests {
    @Test func concurrentFallbackPreviewsLeaveNoStagingAfterClose() async throws {
        let input = try #require(
            Bundle.module.url(forResource: "ffmpeg-h264-aac.mp4", withExtension: nil, subdirectory: "Resources"))
        let folder = try TestTemporaryFolders.makeFolder()
        let source = try FallbackPreviewSource.open(
            input, audioOnly: true, staging: StagingArea(supportDirectory: folder),
            nativeError: EngineError.decodeFailed("Native decoder refused the input"))
        await #expect(throws: FallbackPreviewSource.DurationRefused.self) {
            try await source.playbackURL(allowsDuration: { _ in false }, progress: { _ in })
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await source.playbackURL(allowsDuration: { _ in true }, progress: { _ in })
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        async let first = source.playbackURL(allowsDuration: { _ in true }, progress: { _ in })
        async let second = source.playbackURL(allowsDuration: { _ in true }, progress: { _ in })
        let outputs = try await [first, second]
        #expect(outputs[0] == outputs[1])
        await source.close()
        for output in outputs {
            #expect(!FileManager.default.fileExists(atPath: output.deletingLastPathComponent().path))
        }
        let registry = try Data(contentsOf: folder.appending(path: "staging.json"))
        #expect(try JSONDecoder().decode([String].self, from: registry).isEmpty)
    }

    @Test func nonDecodeNativeFailuresAreRethrownWithoutTouchingTheFile() throws {
        let missing = URL(filePath: "/nonexistent-\(UUID().uuidString).wmv")
        let staging = StagingArea(supportDirectory: try TestVolume.makeFolder())
        #expect(throws: EngineError.invalidInput(.externalMediaReference)) {
            _ = try FallbackPreviewSource.open(
                missing, audioOnly: false, staging: staging,
                nativeError: EngineError.invalidInput(.externalMediaReference))
        }
        #expect(throws: CancellationError.self) {
            _ = try FallbackPreviewSource.open(
                missing, audioOnly: true, staging: staging, nativeError: CancellationError())
        }
    }
}
