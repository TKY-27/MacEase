import CryptoKit
import Foundation

public enum MenuPlacement: String, Codable, Sendable {
    case finder, primary, more
}

public struct MenuEntry: Codable, Hashable, Sendable {
    public static let customPreset = "custom"

    public let op: OperationID
    public let preset: String?
    public let kind: FileKind
    public let path: [String]
    public let separatorBefore: Bool
    public let operationSeparatorBefore: Bool
    public let targetBytes: Int64?
    public let resizeValue: Int?
    public let parameterVersion: String?
    public let minimumSelection: Int
    public let maximumSelection: Int?
    public let sourceFormats: Set<String>?
    public let targetFormat: String?
    public let requiresSingleSourceFormat: Bool
    public let rotationDegrees: Double?
    public let frameRate: Int?
    public let targetLoudness: Double?
    public let groupID: String?
    public let placement: MenuPlacement

    public init(
        op: OperationID, preset: String?, path: [String], separatorBefore: Bool = false,
        operationSeparatorBefore: Bool = false, targetBytes: Int64? = nil, resizeValue: Int? = nil,
        parameterVersion: String? = nil,
        rotationDegrees: Double? = nil, frameRate: Int? = nil, targetLoudness: Double? = nil,
        groupID: String? = nil, placement: MenuPlacement? = nil
    ) {
        self.groupID = groupID
        self.placement = placement ?? op.defaultMenuPlacement
        self.op = op
        self.preset = preset
        self.kind = op.kind
        self.path = path
        self.separatorBefore = separatorBefore
        self.operationSeparatorBefore = operationSeparatorBefore
        self.targetBytes = targetBytes
        self.resizeValue = resizeValue
        self.parameterVersion = parameterVersion
        self.minimumSelection = op.minimumSelection
        self.maximumSelection = preset == "choose-frame" ? 1 : op.maximumSelection
        self.requiresSingleSourceFormat = op == .textConvert
        self.rotationDegrees = rotationDegrees
        self.frameRate = frameRate
        self.targetLoudness = targetLoudness
        switch op {
        case .imageJoin:
            self.sourceFormats = Set(FileKind.image.pathExtensions.map(FileKind.canonicalFormat))
                .subtracting(["gif", "apng", "webp", "heics", "ico", "icns", "svg"])
        case .imageFrames: self.sourceFormats = ["gif", "apng", "webp", "heics"]
        case .archiveBrowse: self.sourceFormats = ["zip"]
        case .archiveExtract: self.sourceFormats = ["rar"]
        case .archiveHatchExtract:
            self.sourceFormats = ["zip", "7z", "tar", "tar.gz", "zip.split", "7z.split", "tar.gz.split"]
        case .imageHDRToSDR: self.sourceFormats = ["heic", "jpeg", "avif", "jxl", "png"]
        case .videoHDRToSDR: self.sourceFormats = ["mov", "mp4", "m4v"]
        case .imageConvert where !["png", "jpeg", "tiff"].contains(preset):
            self.sourceFormats = FileKind.imageConversionSources
        case .documentConvert:
            switch preset {
            case "pdf": self.sourceFormats = nil
            case "txt": self.sourceFormats = ["docx", "pptx", "odt", "rtf", "rtfd"]
            case "csv", "tsv": self.sourceFormats = ["xlsx"]
            default: self.sourceFormats = ["docx", "pptx"]
            }
        case .textJSON: self.sourceFormats = ["json"]
        case .textConvert:
            self.sourceFormats = preset.flatMap { preset in
                guard preset != "txt", let source = preset.split(separator: "-").first else { return nil }
                return [String(source)]
            }
        default: self.sourceFormats = nil
        }
        switch op {
        case .imageConvert, .videoConvert:
            self.targetFormat = preset.map(FileKind.canonicalFormat)
        case .audioConvert:
            self.targetFormat = preset.flatMap {
                $0.hasPrefix("m4a-") || $0.hasPrefix("caf-") ? nil : FileKind.canonicalFormat($0)
            }
        case .textConvert: self.targetFormat = preset == "txt" ? "txt" : nil
        default: self.targetFormat = nil
        }
    }

    public var resolvedGroupID: String { groupID ?? op.menuGroupID(preset: preset) }

    public var isCustom: Bool { preset == Self.customPreset }
}

public struct KindTitle: Codable, Hashable, Sendable {
    public let title: String

    public init(title: String) {
        self.title = title
    }
}

public struct MenuCommandLeaf: Codable, Hashable, Sendable {
    public let preset: String
    public let title: String

    public init(preset: String, title: String) {
        self.preset = preset
        self.title = title
    }
}

public struct MenuCommandAction: Hashable, Sendable {
    public let command: HostCommand
    public let preset: String?

    public init(command: HostCommand, preset: String? = nil) {
        self.command = command
        self.preset = preset
    }
}

/// A Commands scope row, in display order.
public struct MenuCommandItem: Codable, Hashable, Sendable {
    public let group: MenuGroupID
    public let title: String
    public let placement: MenuPlacement
    public let leaves: [MenuCommandLeaf]?

    public init(group: MenuGroupID, title: String, placement: MenuPlacement, leaves: [MenuCommandLeaf]? = nil) {
        self.leaves = leaves
        self.group = group
        self.title = title
        self.placement = placement
    }

    public var command: HostCommand? { HostCommand(group: group) }
}

/// Entries arrive in display order.
public struct MenuFile: Codable, Equatable, Sendable {
    public static let currentSchema = 4

    public let schema: Int
    public let catalogVersion: String
    public let token: String
    public let hostAvailable: Bool
    public let entries: [MenuEntry]
    public let kinds: [String: KindTitle]
    public let moreTitle: String?
    public let developerTitle: String?
    public let commands: [MenuCommandItem]
    public var commandActions: [MenuCommandAction] {
        commands.flatMap { row -> [MenuCommandAction] in
            guard let command = row.command else { return [] }
            return row.leaves.map { $0.map { MenuCommandAction(command: command, preset: $0.preset) } }
                ?? [MenuCommandAction(command: command)]
        }
    }

    public var monitoredDirectoryPaths: [String]?

    public init(
        token: String, hostAvailable: Bool, entries: [MenuEntry], kinds: [FileKind: String], moreTitle: String? = nil,
        developerTitle: String? = nil, commands: [MenuCommandItem] = []
    ) {
        self.schema = Self.currentSchema
        self.moreTitle = moreTitle
        self.developerTitle = developerTitle
        self.commands = commands
        self.catalogVersion = Self.version(
            of: entries, moreTitle: moreTitle, developerTitle: developerTitle, commands: commands)
        self.token = token
        self.hostAvailable = hostAvailable
        self.entries = entries
        self.kinds = Dictionary(uniqueKeysWithValues: kinds.map { ($0.key.rawValue, KindTitle(title: $0.value)) })
    }

    public static func version(
        of entries: [MenuEntry], moreTitle: String? = nil, developerTitle: String? = nil,
        commands: [MenuCommandItem] = []
    ) -> String {
        var hash = CanonicalHash()
        hash.add(count: entries.count)
        for entry in entries {
            hash.add(entry.op.rawValue, entry.preset, entry.kind.rawValue)
            hash.add(list: entry.path)
            hash.add(String(entry.separatorBefore), String(entry.operationSeparatorBefore))
            hash.add(entry.targetBytes.map { String($0) }, entry.resizeValue.map { String($0) })
            hash.add(entry.parameterVersion, String(entry.minimumSelection))
            hash.add(entry.maximumSelection.map { String($0) })
            hash.add(list: entry.sourceFormats?.sorted())
            hash.add(entry.targetFormat, String(entry.requiresSingleSourceFormat))
            hash.add(entry.rotationDegrees.map { String($0) }, entry.frameRate.map { String($0) })
            hash.add(entry.targetLoudness.map { String($0) })
            hash.add(entry.groupID, entry.placement.rawValue)
        }
        hash.add(moreTitle)
        if let developerTitle { hash.add("developer", developerTitle) }
        hash.add(count: commands.count)
        for item in commands {
            hash.add(item.group.rawValue, item.title, item.placement.rawValue)
        }
        if commands.contains(where: { $0.leaves != nil }) {
            hash.add("commandLeaves")
            for row in commands {
                hash.add(count: row.leaves?.count ?? -1)
                for leaf in row.leaves ?? [] { hash.add(leaf.preset, leaf.title) }
            }
        }
        return hash.finalized
    }

    public func kindTitle(_ kind: FileKind) -> String {
        kinds[kind.rawValue]?.title ?? kind.rawValue
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public init(json: Data) throws {
        let decoder = JSONDecoder()
        let schema = try decoder.decode(MenuSchema.self, from: json).schema
        guard schema == Self.currentSchema else { throw MenuFileError.unsupportedSchema(schema) }
        let file = try decoder.decode(MenuFile.self, from: json)
        // Mismatched indices would run another operation.
        guard
            file.catalogVersion
                == Self.version(
                    of: file.entries, moreTitle: file.moreTitle, developerTitle: file.developerTitle,
                    commands: file.commands)
        else { throw MenuFileError.catalogMismatch }
        self = file
    }
}

/// Localized titles supplied by the host.
public struct MenuTitles: Sendable {
    public let operation: @Sendable (OperationID) -> String
    public let preset: @Sendable (OperationID, String) -> String
    public let kind: @Sendable (FileKind) -> String
    public let speechAvailable: Bool
    public let tgaAvailable: Bool

    public init(
        operation: @escaping @Sendable (OperationID) -> String,
        preset: @escaping @Sendable (OperationID, String) -> String,
        kind: @escaping @Sendable (FileKind) -> String,
        speechAvailable: Bool = true, tgaAvailable: Bool = true
    ) {
        self.operation = operation
        self.preset = preset
        self.kind = kind
        self.speechAvailable = speechAvailable
        self.tgaAvailable = tgaAvailable
    }
}

/// Length-prefixed, so titles cannot forge field boundaries.
private struct CanonicalHash {
    private static let absent = -1

    private var sha = SHA256()

    mutating func add(_ fields: String?...) {
        for field in fields {
            guard let field else {
                add(count: Self.absent)
                continue
            }
            let bytes = Data(field.utf8)
            add(count: bytes.count)
            sha.update(data: bytes)
        }
    }

    mutating func add(list: [String]?) {
        guard let list else { return add(count: Self.absent) }
        add(count: list.count)
        for field in list { add(field) }
    }

    mutating func add(count: Int) {
        withUnsafeBytes(of: Int64(count).bigEndian) { sha.update(bufferPointer: $0) }
    }

    var finalized: String { sha.finalize().hexEncoded }
}

public enum MenuFileError: Error, Equatable, Sendable {
    case unsupportedSchema(Int)
    case catalogMismatch
}

private struct MenuSchema: Decodable {
    let schema: Int
}

extension MenuFile {
    public init(
        token: String,
        hostAvailable: Bool,
        visibleOperations: [OperationID],
        titles: MenuTitles,
        hiddenEntries: Set<String> = [],
        extraRotationDegrees: Double? = nil,
        frameRates: [String: Int] = [:], loudnessTargets: [String: Double] = [:],
        sizeTargets: [String: Int64] = [:], resizeTargets: [String: Int] = [:], parameterVersion: String? = nil,
        arrangement: MenuArrangement = MenuArrangement(), moreTitle: String? = nil,
        developerTitle: String? = nil, moreFormatsTitle: String? = nil, commandTitles: [HostCommand: String] = [:],
        commandLeaves: [HostCommand: [MenuCommandLeaf]] = [:]
    ) {
        let catalog = MenuGroupCatalog.current
        let scopes = Dictionary(
            uniqueKeysWithValues: MenuScope.allCases.map { ($0, arrangement.resolved($0, catalog: catalog)) })
        let placed = Self.placedGroups(scopes.values, catalog: catalog)
        var groups: [String: [MenuEntry]] = [:]
        let visible = Set(visibleOperations)
        let animations: Set<OperationID> = [.videoToGIF, .videoToAnimatedWebP, .videoToAPNG]
        var hasAnimations = false
        var operationBoundaries: Set<FileKind> = []
        for op in OperationID.menuOrder {
            if op.startsGroup { operationBoundaries.insert(op.kind) }
            guard visible.contains(op) else { continue }
            if !titles.speechAvailable, op == .audioSubtitles || op == .videoSubtitles { continue }
            let parent = op.menuGroupOperation
            let opTitle = titles.operation(parent)
            var presetGroups = op.presetGroups
            if extraRotationDegrees != nil, op == .imageRotate || op == .videoRotate {
                presetGroups[0].append(OperationID.extraAnglePreset)
            }
            if op.offersCustom { presetGroups.append([MenuEntry.customPreset]) }
            if presetGroups.isEmpty {
                let groupID = op.menuGroupID(preset: nil)
                if !hiddenEntries.contains("\(op.rawValue)/"), let group = placed[groupID] {
                    let isSDR = op == .imageHDRToSDR || op == .videoHDRToSDR
                    let boundary = operationBoundaries.remove(op.kind) != nil
                    groups[groupID, default: []].append(
                        MenuEntry(
                            op: op, preset: nil, path: isSDR ? [opTitle, titles.operation(op)] : [opTitle],
                            separatorBefore: isSDR, operationSeparatorBefore: boundary && group.keepsClusters,
                            parameterVersion: parameterVersion, groupID: groupID, placement: group.placement))
                }
                continue
            }
            for (groupIndex, presets) in presetGroups.enumerated() {
                let presets = presets.filter {
                    !hiddenEntries.contains("\(op.rawValue)/\($0)")
                        && (op != .imageConvert || $0 != "tga" || titles.tgaAvailable)
                }
                for (presetIndex, preset) in presets.enumerated() {
                    let groupID = op.menuGroupID(preset: preset)
                    guard let group = placed[groupID] else { continue }
                    let leaf = titles.preset(op, preset)
                    let path: [String]
                    if op == .textJSON {
                        path = [leaf]
                    } else if let moreFormatsTitle, Self.secondaryFormats[op]?.contains(preset) == true {
                        path = [opTitle, moreFormatsTitle, leaf]
                    } else {
                        path = [opTitle, leaf]
                    }
                    let separated =
                        groupIndex > 0 || op == .imageFlip || op == .videoFlip
                        || (animations.contains(op) && !hasAnimations)
                    let boundary = operationBoundaries.remove(op.kind) != nil
                    groups[groupID, default: []].append(
                        MenuEntry(
                            op: op, preset: preset,
                            path: path,
                            separatorBefore: presetIndex == 0 && separated,
                            operationSeparatorBefore: boundary && group.keepsClusters,
                            targetBytes: sizeTargets["\(op.rawValue)/\(preset)"],
                            resizeValue: resizeTargets["\(op.rawValue)/\(preset)"], parameterVersion: parameterVersion,
                            rotationDegrees: preset == OperationID.extraAnglePreset ? extraRotationDegrees : nil,
                            frameRate: op == .videoFPS ? frameRates[preset] : nil,
                            targetLoudness: op == .audioNormalize ? loudnessTargets[preset] : nil,
                            groupID: groupID, placement: group.placement))
                    if animations.contains(op) { hasAnimations = true }
                }
            }
        }
        let order = ([.commands] + FileKind.menuOrder.map(MenuScope.init)).compactMap { scopes[$0] }
        let entries = order.flatMap { scope in
            scope.scope.sections.flatMap { scope[$0] }.flatMap { groups[$0.rawValue] ?? [] }
        }
        let kinds = Dictionary(uniqueKeysWithValues: FileKind.allCases.map { ($0, titles.kind($0)) })
        self.init(
            token: token, hostAvailable: hostAvailable, entries: entries, kinds: kinds, moreTitle: moreTitle,
            developerTitle: developerTitle,
            commands: scopes[.commands].map {
                Self.commands($0, titles: commandTitles, leaves: commandLeaves, groups: groups)
            } ?? [])
    }

    private static let secondaryFormats: [OperationID: Set<String>] = [
        .imageConvert: ["jxl", "tiff", "bmp", "tga", "ico", "icns"],
        .videoConvert: ["m4v", "avi", "flv"],
        .videoToAPNG: ["settings"],
        .videoExtractAudio: ["aiff", "ogg", "opus"],
        .audioConvert: ["aiff", "ogg", "opus", "caf-pcm", "caf-alac"],
    ]

    private struct PlacedGroup {
        let placement: MenuPlacement
        let keepsClusters: Bool
    }

    /// Reordered sections drop cluster separators.
    private static func placedGroups(
        _ scopes: some Sequence<ScopeArrangement>, catalog: MenuGroupCatalog
    ) -> [String: PlacedGroup] {
        var placed: [String: PlacedGroup] = [:]
        for scope in scopes {
            for section in scope.scope.sections {
                guard let placement = section.placement else { continue }
                let canonical = catalog.isCanonical(scope[section], in: section, of: scope.scope)
                for group in scope[section] {
                    placed[group.rawValue] = PlacedGroup(placement: placement, keepsClusters: canonical)
                }
            }
        }
        return placed
    }

    private static func commands(
        _ scope: ScopeArrangement, titles: [HostCommand: String], leaves: [HostCommand: [MenuCommandLeaf]],
        groups: [String: [MenuEntry]]
    ) -> [MenuCommandItem] {
        scope.scope.sections.flatMap { section -> [MenuCommandItem] in
            guard let placement = section.placement else { return [] }
            return scope[section].compactMap { group in
                let title =
                    HostCommand(group: group).flatMap { titles[$0] } ?? groups[group.rawValue]?.first?.path.first
                return title.map {
                    MenuCommandItem(
                        group: group, title: $0, placement: placement,
                        leaves: HostCommand(group: group).flatMap { leaves[$0] })
                }
            }
        }
    }
}

extension OperationID {
    fileprivate var startsGroup: Bool {
        switch self {
        case .imageToPDF, .imageAIRename, .pdfAIRename,
            .textJSON, .folderRemoveDuplicates, .folderAIRename:
            true
        default: false
        }
    }
}
