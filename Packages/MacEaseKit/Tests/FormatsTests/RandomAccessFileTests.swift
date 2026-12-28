import Foundation
import Testing

@testable import Formats

@Suite struct RandomAccessFileTests {
    @Test func singleBytesCrossWindowsAndSeekBackward() throws {
        let url = ContainerFixtures.temporaryURL("window.bin")
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: url) } }
        let boundary = 1 << 20
        var payload = Data(repeating: 0x51, count: boundary + 3)
        payload[0] = 0x12
        payload[boundary - 1] = 0x34
        payload[boundary] = 0x56
        payload[boundary + 2] = 0x78
        try payload.write(to: url)
        let reader = try RandomAccessFile(url: url)

        for offset in [0, 1, boundary - 1, boundary, boundary + 2, boundary + 1, boundary - 1, 0] {
            #expect(try reader.byte(at: Int64(offset)) == payload[offset])
        }
        for offset in [-1, reader.size, Int64.max] {
            #expect(throws: FormatError.corrupt("read past the end of the file")) {
                _ = try reader.byte(at: offset)
            }
            #expect(throws: FormatError.corrupt("read past the end of the file")) {
                _ = try reader.bytes(at: offset, count: 1)
            }
        }
        #expect(throws: FormatError.corrupt("read past the end of the file")) {
            _ = try reader.bytes(at: 1, count: .max)
        }
    }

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
            _ = try reader.byte(at: Int64(count - 1))
        }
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
