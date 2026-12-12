import Darwin
import Foundation

public struct FolderAnalysis: Codable, Hashable, Sendable {
    public struct Root: Codable, Hashable, Sendable {
        public let requested: URL
        public let canonical: URL
        public let coveredBy: URL?

        var relationship: String {
            if let coveredBy { return "covered by \(coveredBy.path)" }
            if requested.standardizedFileURL != canonical { return "alias of \(canonical.path)" }
            return "scanned"
        }
    }

    public enum ScanError: Error {
        case noRoots
        case notFileURL(URL)
        case notFolder(URL)
        case missingFileIdentity(URL)
    }

    private struct FileIdentity: Hashable {
        let volume: UInt64
        let number: UInt64
    }

    public struct TypeTotal: Codable, Hashable, Sendable {
        /// Lowercased; empty for files without one.
        public let pathExtension: String
        public let fileCount: Int
        public let bytes: Int64
    }

    public static let largestFileCount = 50
    private static let hashingShare = 0.9

    public let folder: URL
    public let roots: [Root]
    public let totalBytes: Int64
    public let fileCount: Int
    public let largestFiles: [SizedFile]
    /// Largest share first.
    public let sizeByType: [TypeTotal]
    public let duplicateGroups: [DuplicateGroup]
    public let emptyFolders: [URL]

    public static func scan(_ folder: URL, settings: FolderSettings, progress: (Double) -> Void) throws
        -> FolderAnalysis
    {
        try scan([folder], settings: settings, progress: progress)
    }

    public static func scan(_ requestedRoots: [URL], settings: FolderSettings, progress: (Double) -> Void) throws
        -> FolderAnalysis
    {
        guard let folder = requestedRoots.first else { throw ScanError.noRoots }
        for root in requestedRoots where !root.isFileURL { throw ScanError.notFileURL(root) }
        let canonicalRoots = requestedRoots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
        for root in canonicalRoots {
            guard try FolderWalk.isPlainFolder(root) else { throw ScanError.notFolder(root) }
        }
        let rootIdentities = try canonicalRoots.map(fileIdentity)
        let representatives = canonicalRoots.indices.filter { rootIdentities.firstIndex(of: rootIdentities[$0]) == $0 }
        var parentIdentities: [Set<FileIdentity>] = []
        for root in canonicalRoots {
            parentIdentities.append(try ancestorIdentities(of: root))
        }
        let scannedIndices = representatives.filter { index in
            !representatives.contains { other in
                other != index
                    && (isDescendant(canonicalRoots[index], of: canonicalRoots[other])
                        || parentIdentities[index].contains(rootIdentities[other]))
            }
        }
        let scanned = scannedIndices.map { canonicalRoots[$0] }
        let roots = requestedRoots.enumerated().map { index, requested in
            let canonical = canonicalRoots[index]
            let covering = scannedIndices.first { selected in
                selected != index
                    && (rootIdentities[selected] == rootIdentities[index]
                        || isDescendant(canonical, of: canonicalRoots[selected])
                        || parentIdentities[index].contains(rootIdentities[selected]))
            }
            return Root(
                requested: requested, canonical: canonical, coveredBy: covering.map { canonicalRoots[$0] })
        }
        let filter = FolderFilter(settings: settings, scope: .analyze)
        var walked: [(file: SizedFile, identity: FileIdentity)] = []
        var candidates: [SizedFile] = []
        var directories: [(path: String, parent: String, identity: FileIdentity)] = []
        var occupied = Set<String>()
        var identityByPath: [String: FileIdentity] = [:]
        for root in scanned where !filter.excludesFolderOrAncestor(root) {
            try FolderWalk.walkPOSIX(root, excluding: filter, skipsHidden: false) { entry in
                let id = FileIdentity(volume: entry.device, number: entry.inode)
                if entry.isFolder && !entry.excluded {
                    directories.append((entry.path, entry.parentPath, id))
                    return
                }
                if entry.excluded || !entry.isRegular || !settings.emptyIgnoresDSStore
                    || entry.name != EmptyFolderScanner.finderMetadataName
                {
                    occupied.insert(entry.parentPath)
                }
                guard !entry.excluded, entry.isRegular else { return }
                let file = SizedFile(url: URL(fileURLWithPath: entry.path, isDirectory: false), bytes: entry.size)
                walked.append((file, id))
                identityByPath[entry.path] = id
                if !settings.duplicatesIgnoreHidden || !entry.inHiddenBranch {
                    candidates.append(file)
                }
            }
        }
        for directory in directories.reversed() where occupied.contains(directory.path) {
            occupied.insert(directory.parent)
        }
        let rootPaths = Set(
            scanned.map { url -> String in
                var p = url.path
                while p.count > 1, p.hasSuffix("/") { p.removeLast() }
                return p
            })
        let walkedEmpty = directories.filter {
            !occupied.contains($0.path) && (rootPaths.contains($0.parent) || occupied.contains($0.parent))
        }.sorted { $0.path < $1.path }

        walked.sort { $0.file.url.path < $1.file.url.path }
        var seen = Set<FileIdentity>()
        seen.reserveCapacity(walked.count)
        var files: [SizedFile] = []
        files.reserveCapacity(walked.count)
        var typeStats: [String: (count: Int, bytes: Int64)] = [:]
        var totalBytes: Int64 = 0
        for item in walked {
            if seen.insert(item.identity).inserted {
                files.append(item.file)
                totalBytes += item.file.bytes
                let ext = lowercaseExtension(of: item.file.url.path)
                var stat = typeStats[ext] ?? (0, 0)
                stat.count += 1
                stat.bytes += item.file.bytes
                typeStats[ext] = stat
            }
        }
        let byType = typeStats.map {
            TypeTotal(pathExtension: $0.key, fileCount: $0.value.count, bytes: $0.value.bytes)
        }
        let rawDuplicates = try DuplicateScanner.groups(files: candidates, settings: settings) {
            progress($0 * hashingShare)
        }
        var duplicates: [DuplicateGroup] = []
        for group in rawDuplicates {
            var groupIdentities = Set<FileIdentity>()
            var distinct: [URL] = []
            for url in group.files {
                try Task.checkCancellation()
                let id = try identityByPath[url.path] ?? fileIdentity(of: url)
                if groupIdentities.insert(id).inserted { distinct.append(url) }
            }
            if distinct.count > 1 {
                duplicates.append(DuplicateGroup(bytesPerFile: group.bytesPerFile, files: distinct))
            }
        }
        var seenEmpty = Set<FileIdentity>()
        var empty: [URL] = []
        empty.reserveCapacity(walkedEmpty.count)
        for directory in walkedEmpty {
            if seenEmpty.insert(directory.identity).inserted {
                empty.append(URL(fileURLWithPath: directory.path, isDirectory: true))
            }
        }
        progress(1)
        return FolderAnalysis(
            folder: folder, roots: roots,
            totalBytes: totalBytes,
            fileCount: files.count,
            largestFiles: Array(
                files.sorted { ($0.bytes, $1.url.path) > ($1.bytes, $0.url.path) }.prefix(largestFileCount)),
            sizeByType: byType.sorted { ($0.bytes, $0.pathExtension) > ($1.bytes, $0.pathExtension) },
            duplicateGroups: duplicates,
            emptyFolders: empty
        )
    }

    private static func lowercaseExtension(of path: String) -> String {
        let utf8 = path.utf8
        var idx = utf8.endIndex
        var lastDot: String.UTF8View.Index?
        while idx > utf8.startIndex {
            let prev = utf8.index(before: idx)
            let byte = utf8[prev]
            if byte == UInt8(ascii: "/") { break }
            if byte == UInt8(ascii: "."), lastDot == nil { lastDot = prev }
            idx = prev
        }
        guard let dot = lastDot, dot > idx else { return "" }
        let extStart = utf8.index(after: dot)
        guard extStart < utf8.endIndex else { return "" }
        return String(decoding: utf8[extStart...], as: UTF8.self).lowercased()
    }

    private static func fileIdentity(of url: URL) throws -> FileIdentity {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return FileIdentity(volume: UInt64(UInt32(bitPattern: metadata.st_dev)), number: metadata.st_ino)
    }

    private static func ancestorIdentities(of url: URL) throws -> Set<FileIdentity> {
        var identities = Set<FileIdentity>()
        var current = url
        while current.pathComponents.count > 1 {
            try Task.checkCancellation()
            let parent = current.deletingLastPathComponent().standardizedFileURL
            identities.insert(try fileIdentity(of: parent))
            current = parent
        }
        return identities
    }

    static func isDescendant(_ candidate: URL, of ancestor: URL) -> Bool {
        let candidateParts = candidate.pathComponents
        let ancestorParts = ancestor.pathComponents
        return candidateParts.count > ancestorParts.count && candidateParts.starts(with: ancestorParts)
    }

    public var markdown: String {
        let reclaimable = duplicateGroups.reduce(0) { $0 + $1.reclaimableBytes }
        var lines = [
            "# \(folder.lastPathComponent)", "",
            "- Total size: \(Self.size(totalBytes))",
            "- Files: \(fileCount)",
            "- Duplicate groups: \(duplicateGroups.count) (\(Self.size(reclaimable)) reclaimable)",
            "- Empty folders: \(emptyFolders.count)", "",
            "## Roots", "",
        ]
        lines += roots.map { root in
            "- \(Self.cell(root.requested.path)) (\(Self.cell(root.relationship)))"
        }
        lines += [
            "", "## Largest files", "",
            "| File | Size |",
            "| --- | ---: |",
        ]
        lines += largestFiles.map { "| \(Self.cell(relativePath($0.url))) | \(Self.size($0.bytes)) |" }
        lines += ["", "## Size by type", "", "| Type | Files | Size |", "| --- | ---: | ---: |"]
        lines += sizeByType.map { "| \(Self.cell($0.pathExtension)) | \($0.fileCount) | \(Self.size($0.bytes)) |" }
        return lines.joined(separator: "\n") + "\n"
    }

    func relativePath(_ url: URL) -> String {
        guard let root = roots.first(where: { $0.coveredBy == nil && Self.isDescendant(url, of: $0.canonical) })
        else { return url.path }
        let relative = url.pathComponents.dropFirst(root.canonical.pathComponents.count).joined(separator: "/")
        return roots.count == 1 ? relative : root.requested.path + "/" + relative
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    private static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "|", with: "\\|")
    }
}
