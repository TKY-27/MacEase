import Darwin
import Foundation

public enum FolderExclusionScope: CaseIterable, Sendable {
    case all
    case duplicates
    case empty
    case tree
    case analyze
    case rename
}

public struct FolderFilter: Sendable {
    private let literalFolderNames: Set<String>
    private let folderPatterns: [String]
    private let filePatterns: [String]
    private let extensionPatterns: [String]

    public init(settings: FolderSettings, scope: FolderExclusionScope) {
        let specific: FolderExclusions
        switch scope {
        case .all: specific = FolderExclusions()
        case .duplicates: specific = settings.duplicateExclusions
        case .empty: specific = settings.emptyExclusions
        case .tree: specific = settings.treeExclusions
        case .analyze: specific = settings.analyzeExclusions
        case .rename: specific = settings.renameExclusions
        }
        literalFolderNames = Set(settings.excludedNames.map { $0.lowercased() })
        folderPatterns = Self.patterns(settings.scanExclusions.folders) + Self.patterns(specific.folders)
        filePatterns = Self.patterns(settings.scanExclusions.files) + Self.patterns(specific.files)
        extensionPatterns = (Self.patterns(settings.scanExclusions.extensions) + Self.patterns(specific.extensions))
            .map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
    }

    init(folderNames: Set<String>) {
        literalFolderNames = Set(folderNames.map { $0.lowercased() })
        folderPatterns = []
        filePatterns = []
        extensionPatterns = []
    }

    public func excludes(_ url: URL, isFolder: Bool) -> Bool {
        excludes(name: url.lastPathComponent, isFolder: isFolder)
    }

    func excludes(name rawName: String, isFolder: Bool) -> Bool {
        if isFolder {
            guard !literalFolderNames.isEmpty || !folderPatterns.isEmpty else { return false }
            let name = rawName.lowercased()
            return literalFolderNames.contains(name) || folderPatterns.contains { Self.matches($0, name) }
        }
        guard !filePatterns.isEmpty || !extensionPatterns.isEmpty else { return false }
        let name = rawName.lowercased()
        if filePatterns.contains(where: { Self.matches($0, name) }) { return true }
        guard !extensionPatterns.isEmpty else { return false }
        let pathExtension = (name as NSString).pathExtension
        return extensionPatterns.contains { Self.matches($0, pathExtension) }
    }

    public func excludesFolderOrAncestor(_ folder: URL) -> Bool {
        for candidate in [folder.standardizedFileURL, folder.resolvingSymlinksInPath().standardizedFileURL] {
            var current = candidate
            while current.pathComponents.count > 1 {
                if excludes(current, isFolder: true) { return true }
                current = current.deletingLastPathComponent()
            }
        }
        return false
    }

    private static func patterns(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == ";" || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    private static func matches(_ pattern: String, _ name: String) -> Bool {
        fnmatch(pattern, name, 0) == 0
    }
}
