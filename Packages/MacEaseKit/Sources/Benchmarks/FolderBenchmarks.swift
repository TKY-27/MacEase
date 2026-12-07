import Engine
import Foundation

func benchmarkDuplicateSamples() throws {
    for large in [false, true] {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let count = large ? 50 : 1_000
        let size = large ? 4 << 20 : 128
        for index in 0..<count {
            var bytes = Data(repeating: 0, count: size)
            if index > 1 {
                let offset = [0, size / 2, size - 2][index % 3]
                bytes[offset] = UInt8(truncatingIfNeeded: index)
                bytes[offset + 1] = UInt8(index >> 8)
            }
            try bytes.write(to: root.appending(path: String(index)))
        }
        for _ in 0..<5 {
            let start = ContinuousClock.now
            let groups = try DuplicateScanner.groups(in: [root], settings: FolderSettings()) { _ in }
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            guard groups.count == 1, groups.first?.files.count == 2 else {
                throw BenchError(description: "Unexpected duplicate groups")
            }
            print("folder.duplicateSamples files=\(count) bytes=\(size) seconds=\(seconds)")
        }
    }
}
