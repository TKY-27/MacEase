import Darwin
import Foundation
import ImageIO
import MenuCatalog
import os

/// Prefix, date, base, number, suffix.
public struct RenameRules: Codable, Hashable, Sendable {
    public enum DateSource: String, Codable, CaseIterable, Sendable {
        case creation
        case exif
    }

    public struct Numbering: Codable, Hashable, Sendable {
        public var start: Int
        public var step: Int
        public var digits: Int

        public init(start: Int, step: Int, digits: Int) {
            self.start = start
            self.step = step
            self.digits = digits
        }
    }

    private static let separator = " "
    private static let exifDateLength = 10

    public var prefix: String
    public var suffix: String
    public var find: String
    public var replacement: String
    public var numbering: Numbering?
    public var date: DateSource?

    public init(
        prefix: String = "",
        suffix: String = "",
        find: String = "",
        replacement: String = "",
        numbering: Numbering? = nil,
        date: DateSource? = nil
    ) {
        self.prefix = prefix
        self.suffix = suffix
        self.find = find
        self.replacement = replacement
        self.numbering = numbering
        self.date = date
    }

    /// One folder means its visible children.
    public static func targets(for selection: [URL]) throws -> [URL] {
        guard selection.count == 1, let folder = selection.first else { return selection }
        return try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
        .map { folder.appending(path: $0.lastPathComponent) }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    public static func targets(for selection: [URL], settings: FolderSettings) throws -> [URL] {
        let filter = FolderFilter(settings: settings, scope: .rename)
        // Selected links are never traversed.
        if selection.count == 1, let root = selection.first,
            try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
        {
            return []
        }
        if selection.count == 1, let root = selection.first,
            try FolderWalk.isPlainFolder(root), filter.excludesFolderOrAncestor(root)
        {
            return []
        }
        return try targets(for: selection).filter { url in
            let isFolder = try FolderWalk.isPlainFolder(url)
            return !filter.excludesFolderOrAncestor(isFolder ? url : url.deletingLastPathComponent())
                && !filter.excludes(url, isFolder: isFolder)
        }
    }

    /// Resolves collisions so applying matches exactly.
    public func plans(for targets: [URL]) throws -> [RenamePlan] {
        if Self.nestedTarget(in: targets) != nil { throw EngineError.nestedRenameTargets }
        var takenByFolder: [URL: (caseSensitive: Bool, names: Set<String>)] = [:]
        var plans: [RenamePlan] = []
        for (index, url) in targets.enumerated() {
            let folder = url.deletingLastPathComponent()
            let caseSensitive =
                try takenByFolder[folder]?.caseSensitive
                ?? (folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                    .volumeSupportsCaseSensitiveNames == true)
            func key(_ name: String) -> String { caseSensitive ? name : Self.key(name) }
            var taken =
                try takenByFolder[folder]?.names
                ?? Set(FileManager.default.contentsOfDirectory(atPath: folder.path).map(key))
            let ownKey = key(url.lastPathComponent)
            let values = try ContentSniffer.inputValues(url)
            let isFolder = values.isDirectory == true && values.isPackage != true
            let proposed = try newName(
                for: url, index: index, isFolder: isFolder,
                dateText: date.map { try dateText(for: url, source: $0) })
            let name = AvailableName.available(proposed, isDirectory: isFolder) { candidate in
                let candidateKey = key(candidate)
                return candidateKey != ownKey && taken.contains(candidateKey)
            }
            taken.insert(key(name))
            takenByFolder[folder] = (caseSensitive, taken)
            let stamp = FileStamp(fileStatus: try OrganizationSafety.metadata(url), includingIdentity: true)
            plans.append(RenamePlan(url: url, newName: name, sourceStamp: stamp))
        }
        return plans
    }

    // Case-insensitive volumes also normalize names.
    static func key(_ name: String) -> String {
        name.decomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: nil)
    }

    static func nestedTarget(in urls: [URL]) -> URL? {
        guard urls.count > 1 else { return nil }
        let parents = Set(urls.map { $0.deletingLastPathComponent() })
        guard parents.count > 1 else { return nil }
        var ancestors = Set<String>()
        for parent in parents {
            for path in [parent.standardizedFileURL, parent.resolvingSymlinksInPath()] {
                var current = path
                while current.path != "/", ancestors.insert(current.path).inserted {
                    current.deleteLastPathComponent()
                }
            }
        }
        return urls.first {
            ancestors.contains($0.standardizedFileURL.path) || ancestors.contains($0.resolvingSymlinksInPath().path)
        }
    }

    fileprivate func newName(for url: URL, index: Int, isFolder: Bool, dateText: String?) throws -> String {
        let original = url.lastPathComponent
        let pathExtension = isFolder ? "" : (original as NSString).pathExtension
        var base = isFolder ? original : (original as NSString).deletingPathExtension
        if !find.isEmpty { base = base.replacingOccurrences(of: find, with: replacement) }
        let parts = [
            dateText, base, try numbering.map { try number($0, index: index) },
        ]
        let stem = prefix + parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: Self.separator) + suffix
        guard !stem.isEmpty else { throw EngineError.invalidInput(.malformed(original)) }
        return pathExtension.isEmpty ? stem : "\(stem).\(pathExtension)"
    }

    private func number(_ numbering: Numbering, index: Int) throws -> String {
        guard (0...Int(NAME_MAX)).contains(numbering.digits) else {
            throw EngineError.invalidInput(.malformed("Digits"))
        }
        let value = try Self.value(start: numbering.start, step: numbering.step, index: index)
        return String(format: "%0\(numbering.digits)ld", value)
    }

    private func dateText(for url: URL, source: DateSource) throws -> String {
        if source == .exif, let exif = Self.exifDate(of: url) { return exif }
        // Files without EXIF use their creation date.
        guard let created = try url.resourceValues(forKeys: [.creationDateKey]).creationDate else {
            throw EngineError.decodeFailed("creation date")
        }
        return Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(created)
    }

    fileprivate static func exifDate(of url: URL) -> String? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
            let original = exif[kCGImagePropertyExifDateTimeOriginal] as? String,
            original.count >= exifDateLength
        else { return nil }
        return original.prefix(exifDateLength).replacingOccurrences(of: ":", with: "-")
    }
}

extension RenameRules {
    fileprivate static func value(start: Int, step: Int, index: Int) throws -> Int {
        let (offset, productOverflow) = index.multipliedReportingOverflow(by: step)
        let (value, sumOverflow) = start.addingReportingOverflow(offset)
        guard index >= 0, !productOverflow, !sumOverflow else {
            throw EngineError.invalidInput(.malformed("Sequence overflow"))
        }
        return value
    }

    public struct Sequence: Equatable, Sendable {
        public enum Style: Sendable { case numeric, lowercase, uppercase }
        public enum Padding: Hashable, Sendable { case none, automatic, fixed(Int) }

        public var style: Style = .numeric
        public var start = 1
        public var step = 1
        public var padding: Padding = .none
        public var prefix = ""
        public var separator = ""

        public init() {}

        func stem(index: Int, count: Int) throws -> String {
            guard index >= 0, index < count else { throw EngineError.invalidInput(.malformed("Sequence index")) }
            let label: String
            switch style {
            case .numeric:
                guard (0...999_999).contains(start), (1...1_000).contains(step) else {
                    throw EngineError.invalidInput(.malformed("Sequence range"))
                }
                let value = try RenameRules.value(start: start, step: step, index: index)
                let width: Int
                switch padding {
                case .none: width = 1
                case .automatic: width = String(try RenameRules.value(start: start, step: step, index: count - 1)).count
                case .fixed(let digits):
                    guard (2...10).contains(digits) else { throw EngineError.invalidInput(.malformed("Digits")) }
                    width = digits
                }
                let number = String(value)
                label = String(repeating: "0", count: max(0, width - number.count)) + number
            case .lowercase, .uppercase:
                let first = UInt8(ascii: style == .lowercase ? "a" : "A")
                var position = index
                var letters: [UInt8] = []
                repeat {
                    letters.append(first + UInt8(position % 26))
                    position = position / 26 - 1
                } while position >= 0
                label = String(decoding: letters.reversed(), as: UTF8.self)
            }
            return prefix.isEmpty ? label : prefix + separator + label
        }
    }
}

public struct DownloadedRenameTarget: Sendable, Equatable {
    public let primary: URL
    public let sidecars: [URL]
    public let stamps: [URL: FileStamp]
    fileprivate let subtitleSuffix: String?

    public init(
        primary: URL, sidecars: [URL] = [], stamps: [URL: FileStamp] = [:], selection: MediaDownloadSelection? = nil
    ) {
        self.primary = primary
        self.sidecars = sidecars
        self.stamps = stamps
        subtitleSuffix = sidecars.count == 1 ? selection?.subtitleSuffix : nil
    }
}

public enum RenameScope: Sendable, Equatable {
    case contents(URL)
    case folders([URL])
    case downloadedItems([DownloadedRenameTarget])

    fileprivate var isDownload: Bool {
        if case .downloadedItems = self { return true }
        return false
    }

    public init(selection: [URL]) {
        if selection.count == 1, let folder = selection.first {
            self = .contents(folder)
        } else {
            self = .folders(selection)
        }
    }
}

public struct RenamePreview: Sendable {
    public let plans: [RenamePlan]
    public let changes: [SequentialRename]
    public let changedCount: Int
    public let excluded: Int
    public let collisions: Set<URL>
    public var canRun: Bool { !changes.isEmpty && collisions.isEmpty }
}

public struct RenameInventory: Sendable {
    public enum Order: Sendable { case downloadOrder, name, modified, created, size }
    public enum Filter: Hashable, Sendable { case all, kind(FileKind), fileExtension(String) }

    private struct SortKey: Equatable, Sendable {
        let order: Order
        let descending: Bool
        let includeFolders: Bool
        let filter: Filter
    }

    private struct Sidecar: Sendable {
        let url: URL
        let stamp: FileStamp
        let suffix: String
    }

    private struct Entry: Sendable {
        let url: URL
        let isFolder: Bool
        let stamp: FileStamp
        let created: Date?
        let kind: FileKind?
        let fileExtension: String
        let sidecars: [Sidecar]
        let companionGroupID: UUID?
    }

    private struct Directory: Sendable {
        let identity: OrganizationIdentity
        let caseSensitive: Bool
        let names: Set<String>

        func key(_ name: String) -> String {
            caseSensitive ? name : RenameRules.key(name)
        }
    }

    public let scope: RenameScope
    public let total: Int
    public let kinds: [FileKind]
    public let extensions: [String]
    private let entries: [Entry]
    private let directories: [URL: Directory]
    private var photoDates: [URL: String]?
    private let sortCache = OSAllocatedUnfairLock<(key: SortKey, indices: [Int])?>(initialState: nil)

    public init(scope: RenameScope, settings: FolderSettings) throws {
        self.scope = scope
        let filter = FolderFilter(settings: settings, scope: .rename)
        let urls: [URL]
        var parents: [URL: Directory] = [:]
        let keys: Set<URLResourceKey> = [.isHiddenKey, .isPackageKey, .creationDateKey]
        var prefetched: [String: URLResourceValues] = [:]
        let selectedFolders: Bool
        func directory(_ folder: URL, prefetch: Bool = false) throws -> Directory {
            guard folder.isFileURL else { throw EngineError.invalidInput(.unsupportedFileType) }
            let identity = try OrganizationIdentity(of: folder, directory: true)
            let properties = try folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey, .isPackageKey])
            guard properties.isPackage != true, !FileKind.isPackageExtension(folder.pathExtension) else {
                throw EngineError.invalidInput(.unsupportedFileType)
            }
            let names: Set<String>
            if prefetch {
                let children = try FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: Array(keys), options: [])
                var listing = Set<String>()
                for child in children {
                    try Task.checkCancellation()
                    let name = child.lastPathComponent
                    listing.insert(name)
                    prefetched[name] = try? child.resourceValues(forKeys: keys)
                }
                names = listing
            } else {
                names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
            }
            return Directory(
                identity: identity, caseSensitive: properties.volumeSupportsCaseSensitiveNames == true,
                names: names)
        }
        switch scope {
        case .contents(let root):
            selectedFolders = false
            if filter.excludesFolderOrAncestor(root) {
                urls = []
            } else {
                let contents = try directory(root, prefetch: true)
                parents[URL(fileURLWithPath: root.path, isDirectory: true)] = contents
                urls = contents.names.map { root.appending(path: $0, directoryHint: .notDirectory) }
            }
        case .folders(let selection):
            selectedFolders = true
            urls = selection
        case .downloadedItems(let targets):
            selectedFolders = false
            urls = targets.map(\.primary)
        }
        total = urls.count
        var candidates: [Entry] = []
        var seen = Set<String>()
        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            guard url.isFileURL, url.path != "/", !seen.contains(url.path),
                scope.isDownload || !url.lastPathComponent.hasPrefix(".")
            else { continue }
            var status = stat()
            guard lstat(url.path, &status) == 0 else {
                if errno == ENOENT || errno == ENOTDIR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            let isFolder = status.st_mode & S_IFMT == S_IFDIR
            let stamp = FileStamp(fileStatus: status, includingIdentity: true)
            let parent = url.deletingLastPathComponent()
            let source: URL
            let created: Date?
            var sidecars: [Sidecar] = []
            if case .downloadedItems(let targets) = scope {
                let target = targets[index]
                guard status.st_mode & S_IFMT == S_IFREG, let expected = target.stamps[target.primary],
                    stamp.hasSameIdentity(as: expected), stamp == expected
                else { continue }
                source = url
                created = try source.resourceValues(forKeys: [.creationDateKey]).creationDate
                let stem = AvailableName.split(url.lastPathComponent).base
                for companion in target.sidecars {
                    let name = companion.lastPathComponent
                    guard companion.isFileURL, companion.deletingLastPathComponent() == parent,
                        companion.path != url.path, !seen.contains(companion.path),
                        target.subtitleSuffix != nil || name.hasPrefix(stem + "."),
                        let metadata = try? OrganizationSafety.metadata(companion), metadata.st_mode & S_IFMT == S_IFREG
                    else { continue }
                    let saved = FileStamp(fileStatus: metadata, includingIdentity: true)
                    guard let expected = target.stamps[companion], saved.hasSameIdentity(as: expected),
                        saved == expected
                    else { continue }
                    seen.insert(companion.path)
                    let suffix = target.subtitleSuffix ?? String(name.dropFirst(stem.count))
                    sidecars.append(Sidecar(url: companion, stamp: saved, suffix: suffix))
                }
            } else {
                guard isFolder || (!selectedFolders && status.st_mode & S_IFMT == S_IFREG),
                    !FileKind.isPackageExtension(url.pathExtension),
                    !filter.excludes(url, isFolder: isFolder)
                else { continue }
                if selectedFolders, filter.excludesFolderOrAncestor(parent) { continue }
                source = parent.appending(
                    path: url.lastPathComponent, directoryHint: isFolder ? .isDirectory : .notDirectory)
                let properties = try prefetched[url.lastPathComponent] ?? source.resourceValues(forKeys: keys)
                guard properties.isHidden != true, properties.isPackage != true else { continue }
                created = properties.creationDate
            }
            let classification = FileKind.classify(fileURL: source)
            guard scope.isDownload || !classification.format.hasSuffix(".split") else { continue }
            seen.insert(url.path)
            if parents[parent] == nil { parents[parent] = try directory(parent) }
            let suffix = isFolder ? "" : AvailableName.split(source.lastPathComponent).pathExtension.lowercased()
            let kind = suffix.hasPrefix("tar.") ? FileKind.archive : classification.kind
            candidates.append(
                Entry(
                    url: source, isFolder: isFolder, stamp: stamp,
                    created: created, kind: isFolder ? nil : kind, fileExtension: suffix,
                    sidecars: sidecars, companionGroupID: sidecars.isEmpty ? nil : UUID()))
        }
        for (parent, contents) in parents where !contents.identity.matches(parent, directory: true) {
            throw FileCommitter.Failure.changedSinceScan
        }
        if selectedFolders, RenameRules.nestedTarget(in: candidates.map(\.url)) != nil {
            throw EngineError.nestedRenameTargets
        }
        entries = candidates
        directories = parents
        let known = Set(candidates.compactMap(\.kind))
        kinds = [.video, .image, .audio, .pdf, .document, .text, .archive].filter(known.contains)
        extensions = Set(candidates.map(\.fileExtension)).filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public mutating func loadPhotoDates() throws {
        guard photoDates == nil else { return }
        var dates: [URL: String] = [:]
        for entry in entries where !entry.isFolder {
            try Task.checkCancellation()
            let parent = entry.url.deletingLastPathComponent()
            guard directories[parent]?.identity.matches(parent, directory: true) == true,
                entry.stamp.matchesRenameSource(entry.url)
            else { throw FileCommitter.Failure.changedSinceScan }
            dates[entry.url] = RenameRules.exifDate(of: entry.url)
        }
        photoDates = dates
    }

    private func sortedIndices(for key: SortKey) throws -> [Int] {
        if let cached = sortCache.withLock({ $0 }), cached.key == key { return cached.indices }
        var indices = entries.indices.filter { index in
            if case .folders = scope { return true }
            let entry = entries[index]
            guard key.includeFolders || !entry.isFolder else { return false }
            switch key.filter {
            case .all: return true
            case .kind(let kind): return entry.kind == kind
            case .fileExtension(let suffix): return entry.fileExtension == suffix
            }
        }
        if key.order == .downloadOrder {
            guard scope.isDownload else { throw EngineError.invalidInput(.unsupportedFileType) }
            if key.descending { indices.reverse() }
        } else {
            indices.sort { left, right in
                let lhs = entries[left]
                let rhs = entries[right]
                func precedes<T: Comparable>(_ a: T?, _ b: T?) -> Bool? {
                    guard a != b else { return nil }
                    guard let a else { return false }
                    guard let b else { return true }
                    return key.descending ? a > b : a < b
                }
                let primary: Bool?
                switch key.order {
                case .name, .downloadOrder: primary = nil
                case .created: primary = precedes(lhs.created, rhs.created)
                case .modified: primary = precedes(lhs.stamp.modified, rhs.stamp.modified)
                case .size: primary = precedes(lhs.stamp.size, rhs.stamp.size)
                }
                if let primary { return primary }
                let result = lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent)
                if result == .orderedSame { return lhs.url.path.utf8.lexicographicallyPrecedes(rhs.url.path.utf8) }
                return result == (key.order == .name && key.descending ? .orderedDescending : .orderedAscending)
            }
        }
        sortCache.withLock { [indices] in $0 = (key, indices) }
        return indices
    }

    public func preview(
        rules: RenameRules = RenameRules(), sequence: RenameRules.Sequence? = nil, order: Order? = nil,
        descending: Bool = false, includeFolders: Bool = false, filter: Filter = .all
    ) throws -> RenamePreview {
        let targets = try sortedIndices(
            for: SortKey(
                order: order ?? (scope.isDownload ? .downloadOrder : .name), descending: descending,
                includeFolders: includeFolders, filter: filter))
        let exact = sequence != nil || scope.isDownload
        var plans: [RenamePlan] = []
        var changes: [SequentialRename] = []
        var changedCount = 0
        var collisions = Set<URL>()
        var occupied: [URL: Set<String>] = [:]
        var reserved: [URL: [String: URL]] = [:]
        for (parent, contents) in directories {
            occupied[parent] = Set(contents.names.map(contents.key))
        }
        if exact {
            for position in targets {
                let entry = entries[position]
                let folder = entry.url.deletingLastPathComponent()
                if let contents = directories[folder] {
                    occupied[folder]?.remove(contents.key(entry.url.lastPathComponent))
                    for sidecar in entry.sidecars {
                        occupied[folder]?.remove(contents.key(sidecar.url.lastPathComponent))
                    }
                }
            }
        }
        for (index, position) in targets.enumerated() {
            try Task.checkCancellation()
            let entry = entries[position]
            let source = entry.url
            let parent = source.deletingLastPathComponent()
            guard let contents = directories[parent] else { throw FileCommitter.Failure.changedSinceScan }
            let name: String
            if let sequence {
                let stem = try sequence.stem(index: index, count: targets.count)
                let suffix = entry.isFolder ? "" : AvailableName.split(source.lastPathComponent).pathExtension
                name = suffix.isEmpty ? stem : stem + "." + suffix
            } else {
                var dateText: String?
                if let date = rules.date {
                    if date == .exif { dateText = photoDates?[source] }
                    if dateText == nil {
                        guard let created = entry.created else { throw EngineError.decodeFailed("creation date") }
                        dateText = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().format(created)
                    }
                }
                let proposed = try rules.newName(
                    for: source, index: index, isFolder: entry.isFolder, dateText: dateText)
                if exact {
                    name = proposed
                } else {
                    let ownKey = contents.key(source.lastPathComponent)
                    name = AvailableName.available(proposed, isDirectory: entry.isFolder) { candidate in
                        let key = contents.key(candidate)
                        return key != ownKey && occupied[parent]?.contains(key) == true
                    }
                    occupied[parent, default: []].insert(contents.key(name))
                }
            }
            var unchanged: [URL: FileStamp] = [:]
            func addChange(_ url: URL, to destination: String, stamp: FileStamp) throws {
                guard AvailableName.checkedName(destination), destination.utf8.count <= Int(NAME_MAX) else {
                    throw EngineError.invalidInput(.malformed(destination))
                }
                if exact {
                    let key = contents.key(destination)
                    if occupied[parent]?.contains(key) == true { collisions.insert(source) }
                    if let other = reserved[parent, default: [:]].updateValue(source, forKey: key) {
                        collisions.insert(other)
                        collisions.insert(source)
                    }
                }
                guard url.lastPathComponent != destination else {
                    if entry.companionGroupID != nil { unchanged[url] = stamp }
                    return
                }
                changes.append(
                    SequentialRename(
                        source: url, destinationName: destination, sourceStamp: stamp,
                        parentIdentity: contents.identity, companionGroupID: entry.companionGroupID))
            }
            plans.append(RenamePlan(url: source, newName: name, sourceStamp: entry.stamp))
            let previousCount = changes.count
            try addChange(source, to: name, stamp: entry.stamp)
            if changes.count > previousCount { changedCount += 1 }
            if !entry.sidecars.isEmpty {
                let stem = AvailableName.split(name).base
                for sidecar in entry.sidecars {
                    try addChange(sidecar.url, to: stem + sidecar.suffix, stamp: sidecar.stamp)
                }
                if !unchanged.isEmpty, changes.count > previousCount {
                    changes[previousCount].unchangedCompanions = unchanged
                }
            }
        }
        return RenamePreview(
            plans: plans, changes: changes, changedCount: changedCount, excluded: total - plans.count,
            collisions: collisions)
    }
}
