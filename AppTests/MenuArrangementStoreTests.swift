import Engine
import MenuCatalog
import Speech
import XCTest

@testable import MacEase

@MainActor
final class MenuArrangementStoreTests: XCTestCase {
    private let convert = MenuGroupID(rawValue: "image.convert")
    private let resize = MenuGroupID(rawValue: "image.resize")
    private let ocr = MenuGroupID(rawValue: "image.ocr")
    private let compress = MenuGroupID(rawValue: "image.compress")
    private let imageRotate = MenuGroupID(rawValue: "image.rotate")
    private let videoRotate = MenuGroupID(rawValue: "video.rotate")
    private let legacyPlacements = ["image.convert": "more", "video.rotate": "primary"]
    private let newInstallResize: Set<String> = ["image.resize/long-3840", "image.resize/long-2560"]

    private func makeDefaults() throws -> UserDefaults {
        let defaults = try makeIsolatedDefaults()
        return defaults
    }

    private func menu(store: SettingsStore, speechAvailable: Bool = true) -> MenuFile {
        let titles = MenuStrings.titles(settings: store.settings)
        return MenuFile(
            token: "token", hostAvailable: true, visibleOperations: OperationID.allCases,
            titles: MenuTitles(
                operation: titles.operation, preset: titles.preset, kind: titles.kind,
                speechAvailable: speechAvailable, tgaAvailable: titles.tgaAvailable),
            hiddenEntries: store.hiddenEntries,
            extraRotationDegrees: store.settings.extraRotationEnabled ? store.settings.extraRotationDegrees : nil,
            arrangement: store.menuArrangement, commandTitles: [.preview: MenuStrings.previewTitle(open: false)])
    }

    func testSpeechAvailabilityFiltersSubtitlesWithoutChangingTheArrangement() throws {
        let store = SettingsStore(defaults: try makeDefaults())
        let arrangement = store.menuArrangement
        let titles = MenuStrings.titles(settings: store.settings)
        XCTAssertEqual(titles.speechAvailable, SpeechTranscriber.isAvailable)
        let full = menu(store: store)
        let restricted = menu(store: store, speechAvailable: false)
        let subtitles: Set<OperationID> = [.videoSubtitles, .audioSubtitles]
        for op in subtitles {
            XCTAssertEqual(full.entries.filter { $0.op == op }.map(\.preset), ["srt", "vtt", "txt", "translated-srt"])
        }
        XCTAssertEqual(restricted.entries, full.entries.filter { !subtitles.contains($0.op) })
        XCTAssertNotEqual(full.catalogVersion, restricted.catalogVersion)
        XCTAssertEqual(store.menuArrangement, arrangement)
    }

    /// Group IDs in Finder order, per placement.
    private func shownGroups(_ file: MenuFile, selecting name: String) -> [MenuPlacement: [String]] {
        func entryIndices(_ nodes: [MenuNode]) -> [Int] {
            nodes.flatMap { node -> [Int] in
                switch node {
                case .action(_, let index): [index]
                case .submenu(_, let children): entryIndices(children)
                case .command, .separator: []
                }
            }
        }
        let tree = MenuLayout.tree(for: file, selection: [URL(fileURLWithPath: "/missing/\(name)")])
        var groups: [MenuPlacement: [String]] = [:]
        for entry in entryIndices(tree.finder + tree.macEase).map({ file.entries[$0] })
        where groups[entry.placement]?.last != entry.resolvedGroupID {
            groups[entry.placement, default: []].append(entry.resolvedGroupID)
        }
        return groups
    }

    func testLegacySettingsMigrateOnceToTheSameMenu() throws {
        let defaults = try makeDefaults()
        let legacyHidden = Set(ocr.entryKeys + resize.entryKeys + ["image.convert/png"])
        defaults.set(legacyPlacements, forKey: "menuPlacements")
        defaults.set(legacyHidden.sorted(), forKey: "hiddenMenuEntries")

        let store = SettingsStore(defaults: defaults)
        let migrated = menu(store: store)
        // Frozen from LegacyMenuOracle for these legacy settings.
        let anyKind = [
            "any.share", "any.findRelated", "any.protect", "any.checksum", "any.base64",
        ]
        XCTAssertEqual(
            shownGroups(migrated, selecting: "a.png"),
            [
                .primary: ["image.edit", "image.compress", "image.rotate", "image.background"],
                .more: [
                    "image.convert", "image.enhance", "image.backdrop", "image.toPDF",
                    "image.trimBorders", "image.stripMetadata", "image.aiRename",
                ] + anyKind,
            ])
        XCTAssertEqual(
            shownGroups(migrated, selecting: "a.mov"),
            [
                .primary: [
                    "video.edit", "video.convert", "video.compress", "video.resize", "video.extractAudio",
                    "video.thumbnail", "video.subtitles", "video.rotate",
                ],
                .more: ["video.speed", "video.removeAudio", "video.fps", "video.background", "video.frames"] + anyKind,
            ])
        XCTAssertFalse(migrated.entries.contains { $0.op == .imageConvert && $0.preset == "png" })
        XCTAssertEqual(store.menuScope(.image).section(of: convert), .more)
        XCTAssertEqual(store.menuScope(.video).section(of: MenuGroupID(rawValue: "video.rotate")), .menu)
        XCTAssertEqual(Set(store.menuScope(.image)[.hidden]), [ocr, resize])
        XCTAssertEqual(store.hiddenEntries, newInstallResize.union(["image.convert/png"]))
        XCTAssertNil(defaults.object(forKey: "menuPlacements"))

        store.rearrangeMenu(.image) { $0.move([self.convert], to: .menu, at: 0) }
        let edited = store.menuArrangement
        defaults.set(legacyPlacements, forKey: "menuPlacements")
        let relaunched = SettingsStore(defaults: defaults)
        XCTAssertEqual(relaunched.menuArrangement, edited)
        XCTAssertEqual(relaunched.menuScope(.image)[.menu].first, convert)
        XCTAssertEqual(relaunched.hiddenEntries, store.hiddenEntries)
        XCTAssertNil(defaults.object(forKey: "menuPlacements"))
    }

    func testResetAllClearsTheArrangement() throws {
        let defaults = try makeDefaults()
        let store = SettingsStore(defaults: defaults)
        store.rearrangeMenu(.image) { $0.hide([self.convert]) }
        store.rearrangeMenu(.commands) { $0.move([MenuGroupID(.preview)], to: .more) }
        store.resetAll()
        var expected = MenuArrangement()
        for (scope, ids) in [
            (MenuScope.image, ["image.aiRename"]), (.pdf, ["pdf.aiRename"]),
            (.folder, ["folder.organize", "folder.aiRename"]),
        ] {
            var layout = expected.resolved(scope)
            layout.hide(ids.map(MenuGroupID.init(rawValue:)))
            expected.set(layout)
        }
        XCTAssertEqual(store.menuArrangement, expected)
        XCTAssertEqual(SettingsStore(defaults: defaults).menuArrangement, expected)
        XCTAssertTrue(store.isMenuDefault(.image))
        XCTAssertTrue(store.isMenuDefault(.folder))
        let rename = MenuGroupID(rawValue: "image.aiRename")
        store.rearrangeMenu(.image) { $0.show([rename]) }
        XCTAssertEqual(SettingsStore(defaults: defaults).menuScope(.image).section(of: rename), .more)
        XCTAssertFalse(store.isMenuDefault(.image))
    }

    func testUnreadableArrangementIsKeptAsideAndDefaultsApply() throws {
        for stored: Any in [
            Data("{".utf8), Data(#"{"version":2,"scopes":{}}"#.utf8), "not data",
        ] {
            let defaults = try makeDefaults()
            defaults.set(stored, forKey: "menu.arrangement")
            defaults.set(legacyPlacements, forKey: "menuPlacements")
            let store = SettingsStore(defaults: defaults)
            XCTAssertEqual(store.menuArrangement, MenuArrangement())
            XCTAssertEqual(
                defaults.object(forKey: "menu.arrangement.unreadable") as? NSObject, stored as? NSObject)
            XCTAssertEqual(defaults.object(forKey: "menu.arrangement") as? NSObject, stored as? NSObject)
            store.rearrangeMenu(.image) { $0.hide([self.convert]) }
            XCTAssertEqual(SettingsStore(defaults: defaults).menuScope(.image).section(of: convert), .hidden)
        }
    }

    func testShowingAFullyUncheckedGroupRestoresItsLeafDefaults() throws {
        let store = SettingsStore(defaults: try makeDefaults())
        store.hiddenEntries = []
        store.rearrangeMenu(.image) { $0.hide([self.resize, self.compress]) }
        store.hiddenEntries.formUnion(resize.entryKeys + ["image.compress/x"])
        store.rearrangeMenu(.image) { $0.move([self.resize, self.compress], to: .more) }
        XCTAssertEqual(store.hiddenEntries, newInstallResize.union(["image.compress/x"]))
        XCTAssertEqual(store.menuScope(.image)[.more].suffix(2), [compress, resize])
    }

    func testRestoreDefaultsResetsOrderAndLeavesOfOneScope() throws {
        let store = SettingsStore(defaults: try makeDefaults())
        store.hiddenEntries = ["image.convert/png", "video.convert/mov"]
        store.rearrangeMenu(.image) { $0.hide([self.convert]) }
        store.rearrangeMenu(.video) { $0.move([MenuGroupID(rawValue: "video.convert")], to: .more) }
        let values = store.settings.menuValues
        store.restoreMenuDefaults(.image)
        XCTAssertTrue(store.isMenuDefault(.image))
        XCTAssertEqual(store.menuScope(.image)[.hidden], [MenuGroupID(rawValue: "image.aiRename")])
        XCTAssertEqual(store.menuScope(.image).section(of: convert), .menu)
        XCTAssertTrue(store.menuArrangement.isCustomized(.video))
        XCTAssertEqual(store.hiddenEntries, newInstallResize.union(["video.convert/mov"]))
        XCTAssertEqual(store.settings.menuValues, values)
    }

    func testDefaultStateTracksOrderAndLeavesPerScope() throws {
        let store = SettingsStore(defaults: try makeDefaults())
        store.restoreMenuDefaults(.image)
        XCTAssertTrue(store.isMenuDefault(.image))
        store.hiddenEntries.insert("image.convert/png")
        XCTAssertFalse(store.isMenuDefault(.image))
        store.restoreMenuDefaults(.image)
        store.rearrangeMenu(.image) { $0.moveDown([self.convert]) }
        XCTAssertFalse(store.isMenuDefault(.image))
        store.restoreMenuDefaults(.image)
        XCTAssertTrue(store.isMenuDefault(.image))
    }

    func testTurningOffTheOnlyCheckedExtraAngleHidesRotateInBothScopes() throws {
        let store = SettingsStore(defaults: try makeDefaults())
        let rotations = [MenuScope.image: imageRotate, .video: videoRotate]
        store.settings.extraRotationEnabled = true
        store.hiddenEntries.formUnion(
            rotations.values.flatMap(\.entryKeys).filter { !$0.hasSuffix("/\(OperationID.extraAnglePreset)") })
        for (scope, group) in rotations {
            XCTAssertNotEqual(store.menuScope(scope).section(of: group), .hidden)
        }

        store.settings.extraRotationEnabled = false
        for (scope, group) in rotations {
            XCTAssertEqual(store.menuScope(scope).section(of: group), .hidden)
        }
        assertShownGroupsReachFinder(store)

        store.rearrangeMenu(.image) { $0.show([self.imageRotate]) }
        XCTAssertEqual(store.menuScope(.image).section(of: imageRotate), .menu)
        XCTAssertTrue(menu(store: store).entries.contains { $0.resolvedGroupID == self.imageRotate.rawValue })
    }

    func testUncheckingEveryLeafHidesTheGroup() throws {
        let store = SettingsStore(defaults: try makeDefaults())
        store.hiddenEntries.formUnion(compress.entryKeys)
        XCTAssertEqual(store.menuScope(.image).section(of: compress), .hidden)
        XCTAssertTrue(store.hiddenEntries.isDisjoint(with: compress.entryKeys))
        assertShownGroupsReachFinder(store)
    }

    func testGeneratedLeafChangesKeepEveryVisibleGroupInFinder() throws {
        let seed: UInt64 = 12001
        var random = SeededRandom(seed: seed)
        let store = SettingsStore(defaults: try makeDefaults())
        let groups = [resize, convert, compress, imageRotate]
        for step in 0..<60 {
            let group = groups[Int.random(in: groups.indices, using: &random)]
            let keys = group.entryKeys
            let key = keys[Int.random(in: keys.indices, using: &random)]
            switch Int.random(in: 0...4, using: &random) {
            case 0: store.hiddenEntries.formUnion(keys)
            case 1: store.hiddenEntries.remove(key)
            case 2: store.hiddenEntries.insert(key)
            case 3: store.rearrangeMenu(.image) { $0.show([group]) }
            default: store.settings.extraRotationEnabled.toggle()
            }
            let reached = Set(menu(store: store).entries.map(\.resolvedGroupID))
            for visible in groups where store.menuScope(.image).section(of: visible) != .hidden {
                XCTAssertTrue(reached.contains(visible.rawValue), "seed \(seed) step \(step) group \(visible.rawValue)")
            }
        }
    }

    func testDefaultMenusNeedNoFolding() throws {
        let store = SettingsStore(defaults: try makeDefaults())
        for scope in MenuScope.allCases {
            store.restoreMenuDefaults(scope)
        }
        for scope in MenuScope.allCases {
            XCTAssertTrue(store.isMenuDefault(scope), "\(scope)")
        }
        assertShownGroupsReachFinder(store)
    }

    private func assertShownGroupsReachFinder(_ store: SettingsStore, line: UInt = #line) {
        let reached = Set(menu(store: store).entries.map(\.resolvedGroupID))
        for scope in MenuScope.allCases {
            let arrangement = store.menuScope(scope)
            for group in arrangement.groups
            where arrangement.section(of: group) != .hidden && !group.entryKeys.isEmpty {
                XCTAssertTrue(reached.contains(group.rawValue), "\(group.rawValue) shown but empty", line: line)
            }
        }
    }
}
