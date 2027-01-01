import Foundation

public enum RequestPath {
    public static func isValid(_ path: String) -> Bool {
        let utf8 = path.utf8
        guard let first = utf8.first, first == UInt8(ascii: "/") else { return false }
        var componentLength = 0
        var dotCount = 0
        for byte in utf8 {
            if byte == 0 { return false }
            if byte == UInt8(ascii: "/") {
                if componentLength > 0 && componentLength <= 2 && dotCount == componentLength { return false }
                componentLength = 0
                dotCount = 0
            } else {
                componentLength += 1
                if byte == UInt8(ascii: ".") { dotCount += 1 }
            }
        }
        if componentLength > 0 && componentLength <= 2 && dotCount == componentLength { return false }
        return true
    }

    public static func normalized(_ path: String) -> String? {
        let utf8 = path.utf8
        guard let first = utf8.first, first == UInt8(ascii: "/") else { return nil }
        var componentLength = 0
        var dotCount = 0
        var previousWasSlash = false
        var needsRewrite = false
        for byte in utf8 {
            if byte == 0 { return nil }
            if byte == UInt8(ascii: "/") {
                if previousWasSlash { needsRewrite = true }
                if componentLength > 0 && componentLength <= 2 && dotCount == componentLength { return nil }
                componentLength = 0
                dotCount = 0
                previousWasSlash = true
            } else {
                componentLength += 1
                if byte == UInt8(ascii: ".") { dotCount += 1 }
                previousWasSlash = false
            }
        }
        if componentLength > 0 && componentLength <= 2 && dotCount == componentLength { return nil }
        if !needsRewrite && (!previousWasSlash || utf8.count == 1) { return path }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        return components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    public static func fileURL(for path: String) -> URL? {
        normalized(path).map { URL(fileURLWithPath: $0) }
    }
}

public struct RunRequest: Equatable, Sendable {
    public static let host = "run"

    public let catalogVersion: String
    public let entryIndex: Int
    public let token: String
    public let paths: [String]

    public init(catalogVersion: String, entryIndex: Int, token: String, paths: [String]) {
        self.catalogVersion = catalogVersion
        self.entryIndex = entryIndex
        self.token = token
        self.paths = paths
    }

    public func url(scheme: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = Self.host
        components.queryItems =
            [
                URLQueryItem(name: "v", value: catalogVersion),
                URLQueryItem(name: "e", value: String(entryIndex)),
                URLQueryItem(name: "t", value: token),
            ] + paths.map { URLQueryItem(name: "path", value: $0) }
        return components.url
    }

    public init(url: URL, scheme: String) throws(RunRequestError) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.scheme?.lowercased() == scheme.lowercased(),
            components.host?.lowercased() == Self.host
        else { throw .notARunRequest }
        let items = components.queryItems ?? []
        var version: String?
        var token: String?
        var entryText: String?
        var versionCount = 0
        var tokenCount = 0
        var entryCount = 0
        var paths: [String] = []
        paths.reserveCapacity(max(0, items.count - 3))
        for item in items {
            switch item.name {
            case "v":
                if let value = item.value {
                    versionCount += 1
                    version = value
                }
            case "t":
                if let value = item.value {
                    tokenCount += 1
                    token = value
                }
            case "e":
                if let value = item.value {
                    entryCount += 1
                    entryText = value
                }
            case "path":
                guard let value = item.value, RequestPath.isValid(value) else { throw .invalidPaths }
                paths.append(value)
            default:
                break
            }
        }
        guard versionCount == 1, let version else { throw .missingField("v") }
        guard tokenCount == 1, let token else { throw .missingField("t") }
        guard entryCount == 1, let entryText, let index = Int(entryText), index >= 0 else { throw .missingField("e") }
        guard !paths.isEmpty else { throw .invalidPaths }
        self.init(catalogVersion: version, entryIndex: index, token: token, paths: paths)
    }
}

/// Ties item tags to their menu's file.
public struct MenuBuilds: Sendable {
    /// Finder round-trips tags; stay within 31 bits.
    public static let tagLimit = Int(Int32.max)
    static let retainedCount = 8

    public enum SelectionMode: Sendable { case items, container }

    public func selectionMode(tag: Int) -> SelectionMode? {
        builds.first(where: { $0.tags.contains(tag) })?.selectionMode
    }

    public func activatesHost(tag: Int) -> Bool {
        guard let build = builds.first(where: { $0.tags.contains(tag) }) else { return false }
        let index = tag - build.tags.lowerBound
        return build.file.entries.indices.contains(index) && build.file.entries[index].op == .folderDownloadMedia
    }

    private struct Build {
        let tags: Range<Int>
        let file: MenuFile
        let selectionMode: SelectionMode
    }

    private var builds: [Build] = []
    private var nextTag: Int

    /// Random starts separate restarted extensions' tags.
    public init(firstTag: Int = Int.random(in: 1...tagLimit / 2)) {
        nextTag = firstTag
    }

    /// Entry zero's tag, or nil when exhausted.
    public mutating func record(_ file: MenuFile, selectionMode: SelectionMode = .items) -> Int? {
        let count = file.entries.count + file.commandActions.count
        guard count <= Self.tagLimit - nextTag else { return nil }
        guard count > 0 else { return nextTag }
        let tags = nextTag..<nextTag + count
        nextTag = tags.upperBound
        builds.append(Build(tags: tags, file: file, selectionMode: selectionMode))
        if builds.count > Self.retainedCount { builds.removeFirst() }
        return tags.lowerBound
    }

    /// Nil once newer menus replaced the build.
    public func request(tag: Int, paths: [String]) -> RunRequest? {
        guard let build = builds.first(where: { $0.tags.contains(tag) }),
            tag - build.tags.lowerBound < build.file.entries.count
        else { return nil }
        return RunRequest(
            catalogVersion: build.file.catalogVersion, entryIndex: tag - build.tags.lowerBound,
            token: build.file.token, paths: paths)
    }

    public func commandTag(_ action: MenuCommandAction, firstTag: Int) -> Int? {
        guard let build = builds.first(where: { $0.tags.lowerBound == firstTag }),
            let index = build.file.commandActions.firstIndex(of: action)
        else { return nil }
        return firstTag + build.file.entries.count + index
    }

    public func commandRequest(tag: Int, paths: @autoclosure () -> [String]) -> HostCommandRequest? {
        guard let build = builds.first(where: { $0.tags.contains(tag) }) else { return nil }
        let index = tag - build.tags.lowerBound - build.file.entries.count
        guard build.file.commandActions.indices.contains(index) else { return nil }
        let action = build.file.commandActions[index]
        return HostCommandRequest(
            action: action,
            catalogVersion: build.file.catalogVersion, token: build.file.token,
            paths: action.command.requiresSelection ? paths() : [])
    }
}

public enum RunRequestError: Error, Equatable, Sendable {
    case notARunRequest
    case missingField(String)
    case invalidPaths
}
