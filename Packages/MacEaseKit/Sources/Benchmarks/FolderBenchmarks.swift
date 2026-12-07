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

func benchmarkFolderAnalysis() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    for index in 0..<100 {
        let subtree = root.appending(path: "group-\(index)")
        try FileManager.default.createDirectory(
            at: subtree.appending(path: "empty/leaf"), withIntermediateDirectories: true)
        for child in 0..<10 {
            try Data("\(index)-\(child)".utf8).write(to: subtree.appending(path: "file-\(child).txt"))
        }
    }
    for _ in 0..<5 {
        let start = ContinuousClock.now
        let report = try FolderAnalysis.scan(root, settings: FolderSettings()) { _ in }
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        guard report.fileCount == 1_000, report.emptyFolders.count == 100, report.duplicateGroups.isEmpty else {
            throw BenchError(description: "Unexpected folder analysis")
        }
        print("folder.analysis files=1000 seconds=\(seconds)")
    }
}
