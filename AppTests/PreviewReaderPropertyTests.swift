import AppKit
import Testing

@testable import MacEase

@MainActor
struct PreviewReaderPropertyTests {
    @Test func artworkThumbnailsStayWithinTheDisplayBudget() throws {
        let seed: UInt64 = 1008
        var random = SeededRandom(seed: seed)
        for index in 0..<16 {
            let label: Comment = "seed \(seed) case \(index)"
            let width =
                index.isMultiple(of: 3)
                ? Int.random(in: 8193...8500, using: &random) : Int.random(in: 16...900, using: &random)
            let height = Int.random(in: 4...256, using: &random)
            let bytes = PreviewImageFixtures.monochromePNG(width: width, height: height)
            let decoded = PreviewAudioMetadata.decodeArtwork(bytes)
            if width > 8192 {
                #expect(decoded == nil, label)
            } else {
                let image = try #require(decoded, label)
                #expect((1...512).contains(image.width) && (1...512).contains(image.height), label)
                #expect(abs(Double(image.width) * Double(height) / Double(width) - Double(image.height)) <= 1.5, label)
            }
        }
    }

    @Test func shortFontHeadersAndArtworkAreRefused() throws {
        let seed: UInt64 = 1006
        var random = SeededRandom(seed: seed)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        for index in 0..<48 {
            let label: Comment = "seed \(seed) case \(index)"
            let signature = ["wOFF", "wOF2", "ttcf", "OTTO"][index % 4]
            let url = folder.appending(path: ["font.woff", "font.woff2", "font.ttc", "font.otf"][index % 4])
            let noise = (0..<Int.random(in: 0...6, using: &random)).map { _ in UInt8(truncatingIfNeeded: random.next())
            }
            let bytes = Data(signature.utf8) + noise
            try bytes.write(to: url)
            #expect(throws: PreviewFontError.self, label) { try PreviewFontFace.load(url) }
            #expect(PreviewAudioMetadata.decodeArtwork(bytes) == nil, label)
            let delay = Double(bitPattern: random.next())
            let actual = PreviewImageSource.clampedDelaySeconds(delay)
            #expect((0.02...60).contains(actual), label)
            if (0.02...60).contains(delay) { #expect(actual == delay, label) }
        }
    }
}
