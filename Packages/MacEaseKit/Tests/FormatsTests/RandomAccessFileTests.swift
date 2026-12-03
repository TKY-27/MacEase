import Foundation
import Testing

@testable import Formats

@Suite struct RandomAccessFileTests {
    @Test(arguments: [1 << 20, (1 << 20) + 1])
    func truncatedReadIsRejected(count: Int) throws {
        let url = ContainerFixtures.temporaryURL("truncated-read.bin")
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        try Data(repeating: 0x51, count: count).write(to: url)
        let reader = try RandomAccessFile(url: url)
        let writer = try FileHandle(forWritingTo: url)
        defer { #expect(throws: Never.self) { try writer.close() } }
        try writer.truncate(atOffset: UInt64(count - 1))

        #expect(throws: FormatError.corrupt("short read")) {
            _ = try reader.bytes(at: 0, count: count)
        }
    }

    @Test(arguments: [1 << 20, (1 << 20) + 1])
    func completeReadPreservesBytes(count: Int) throws {
        let url = ContainerFixtures.temporaryURL("complete-read.bin")
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        let prefix = Data([0x12, 0x34])
        let payload = Data(repeating: 0x51, count: count)
        try (prefix + payload).write(to: url)
        let reader = try RandomAccessFile(url: url)

        #expect(try reader.bytes(at: Int64(prefix.count), count: count) == Array(payload))
        #expect(try reader.bytes(at: 0, count: prefix.count) == Array(prefix))
    }
}
