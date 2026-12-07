import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct DuplicateSampleTests {
    @Test func samplesMatchFullHashAndByteComparison() throws {
        let root = try TestTemporaryFolders.makeFolder()
        var random = SeededRandom(seed: 0xD091)
        var urls: [URL] = []
        for size in [0, 1, 127, 192, 193, 4096, 16384] {
            var contents = Data(repeating: 0, count: size)
            for index in 0..<12 {
                if size > 0, !index.isMultiple(of: 3) {
                    contents[Int.random(in: 0..<size, using: &random)] = UInt8.random(in: 1...255, using: &random)
                }
                let url = root.appending(path: "\(size)-\(index)")
                try contents.write(to: url)
                urls.append(url)
            }
        }
        var settings = FolderSettings()
        settings.duplicatesIgnoreEmpty = false
        let actual = try DuplicateScanner.groups(in: [root], settings: settings) { _ in }
        let byDigest = try Dictionary(grouping: urls) { try Checksum.digest(of: $0, algorithm: .sha256) { _ in } }
        let expected = byDigest.values.filter { group in
            group.count > 1
                && group.dropFirst().allSatisfy {
                    FileManager.default.contentsEqual(atPath: group[0].path, andPath: $0.path)
                }
        }.map { $0.map(\.path).sorted() }
        #expect(Set(actual.map { $0.files.map(\.path) }) == Set(expected))
    }

    @Test func changingASurvivorDuringHashingDoesNotReportFalseDuplicates() throws {
        let root = try TestTemporaryFolders.makeFolder()
        let urls = ["a", "b"].map { root.appending(path: $0) }
        let original = Data(repeating: 0, count: 2 << 20)
        for url in urls { try original.write(to: url) }
        var edited = false
        var writeError: Error?
        let groups = try DuplicateScanner.groups(in: [root], settings: FolderSettings()) { fraction in
            guard !edited, fraction > 0 else { return }
            edited = true
            do {
                var different = original
                different[original.count / 4] = 1
                try different.write(to: urls[0], options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let writeError { throw writeError }
        #expect(edited)
        #expect(groups.isEmpty)
    }
}
