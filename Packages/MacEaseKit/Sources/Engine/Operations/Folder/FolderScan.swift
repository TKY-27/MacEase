import Darwin
import Foundation
import MenuCatalog

public struct SizedFile: Codable, Hashable, Sendable {
    public let url: URL
    public let bytes: Int64
}

struct WalkedEntry {
    let path: String
    let parentPath: String
    let name: String
    let size: Int64
    let device: UInt64
    let inode: UInt64
    let isRegular: Bool
    let isFolder: Bool
    let isHidden: Bool
    let inHiddenBranch: Bool
    let excluded: Bool
    let depth: Int
}

enum FolderWalk {
    static let folderKeys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]

    static func readError(code: Int32, path: String) -> CocoaError {
        let cocoaCode: CocoaError.Code =
            switch code {
            case EACCES, EPERM: .fileReadNoPermission
            case ENOENT: .fileReadNoSuchFile
            default: .fileReadUnknown
            }
        return CocoaError(
            cocoaCode,
            userInfo: [
                NSFilePathErrorKey: path,
                NSUnderlyingErrorKey: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO),
            ])
    }

    /// Packages and links count as files.
    static func isPlainFolder(_ url: URL) throws -> Bool {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            throw readError(code: errno, path: url.path)
        }
        guard metadata.st_mode & S_IFMT == S_IFDIR else { return false }
        return try !isPackageDirectory(path: url.path, name: url.lastPathComponent)
    }

    static func isPackageDirectory(path: String, name: String) throws -> Bool {
        let utf8 = name.utf8
        guard let dot = utf8.lastIndex(of: UInt8(ascii: ".")), dot > utf8.startIndex else { return false }
        let extStart = utf8.index(after: dot)
        guard extStart < utf8.endIndex else { return false }
        let ext = String(decoding: utf8[extStart...], as: UTF8.self).lowercased()
        if FileKind.isPackageExtension(ext) { return true }
        return try URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isPackageKey]).isPackage
            == true
    }

    /// URLs keep the caller's path form.
    static func regularFiles(
        in folders: [URL],
        excluding exclusions: FolderFilter,
        options: FileManager.DirectoryEnumerationOptions
    ) throws -> [SizedFile] {
        var files: [SizedFile] = []
        var seen = Set<String>()
        let skipsHidden = options.contains(.skipsHiddenFiles)
        for folder in folders where !exclusions.excludesFolderOrAncestor(folder) {
            try walkPOSIX(
                folder, excluding: exclusions, skipsHidden: skipsHidden
            ) { entry in
                guard !entry.excluded, entry.isRegular, seen.insert(entry.path).inserted else { return }
                files.append(SizedFile(url: URL(fileURLWithPath: entry.path, isDirectory: false), bytes: entry.size))
            }
        }
        return files
    }

    /// Single-stat POSIX walk without ObjC URL overhead.
    static func walkPOSIX(
        _ root: URL, excluding exclusions: FolderFilter, skipsHidden: Bool,
        visit: (WalkedEntry) throws -> Void
    ) throws {
        var rootPath = root.path
        while rootPath.count > 1, rootPath.hasSuffix("/") { rootPath.removeLast() }
        try walkDirectory(
            path: rootPath, depth: 1, inHiddenBranch: false,
            excluding: exclusions, skipsHidden: skipsHidden, visit: visit)
    }

    private static func walkDirectory(
        path: String, depth: Int, inHiddenBranch: Bool,
        excluding exclusions: FolderFilter, skipsHidden: Bool,
        visit: (WalkedEntry) throws -> Void
    ) throws {
        try Task.checkCancellation()
        guard let dir = opendir(path) else {
            throw readError(code: errno, path: path)
        }
        let dirFD = dirfd(dir)
        var subdirectories: [(path: String, hidden: Bool)] = []
        defer { closedir(dir) }
        let prefix = path == "/" ? "/" : path + "/"
        while true {
            errno = 0
            guard let rawEntry = readdir(dir) else {
                if errno != 0 { throw readError(code: errno, path: path) }
                break
            }
            try Task.checkCancellation()
            let name = withUnsafePointer(to: &rawEntry.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(rawEntry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            var metadata = stat()
            guard fstatat(dirFD, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw readError(code: errno, path: prefix + name)
            }
            let isHidden = name.utf8.first == UInt8(ascii: ".") || (metadata.st_flags & UInt32(UF_HIDDEN)) != 0
            if skipsHidden && isHidden { continue }
            let fileType = metadata.st_mode & S_IFMT
            let isDir = fileType == S_IFDIR
            let isRegular = fileType == S_IFREG
            let childPath = prefix + name
            let isFolder = isDir ? (try !isPackageDirectory(path: childPath, name: name)) : false
            let excluded = exclusions.excludes(name: name, isFolder: isFolder)
            let entry = WalkedEntry(
                path: childPath,
                parentPath: path,
                name: name,
                size: metadata.st_size,
                device: UInt64(UInt32(bitPattern: metadata.st_dev)),
                inode: metadata.st_ino,
                isRegular: isRegular,
                isFolder: isFolder,
                isHidden: isHidden,
                inHiddenBranch: inHiddenBranch || isHidden,
                excluded: excluded,
                depth: depth)
            try visit(entry)
            if isFolder && !excluded {
                subdirectories.append((childPath, inHiddenBranch || isHidden))
            }
        }
        for child in subdirectories {
            try walkDirectory(
                path: child.path, depth: depth + 1, inHiddenBranch: child.hidden,
                excluding: exclusions, skipsHidden: skipsHidden, visit: visit)
        }
    }
}

public struct DuplicateGroup: Codable, Hashable, Sendable {
    public let bytesPerFile: Int64
    /// Sorted by path.
    public let files: [URL]

    public var reclaimableBytes: Int64 { bytesPerFile * Int64(files.count - 1) }
}

public enum DuplicateScanner {
    /// Size, SHA-256, then bytes; biggest savings first.
    public static func groups(
        in folders: [URL],
        settings: FolderSettings,
        progress: (Double) -> Void
    ) throws -> [DuplicateGroup] {
        try groups(in: folders, settings: settings, scope: .duplicates, progress: progress)
    }

    static func groups(
        in folders: [URL], settings: FolderSettings, scope: FolderExclusionScope, progress: (Double) -> Void
    ) throws -> [DuplicateGroup] {
        guard settings.duplicateMinimumBytes >= 0 else {
            throw EngineError.invalidInput(.malformed("duplicate minimum bytes"))
        }
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if settings.duplicatesIgnoreHidden { options.insert(.skipsHiddenFiles) }
        let files = try FolderWalk.regularFiles(
            in: folders, excluding: FolderFilter(settings: settings, scope: scope), options: options)
        return try groups(files: files, settings: settings, progress: progress)
    }

    static func groups(files: [SizedFile], settings: FolderSettings, progress: (Double) -> Void) throws
        -> [DuplicateGroup]
    {
        guard settings.duplicateMinimumBytes >= 0 else {
            throw EngineError.invalidInput(.malformed("duplicate minimum bytes"))
        }
        let filtered = files.filter {
            $0.bytes >= settings.duplicateMinimumBytes && (!settings.duplicatesIgnoreEmpty || $0.bytes > 0)
        }
        var grouped: [CandidateKey: [SizedFile]] = [:]
        grouped.reserveCapacity(filtered.count)
        for file in filtered {
            let second: Int64?
            if settings.duplicatesMatchModificationSecond {
                var metadata = stat()
                guard lstat(file.url.path, &metadata) == 0 else {
                    throw EngineError.decodeFailed("modification date")
                }
                second = Int64(metadata.st_mtimespec.tv_sec)
            } else {
                second = nil
            }
            let key = CandidateKey(
                bytes: file.bytes,
                name: settings.duplicatesMatchNames ? file.url.lastPathComponent.lowercased() : nil,
                second: second)
            grouped[key, default: []].append(file)
        }
        let candidates = grouped.values.filter { $0.count > 1 }
        let total = Double(max(1, candidates.joined().reduce(Int64(0)) { $0 + $1.bytes }))
        var processedBytes: Int64 = 0
        var groups: [DuplicateGroup] = []
        for sameSize in candidates {
            var byDigest: [String: [URL]] = [:]
            let bySample = try Dictionary(grouping: sameSize, by: sample)
            // Short reads leave the group ambiguous.
            let survivors =
                bySample.keys.contains(nil) ? sameSize : bySample.values.filter { $0.count > 1 }.flatMap { $0 }
            if survivors.count < sameSize.count {
                processedBytes += Int64(sameSize.count - survivors.count) * sameSize[0].bytes
                progress(Double(processedBytes) / total)
            }
            for file in survivors {
                let digest = try Checksum.digest(of: file.url, algorithm: .sha256) { fraction in
                    progress((Double(processedBytes) + fraction * Double(file.bytes)) / total)
                }
                processedBytes += file.bytes
                byDigest[digest, default: []].append(file.url)
            }
            for sameDigest in byDigest.values where sameDigest.count > 1 {
                for identical in try byteIdenticalSets(sameDigest) {
                    groups.append(DuplicateGroup(bytesPerFile: sameSize[0].bytes, files: identical))
                }
            }
        }
        return groups.sorted { ($0.reclaimableBytes, $1.files[0].path) > ($1.reclaimableBytes, $0.files[0].path) }
    }

    private static let sampleWidth = 64

    /// Single-fd POSIX pread avoids FileHandle allocations.
    private static func sample(_ file: SizedFile) throws -> Int? {
        try Task.checkCancellation()
        guard file.bytes > 0 else { return nil }
        let fd = open(file.url.path, O_RDONLY)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        let width = Int64(sampleWidth)
        let small = file.bytes <= 3 * width
        let length = small ? Int(file.bytes) : sampleWidth
        let slices = small ? 1 : 3
        let middle = (file.bytes - width) / 2
        let tail = file.bytes - width
        return try withUnsafeTemporaryAllocation(byteCount: length * slices, alignment: 8) { raw in
            guard let base = raw.baseAddress else { return nil }
            var totalRead = 0
            for index in 0..<slices {
                let offset: Int64 = index == 0 ? 0 : (index == 1 ? middle : tail)
                var got = 0
                while got < length {
                    let count = pread(fd, base.advanced(by: totalRead + got), length - got, off_t(offset + Int64(got)))
                    if count == 0 { return nil }
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    got += count
                }
                totalRead += length
            }
            var fingerprint = Hasher()
            fingerprint.combine(bytes: UnsafeRawBufferPointer(start: base, count: totalRead))
            return fingerprint.finalize()
        }
    }

    private struct CandidateKey: Hashable {
        let bytes: Int64
        let name: String?
        let second: Int64?
    }

    private static func byteIdenticalSets(_ urls: [URL]) throws -> [[URL]] {
        var remaining = urls.sorted { $0.path < $1.path }
        var sets: [[URL]] = []
        while let first = remaining.first {
            try Task.checkCancellation()
            var identical: [URL] = []
            var different: [URL] = []
            for url in remaining {
                if try url == first || StreamingText.equalContents(first, url) {
                    identical.append(url)
                } else {
                    different.append(url)
                }
            }
            remaining = different
            if identical.count > 1 { sets.append(identical) }
        }
        return sets
    }
}

public enum EmptyFolderScanner {
    static let finderMetadataName = ".DS_Store"

    /// Outermost empty folders, sorted by path.
    public static func folders(in roots: [URL], settings: FolderSettings, progress: (Double) -> Void) throws -> [URL] {
        try folders(in: roots, settings: settings, scope: .empty, progress: progress)
    }

    static func folders(
        in roots: [URL], settings: FolderSettings, scope: FolderExclusionScope, progress: (Double) -> Void
    ) throws -> [URL] {
        var found: [URL] = []
        let filter = FolderFilter(settings: settings, scope: scope)
        for (index, root) in roots.enumerated() {
            if !filter.excludesFolderOrAncestor(root) {
                var rootPath = root.path
                while rootPath.count > 1, rootPath.hasSuffix("/") { rootPath.removeLast() }
                _ = try visit(rootPath, settings: settings, filter: filter, isRoot: true, found: &found)
            }
            progress(Double(index + 1) / Double(roots.count))
        }
        return found.sorted { $0.path < $1.path }
    }

    static func isEmpty(_ folder: URL, settings: FolderSettings) throws -> Bool {
        var ignored: [URL] = []
        let filter = FolderFilter(settings: settings, scope: .empty)
        if filter.excludesFolderOrAncestor(folder) { return false }
        var path = folder.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return try visit(path, settings: settings, filter: filter, isRoot: false, found: &ignored)
    }

    private static func visit(
        _ folderPath: String, settings: FolderSettings, filter: FolderFilter, isRoot: Bool, found: inout [URL]
    ) throws -> Bool {
        try Task.checkCancellation()
        guard let dir = opendir(folderPath) else {
            throw FolderWalk.readError(code: errno, path: folderPath)
        }
        let dirFD = dirfd(dir)
        var empty = true
        var emptyChildren: [URL] = []
        var childDirs: [String] = []
        let prefix = folderPath == "/" ? "/" : folderPath + "/"
        do {
            while true {
                errno = 0
                guard let rawEntry = readdir(dir) else {
                    if errno != 0 { throw FolderWalk.readError(code: errno, path: folderPath) }
                    break
                }
                let name = withUnsafePointer(to: &rawEntry.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(rawEntry.pointee.d_namlen) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }
                var metadata = stat()
                guard fstatat(dirFD, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw FolderWalk.readError(code: errno, path: prefix + name)
                }
                let fileType = metadata.st_mode & S_IFMT
                let childPath = prefix + name
                let isFolder =
                    fileType == S_IFDIR ? (try !FolderWalk.isPackageDirectory(path: childPath, name: name)) : false
                if isFolder && !filter.excludes(name: name, isFolder: true) {
                    childDirs.append(childPath)
                } else {
                    let isRegular = fileType == S_IFREG
                    if !(settings.emptyIgnoresDSStore && name == finderMetadataName && isRegular
                        && !filter.excludes(name: name, isFolder: false))
                    {
                        empty = false
                    }
                }
            }
            closedir(dir)
        } catch {
            closedir(dir)
            throw error
        }
        childDirs.sort()
        for childPath in childDirs {
            if try visit(childPath, settings: settings, filter: filter, isRoot: false, found: &found) {
                emptyChildren.append(URL(fileURLWithPath: childPath, isDirectory: true))
            } else {
                empty = false
            }
        }
        if !empty || isRoot { found += emptyChildren }
        return empty
    }
}
