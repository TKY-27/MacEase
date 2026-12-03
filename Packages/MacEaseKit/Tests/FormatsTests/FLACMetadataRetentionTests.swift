import Foundation
import Testing

@testable import Formats

@Suite struct FLACMetadataRetentionTests {
    @Test(arguments: [Set<UInt8>(), [FLACBlock.vorbisComment, FLACBlock.picture]])
    func retentionPreservesHeadersAndRequestedBodies(types: Set<UInt8>) throws {
        let reader = try FileHandle(forReadingFrom: ContainerFixtures.resource("ffmpeg-flac.flac"))
        defer { try? reader.close() }
        let complete = try FLACBlock.read(reader)
        try reader.seek(toOffset: 0)

        let selected = try FLACBlock.read(reader, retainingBodiesFor: types)

        #expect(complete.blocks.first?.body.count == FLACBlock.streamInfoLength)
        #expect(complete.blocks.contains { $0.type == FLACBlock.padding && !$0.body.isEmpty })
        #expect(selected.framesOffset == complete.framesOffset)
        #expect(selected.blocks.map(\.type) == complete.blocks.map(\.type))
        for (original, retained) in zip(complete.blocks, selected.blocks) {
            #expect(retained.body == (types.contains(original.type) ? original.body : Data()))
        }
        let encoded = try Data(contentsOf: ContainerFixtures.resource("ffmpeg-flac.flac"))
        var rebuilt = FLACBlock.marker
        for (index, block) in complete.blocks.enumerated() {
            rebuilt.append(
                FLACBlock.header(type: block.type, length: block.body.count, last: index == complete.blocks.count - 1))
            rebuilt.append(block.body)
        }
        rebuilt.append(encoded.dropFirst(Int(complete.framesOffset)))
        #expect(rebuilt == encoded)
    }

    @Test func paddingPreservesTagsAndOmissions() throws {
        let source = try ContainerFixtures.resource("ffmpeg-flac.flac")
        let encoded = try Data(contentsOf: source)
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let metadata = try FLACBlock.read(reader)
        var padded = FLACBlock.marker
        for block in metadata.blocks {
            padded.append(FLACBlock.header(type: block.type, length: block.body.count, last: false))
            padded.append(block.body)
        }
        let padding = Data(count: 1 << 20)
        for index in 0..<3 {
            padded.append(FLACBlock.header(type: FLACBlock.padding, length: padding.count, last: index == 2))
            padded.append(padding)
        }
        padded.append(encoded.dropFirst(Int(metadata.framesOffset)))
        let destination = ContainerFixtures.temporaryURL("padded.flac")
        try padded.write(to: destination)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: destination) } }

        #expect(try FLACMetadata.tags(in: destination) == FLACMetadata.tags(in: source))
        #expect(try FLACMetadata.unpreservedStreams(in: destination) == FLACMetadata.unpreservedStreams(in: source))
    }

    @Test func discardedPaddingMustBeComplete() throws {
        let destination = ContainerFixtures.temporaryURL("truncated-padding.flac")
        let file =
            FLACBlock.marker + FLACBlock.header(type: FLACBlock.padding, length: 16, last: true)
            + Data(count: 15)
        try file.write(to: destination)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: destination) } }

        #expect(throws: FormatError.corrupt("truncated FLAC metadata")) {
            _ = try FLACMetadata.tags(in: destination)
        }
        #expect(throws: FormatError.corrupt("truncated FLAC metadata")) {
            _ = try FLACMetadata.unpreservedStreams(in: destination)
        }
    }

    @Test func discardedStreamInfoMustBeValid() throws {
        let destination = ContainerFixtures.temporaryURL("invalid-stream-info.flac")
        let file =
            FLACBlock.marker
            + FLACBlock.header(type: FLACBlock.streamInfo, length: FLACBlock.streamInfoLength, last: true)
            + Data(count: FLACBlock.streamInfoLength)
        try file.write(to: destination)
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: destination) } }
        let expected = FormatError.corrupt(String(localized: "Audio sample rate out of range"))

        #expect(throws: expected) { _ = try FLACMetadata.tags(in: destination) }
        #expect(throws: expected) { _ = try FLACMetadata.unpreservedStreams(in: destination) }
    }
}
