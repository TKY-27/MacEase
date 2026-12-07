import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct FolderInventoryTests {
    @Test func sharedWalkMatchesSeparateScans() throws {
        let root = try TestTemporaryFolders.makeFolder().standardizedFileURL.resolvingSymlinksInPath()
        var random = SeededRandom(seed: 0xF01D)
        var tree = [
            "nested/empty/leaf/": "", "nested/junk/.DS_Store": "metadata", "pkg/App.app/Contents/file": "keep",
            "blocked/node_modules/": "", "links/target": "twin", "links/copy": "twin", ".secret/sub/a": "twin",
            "visible/.hidden": "twin", ".empty/leaf/": "", "excluded/a.bak": "twin",
        ]
        for index in 0..<100 {
            let folder = Int.random(in: 0..<16, using: &random)
            tree["group\(folder)/set\(index % 3)/\(index).txt"] = String(Int.random(in: 0..<9, using: &random))
        }
        try makeTree(tree, in: root)
        try FileManager.default.linkItem(at: root.appending(path: "links/target"), to: root.appending(path: "alias"))
        try FileManager.default.createSymbolicLink(
            atPath: root.appending(path: "symlink").path, withDestinationPath: "nested")
        let flagged = root.appending(path: "group0")
        var attributes = URLResourceValues()
        attributes.isHidden = true
        var hidden = flagged
        try hidden.setResourceValues(attributes)
        for ignoreHidden in [false, true] {
            for ignoreMetadata in [false, true] {
                var settings = FolderSettings()
                settings.duplicatesIgnoreHidden = ignoreHidden
                settings.emptyIgnoresDSStore = ignoreMetadata
                settings.analyzeExclusions.extensions = "bak"
                let actual = try FolderAnalysis.scan(root, settings: settings) { _ in }
                let filter = FolderFilter(settings: settings, scope: .analyze)
                let walked = try FolderWalk.regularFiles(
                    in: [root], excluding: filter, options: [.skipsPackageDescendants])
                var seen = Set<UInt64>()
                func inode(_ url: URL) throws -> UInt64 {
                    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    return try #require(attributes[.systemFileNumber] as? NSNumber).uint64Value
                }
                let distinct = try walked.sorted { $0.url.path < $1.url.path }.filter {
                    try seen.insert(inode($0.url)).inserted
                }
                let groups = try DuplicateScanner.groups(in: [root], settings: settings, scope: .analyze) { _ in }
                let expected = try groups.compactMap { group -> DuplicateGroup? in
                    var identities = Set<UInt64>()
                    let files = try group.files.filter { try identities.insert(inode($0)).inserted }
                    return files.count > 1 ? DuplicateGroup(bytesPerFile: group.bytesPerFile, files: files) : nil
                }
                #expect(actual.duplicateGroups == expected)
                #expect(actual.fileCount == distinct.count)
                #expect(actual.totalBytes == distinct.reduce(0) { $0 + $1.bytes })
                let largest = distinct.sorted { ($0.bytes, $1.url.path) > ($1.bytes, $0.url.path) }
                #expect(actual.largestFiles == Array(largest.prefix(FolderAnalysis.largestFileCount)))
                let types = Dictionary(grouping: distinct) { $0.url.pathExtension.lowercased() }
                #expect(actual.sizeByType.count == types.count)
                for total in actual.sizeByType {
                    let files = try #require(types[total.pathExtension])
                    #expect(total.fileCount == files.count && total.bytes == files.reduce(0) { $0 + $1.bytes })
                }
                let empty = try EmptyFolderScanner.folders(in: [root], settings: settings, scope: .analyze) { _ in }
                #expect(actual.emptyFolders == empty)
            }
        }
    }

    @Test func unreadableFolderFailsAnalysis() throws {
        let root = try TestTemporaryFolders.makeFolder()
        try makeTree(["unreadable/a": "protected"], in: root)
        let path = root.appending(path: "unreadable").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        defer {
            #expect(throws: Never.self) {
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
            }
        }
        #expect(throws: CocoaError.self) {
            try EmptyFolderScanner.folders(in: [root], settings: FolderSettings()) { _ in }
        }
        #expect(throws: CocoaError.self) { try FolderAnalysis.scan(root, settings: FolderSettings()) { _ in } }
    }
}
