import Engine
import Foundation
import MenuCatalog
import Observation
import os

@MainActor
@Observable
final class SettingsStore {
    private enum Key {
        static let legacyHiddenOperations = "hiddenOperations"
        static let hiddenEntries = "hiddenMenuEntries"
        static let notificationsEnabled = "notificationsEnabled"
        static let onboardingCompleted = "onboardingCompleted"
        static let language = "language"
        static let appleLanguages = "AppleLanguages"
        static let unreadableSettings = "settings.unreadable"
        static let legacyMenuPlacements = "menuPlacements"
        static let menuArrangement = "menu.arrangement"
        static let unreadableMenuArrangement = "menu.arrangement.unreadable"
        static let finderPreviewEnabled = "finderPreview.enabled"
        static let finderStorageBarEnabled = "finderStorageBar.enabled"
        static let doubleRightClick = "finder.doubleRightClick"
        static let holdRightClick = "finder.holdRightClick"
        static let finderGestures = "finder.gestures"
        static let workflows = "workflows"
        static let checksForUpdatesAutomatically = "updates.checksAutomatically"
        static let showsStatusItem = "menuBar.showsStatusItem"
        static let showsRecentOperations = "menuBar.showsRecentOperations"
        static let terminalApplication = "finderCommands.terminalApplication"
        static let newFileTemplates = "finderCommands.newFileTemplates"
        static let finderPreviewSettings = FinderPreviewSettings.defaultsKey
        static let unreadableFinderPreviewSettings = "finderPreview.settings.unreadable"
    }

    enum Language: String, Codable, CaseIterable, Identifiable {
        case system
        case english = "en"
        case japanese = "ja"
        case simplifiedChinese = "zh-Hans"
        case korean = "ko"

        var id: String { rawValue }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let logger = Logger(category: "settings")
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onGestureChange: (() -> Void)?
    var currentMenuFile: MenuFile?
    var menuPresets: [PlatformPreset]?

    var menuSettings: Settings {
        var resolved = settings
        if let menuPresets { resolved.platformPresets = menuPresets }
        return resolved
    }

    var finderGestures: FinderGestureSettings {
        didSet {
            guard finderGestures != oldValue else { return }
            save(finderGestures, key: Key.finderGestures)
            onGestureChange?()
        }
    }

    var workflows: [SavedWorkflow] {
        didSet {
            guard workflows != oldValue else { return }
            save(workflows, key: Key.workflows)
            onChange?()
        }
    }

    var settings: Settings {
        didSet {
            guard settings != oldValue else { return }
            save(settings, key: Settings.defaultsKey)
            if settings.extraRotationEnabled != oldValue.extraRotationEnabled { hideEmptiedGroups() }
            onChange?()
        }
    }

    /// `op/preset` keys; `op/` for operations without presets.
    var hiddenEntries: Set<String> {
        didSet {
            guard hiddenEntries != oldValue else { return }
            defaults.set(hiddenEntries.sorted(), forKey: Key.hiddenEntries)
            hideEmptiedGroups()
            onChange?()
        }
    }

    private(set) var menuArrangement: MenuArrangement {
        didSet {
            guard menuArrangement != oldValue else { return }
            Self.save(menuArrangement, to: defaults)
            onChange?()
        }
    }

    var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: Key.notificationsEnabled) }
    }

    var finderPreviewEnabled: Bool {
        didSet { defaults.set(finderPreviewEnabled, forKey: Key.finderPreviewEnabled) }
    }

    var finderStorageBarEnabled: Bool {
        didSet { defaults.set(finderStorageBarEnabled, forKey: Key.finderStorageBarEnabled) }
    }

    var doubleRightClick: FinderMenuTrigger {
        didSet {
            defaults.set(doubleRightClick.rawValue, forKey: Key.doubleRightClick)
            onGestureChange?()
        }
    }

    var holdRightClick: FinderMenuTrigger {
        didSet {
            defaults.set(holdRightClick.rawValue, forKey: Key.holdRightClick)
            onGestureChange?()
        }
    }

    var checksForUpdatesAutomatically: Bool {
        didSet { defaults.set(checksForUpdatesAutomatically, forKey: Key.checksForUpdatesAutomatically) }
    }

    var showsStatusItem: Bool {
        didSet { defaults.set(showsStatusItem, forKey: Key.showsStatusItem) }
    }

    var showsRecentOperations: Bool {
        didSet { defaults.set(showsRecentOperations, forKey: Key.showsRecentOperations) }
    }

    static let defaultTerminalApplicationURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")

    var terminalApplicationURL: URL {
        didSet {
            guard terminalApplicationURL != oldValue else { return }
            defaults.set(terminalApplicationURL.path, forKey: Key.terminalApplication)
        }
    }

    var enabledNewFileTemplates: Set<NewFileTemplate.BuiltIn> {
        didSet {
            guard enabledNewFileTemplates != oldValue else { return }
            defaults.set(enabledNewFileTemplates.map(\.rawValue).sorted(), forKey: Key.newFileTemplates)
            onChange?()
        }
    }

    var finderPreview: FinderPreviewSettings {
        didSet {
            guard finderPreview != oldValue else { return }
            save(finderPreview, key: Key.finderPreviewSettings)
        }
    }

    var onboardingCompleted: Bool {
        didSet { defaults.set(onboardingCompleted, forKey: Key.onboardingCompleted) }
    }

    var language: Language {
        didSet {
            defaults.set(language.rawValue, forKey: Key.language)
            if language == .system {
                defaults.removeObject(forKey: Key.appleLanguages)
            } else {
                defaults.set([language.rawValue], forKey: Key.appleLanguages)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.notificationsEnabled: true,
            Key.checksForUpdatesAutomatically: true, Key.showsStatusItem: true, Key.showsRecentOperations: true,
            Key.finderStorageBarEnabled: true,
            Key.doubleRightClick: FinderMenuTrigger.plain.rawValue,
            Key.holdRightClick: FinderMenuTrigger.plain.rawValue,
        ])
        let settings = Self.decodeSettings(from: defaults)
        self.settings = settings
        var hidden = Self.loadHiddenEntries(from: defaults)
        if hidden.remove("video.trim/") != nil {
            hidden.insert(OperationID.videoEdit.menuEntryKey(""))
        }
        let removed: Set<String> = [
            "video.trim", "text.edit", "image.copyBase64", "any.sourceInfo", "image.aiCustom", "video.aiCustom",
            "audio.aiCustom", "image.traceSVG", "image.iconSet", "files.finish", "jar.decompile",
        ]
        hidden = hidden.filter { !removed.contains(String($0.prefix { $0 != "/" })) }
        defaults.set(hidden.sorted(), forKey: Key.hiddenEntries)
        defaults.removeObject(forKey: Key.legacyHiddenOperations)
        defaults.removeObject(forKey: "menu.sourceInspectorV3Migrated")
        // Finder width debts from development builds.
        defaults.removeObject(forKey: "finderPreview.reservations")
        if defaults.object(forKey: Key.menuArrangement) != nil {
            menuArrangement = Self.decodeMenuArrangement(from: defaults)
        } else {
            let placements = (defaults.dictionary(forKey: Key.legacyMenuPlacements) as? [String: String] ?? [:])
                .compactMapValues(MenuPlacement.init(rawValue:))
            let migrated = MenuArrangement.migrating(
                placements: placements, hiddenEntries: hidden, newInstallHidden: Self.newInstallHiddenEntries,
                extraAngleEnabled: settings.extraRotationEnabled)
            // Saved first; re-migrating reduced entries loses groups.
            Self.save(migrated.arrangement, to: defaults)
            hidden = migrated.hiddenEntries
            defaults.set(hidden.sorted(), forKey: Key.hiddenEntries)
            menuArrangement = migrated.arrangement
        }
        defaults.removeObject(forKey: Key.legacyMenuPlacements)
        hiddenEntries = hidden
        notificationsEnabled = defaults.bool(forKey: Key.notificationsEnabled)
        terminalApplicationURL =
            defaults.string(forKey: Key.terminalApplication)
            .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? Self.defaultTerminalApplicationURL
        enabledNewFileTemplates =
            defaults.stringArray(forKey: Key.newFileTemplates).map {
                Set($0.compactMap(NewFileTemplate.BuiltIn.init(rawValue:)))
            } ?? Set(NewFileTemplate.BuiltIn.allCases)
        finderPreviewEnabled = defaults.bool(forKey: Key.finderPreviewEnabled)
        finderStorageBarEnabled = defaults.bool(forKey: Key.finderStorageBarEnabled)
        doubleRightClick = FinderMenuTrigger(rawValue: defaults.string(forKey: Key.doubleRightClick) ?? "") ?? .off
        holdRightClick = FinderMenuTrigger(rawValue: defaults.string(forKey: Key.holdRightClick) ?? "") ?? .off
        finderGestures = Self.load(Key.finderGestures, from: defaults, fallback: FinderGestureSettings())
        workflows = Self.load(Key.workflows, from: defaults, fallback: []) { SavedWorkflow.isValid($0) }
        checksForUpdatesAutomatically = defaults.bool(forKey: Key.checksForUpdatesAutomatically)
        showsStatusItem = defaults.bool(forKey: Key.showsStatusItem)
        showsRecentOperations = defaults.bool(forKey: Key.showsRecentOperations)
        finderPreview = Self.decodeFinderPreview(from: defaults)
        onboardingCompleted = defaults.bool(forKey: Key.onboardingCompleted)
        language = Language(rawValue: defaults.string(forKey: Key.language) ?? "") ?? .system
        hideEmptiedGroups()
    }

    func menuScope(_ scope: MenuScope) -> ScopeArrangement {
        menuArrangement.resolved(scope)
    }

    /// Shown groups never come back empty.
    func rearrangeMenu(_ scope: MenuScope, _ change: (inout ScopeArrangement) -> Void) {
        let previous = menuScope(scope)
        var arranged = previous
        change(&arranged)
        let shown = previous[.hidden].filter { arranged.section(of: $0) != .hidden }
        restoreLeaves(of: shown.filter(isEmptied))
        menuArrangement.set(arranged)
    }

    /// Emptied shown groups fold into Hidden.
    private func hideEmptiedGroups() {
        var emptied: [MenuGroupID] = []
        for scope in MenuScope.allCases {
            var arranged = menuScope(scope)
            let groups = arranged.groups.filter { arranged.section(of: $0) != .hidden && isEmptied($0) }
            guard !groups.isEmpty else { continue }
            arranged.hide(groups)
            menuArrangement.set(arranged)
            emptied += groups
        }
        restoreLeaves(of: emptied)
    }

    private func isEmptied(_ group: MenuGroupID) -> Bool {
        group.isEmptied(by: hiddenEntries, extraAngleEnabled: settings.extraRotationEnabled)
    }

    private func restoreLeaves(of groups: [MenuGroupID]) {
        let keys = groups.flatMap(\.entryKeys).filter { !Self.newInstallHiddenEntries.contains($0) }
        guard !keys.isEmpty else { return }
        hiddenEntries.subtract(keys)
    }

    func replaceMenu(arrangement: MenuArrangement, hidden: Set<String>) {
        menuArrangement = arrangement
        hiddenEntries = hidden
        hideEmptiedGroups()
    }

    /// Resets order and leaves, not menu values.
    func restoreMenuDefaults(_ scope: MenuScope) {
        let keys = MenuGroupCatalog.current.groups(in: scope).flatMap(\.entryKeys)
        hiddenEntries = hiddenEntries.subtracting(keys).union(keys.filter(Self.newInstallHiddenEntries.contains))
        menuArrangement.set(Self.defaultMenu.resolved(scope))
    }

    func isMenuDefault(_ scope: MenuScope) -> Bool {
        let keys = MenuGroupCatalog.current.groups(in: scope).flatMap(\.entryKeys)
        return menuScope(scope) == Self.defaultMenu.resolved(scope)
            && keys.allSatisfy { hiddenEntries.contains($0) == Self.newInstallHiddenEntries.contains($0) }
    }

    /// History and edited presets survive.
    func resetAll() {
        settings = Settings()
        hiddenEntries = Self.newInstallHiddenEntries
        menuArrangement = Self.defaultMenu
        notificationsEnabled = true
        finderPreviewEnabled = false
        finderStorageBarEnabled = true
        doubleRightClick = .plain
        holdRightClick = .plain
        finderGestures = FinderGestureSettings()
        checksForUpdatesAutomatically = true
        showsStatusItem = true
        showsRecentOperations = true
        terminalApplicationURL = Self.defaultTerminalApplicationURL
        enabledNewFileTemplates = Set(NewFileTemplate.BuiltIn.allCases)
        finderPreview = FinderPreviewSettings()
        defaults.removeObject(forKey: panelKey(.folderDownloadMedia))
    }

    private static let optionalMenuEntries = Set(
        [OperationID.imageAIRename, .pdfAIRename, .folderAIRename, .folderOrganize].flatMap(\.menuEntryKeys))

    private static let defaultMenu = MenuArrangement.migrating(
        placements: [:], hiddenEntries: optionalMenuEntries, newInstallHidden: [], extraAngleEnabled: false
    ).arrangement

    /// SPEC 4.4 defaults for new installs.
    private static let newInstallHiddenEntries: Set<String> = [
        OperationID.imageResize.menuEntryKey("long-3840"), OperationID.imageResize.menuEntryKey("long-2560"),
        OperationID.videoResize.menuEntryKey("2160p"), OperationID.videoCompress.menuEntryKey("mb-100"),
        OperationID.anyChecksum.menuEntryKey("sha1"), OperationID.anyChecksum.menuEntryKey("sha512"),
    ]

    /// Existing installs keep their visibility.
    private static func loadHiddenEntries(from defaults: UserDefaults) -> Set<String> {
        if let stored = defaults.stringArray(forKey: Key.hiddenEntries) { return Set(stored) }
        let legacy = defaults.stringArray(forKey: Key.legacyHiddenOperations)
        let isExistingInstall =
            defaults.object(forKey: Key.legacyMenuPlacements) != nil
            || defaults.object(forKey: Key.menuArrangement) != nil
            || legacy != nil || defaults.object(forKey: Settings.defaultsKey) != nil
            || defaults.bool(forKey: Key.onboardingCompleted)
            || FileManager.default.fileExists(atPath: HostConfiguration.current.menuFile.path)
        let entries =
            isExistingInstall
            ? Set((legacy ?? []).compactMap(OperationID.init).flatMap(\.menuEntryKeys))
            : newInstallHiddenEntries.union(optionalMenuEntries)
        var migrated = entries
        if legacy?.contains("video.trim") == true { migrated.insert("video.trim/") }
        defaults.set(migrated.sorted(), forKey: Key.hiddenEntries)
        return migrated
    }

    /// Settings with the user's edited presets.
    var planning: Settings {
        var resolved = settings
        do {
            resolved.platformPresets = try PresetLibrary(
                supportDirectory: HostConfiguration.current.supportDirectory
            ).presets()
        } catch {
            let failure = error as NSError
            logger.error(
                "Edited presets unreadable, using defaults (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
        }
        return resolved
    }

    /// Unreadable settings are kept aside, never overwritten.
    private static func decodeSettings(from defaults: UserDefaults) -> Settings {
        guard let stored = defaults.data(forKey: Settings.defaultsKey) else { return Settings() }
        do {
            return try Settings.decode(stored)
        } catch {
            let failure = error as NSError
            Logger(category: "settings")
                .error(
                    "Stored settings unreadable, using defaults (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
                )
            defaults.set(stored, forKey: Key.unreadableSettings)
            return Settings()
        }
    }

    private static func decodeFinderPreview(from defaults: UserDefaults) -> FinderPreviewSettings {
        guard let stored = defaults.data(forKey: Key.finderPreviewSettings) else { return FinderPreviewSettings() }
        do {
            return try FinderPreviewSettings.decode(stored)
        } catch {
            let failure = error as NSError
            Logger(category: "settings")
                .error(
                    "Stored Finder Preview settings unreadable, using defaults (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
                )
            defaults.set(stored, forKey: Key.unreadableFinderPreviewSettings)
            return FinderPreviewSettings()
        }
    }

    /// Unreadable arrangements are kept aside.
    private static func decodeMenuArrangement(from defaults: UserDefaults) -> MenuArrangement {
        let stored = defaults.object(forKey: Key.menuArrangement)
        do {
            guard let encoded = stored as? Data else { throw CocoaError(.coderReadCorrupt) }
            return try JSONDecoder().decode(MenuArrangement.self, from: encoded)
        } catch {
            let failure = error as NSError
            Logger(category: "settings")
                .error(
                    "Stored menu arrangement unreadable, using defaults (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
                )
            defaults.set(stored, forKey: Key.unreadableMenuArrangement)
            return MenuArrangement()
        }
    }

    private static func save(_ arrangement: MenuArrangement, to defaults: UserDefaults) {
        do {
            defaults.set(try JSONEncoder().encode(arrangement), forKey: Key.menuArrangement)
        } catch {
            let failure = error as NSError
            Logger(category: "settings").error(
                "Menu arrangement encoding failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
        }
    }

    private static func load<Value: Decodable>(
        _ key: String, from defaults: UserDefaults, fallback: Value, validate: (Value) -> Bool = { _ in true }
    ) -> Value {
        guard let stored = defaults.data(forKey: key) else { return fallback }
        do {
            let value = try JSONDecoder().decode(Value.self, from: stored)
            guard validate(value) else { throw CocoaError(.coderReadCorrupt) }
            return value
        } catch {
            defaults.set(stored, forKey: key + ".unreadable")
            Logger(category: "settings").error(
                "Unreadable \(key, privacy: .public): \(error.localizedDescription, privacy: .private)")
            return fallback
        }
    }

    private func save(_ value: some Encodable, key: String) {
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: key)
        } catch {
            let failure = error as NSError
            logger.error(
                "Encoding \(key, privacy: .public) failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
        }
    }
}

/// Last panel values per operation.
extension SettingsStore {
    func panelValue<Value: Codable>(for op: OperationID, default fallback: Value) -> Value {
        guard let stored = defaults.data(forKey: panelKey(op)) else { return fallback }
        do {
            return try JSONDecoder().decode(Value.self, from: stored)
        } catch {
            let failure = error as NSError
            logger.error(
                "Panel values for \(op.rawValue, privacy: .public) unreadable (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
            return fallback
        }
    }

    func remember<Value: Codable>(_ value: Value, for op: OperationID) {
        do {
            defaults.set(try JSONEncoder().encode(value), forKey: panelKey(op))
        } catch {
            let failure = error as NSError
            logger.error(
                "Panel values for \(op.rawValue, privacy: .public) not saved (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
        }
    }

    private func panelKey(_ op: OperationID) -> String {
        "panel.\(op.rawValue)"
    }
}
