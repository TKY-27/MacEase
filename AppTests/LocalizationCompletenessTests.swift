import Engine
import XCTest

@testable import MacEase

@MainActor
final class LocalizationCompletenessTests: XCTestCase {
    private struct Catalog: Decodable {
        let strings: [String: Entry]
    }

    private struct Entry: Decodable {
        let shouldTranslate: Bool?
        let localizations: [String: Localization]?
    }

    private struct Localization: Decodable {
        let stringUnit: StringUnit?
    }

    private struct StringUnit: Decodable {
        let state: String
        let value: String
    }

    private static let catalogPaths = [
        "App/Resources/Localizable.xcstrings", "App/Resources/InfoPlist.xcstrings",
        "App/Resources/ServicesMenu.xcstrings", "FinderSync/Localizable.xcstrings",
    ]
    private static let languages = SettingsStore.Language.allCases.filter { $0 != .system }.map(\.rawValue)
    private static let translations = languages.filter { $0 != "en" }

    func testEveryCatalogKeyIsTranslatedWithTheSamePlaceholders() throws {
        for path in Self.catalogPaths {
            let strings = try catalog(path).strings
            XCTAssertFalse(strings.isEmpty, path)
            for (key, entry) in strings where entry.shouldTranslate != false && !key.isEmpty {
                let english = entry.localizations?["en"]?.stringUnit?.value ?? key
                for language in Self.translations {
                    let unit = entry.localizations?[language]?.stringUnit
                    let text = unit?.value ?? ""
                    XCTAssertFalse(text.isEmpty, "\(path): no \(language) for \(key)")
                    XCTAssertEqual(unit?.state, "translated", "\(path): \(language) for \(key)")
                    XCTAssertEqual(arguments(text), arguments(english), "\(language): \(key) → \(text)")
                }
            }
        }
    }

    func testReorderedPlaceholdersNeedTheirArgumentNumbers() {
        XCTAssertEqual(arguments("%2$lld / %1$@"), arguments("%@ of %lld"))
        XCTAssertNotEqual(arguments("%2$@ %1$lld"), arguments("%1$@ %2$lld"))
        XCTAssertNotEqual(arguments("%lld %@"), arguments("%@ %lld"))
        XCTAssertNotEqual(arguments("%1$@"), arguments("%1$@ %2$@"))
        XCTAssertEqual(arguments("%lld%%"), [1: "lld"])
    }

    func testUneditedPresetNamesMatchTheMenuInEveryLanguage() throws {
        for language in Self.languages {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let strings = try XCTUnwrap(Bundle(path: path))
            for preset in PresetLibrary.bundledPresets {
                for (kind, limits) in [("image", preset.image), ("video", preset.video)] where limits != nil {
                    // Instagram video says Reels.
                    if kind == "video", preset.id == "instagram" { continue }
                    let key = "menu.preset.\(kind).compress.\(preset.id)"
                    XCTAssertEqual(
                        strings.localizedString(forKey: key, value: nil, table: nil),
                        preset.name.localized(languageCode: language), "\(language) \(key)")
                }
            }
        }
    }

    /// Catches text pasted into the wrong language.
    func testChineseAndKoreanContainNoJapaneseKana() throws {
        let kana = /[\u{3041}-\u{3096}\u{30A1}-\u{30FA}]/
        for path in Self.catalogPaths {
            for (key, entry) in try catalog(path).strings {
                for language in ["zh-Hans", "ko"] {
                    let text = entry.localizations?[language]?.stringUnit?.value ?? ""
                    XCTAssertFalse(text.contains(kana), "\(language): \(key) → \(text)")
                }
            }
        }
    }

    func testEveryUsageDescriptionIsTranslated() {
        var checked = 0
        for bundle in bundles {
            let name = bundle.bundleURL.lastPathComponent
            for (key, english) in bundle.infoDictionary ?? [:]
            where key.hasPrefix("NS") && key.hasSuffix("UsageDescription") {
                checked += 1
                XCTAssertFalse((english as? String ?? "").isEmpty, "\(name) \(key)")
                for language in Self.translations {
                    let strings =
                        bundle.url(
                            forResource: "InfoPlist", withExtension: "strings", subdirectory: nil,
                            localization: language
                        ).flatMap { NSDictionary(contentsOf: $0) as? [String: String] } ?? [:]
                    XCTAssertFalse(strings[key, default: ""].isEmpty, "\(name) \(key) has no \(language)")
                }
            }
        }
        XCTAssertGreaterThan(checked, 0)
    }

    func testAppAndExtensionShipEverySelectableLanguage() {
        XCTAssertEqual(bundles.count, 2)
        for bundle in bundles {
            XCTAssertEqual(
                Set(bundle.localizations).subtracting(["Base"]), Set(Self.languages),
                bundle.bundleURL.lastPathComponent)
        }
    }

    func testSystemLanguageUsesTheFirstSupportedPreferenceThenEnglish() {
        for (preferences, expected) in [
            (["zh-Hans-CN"], "zh-Hans"), (["zh-CN"], "zh-Hans"), (["zh-Hans-SG"], "zh-Hans"), (["ko-KR"], "ko"),
            (["ja-JP"], "ja"), (["fr-FR", "ko-KR"], "ko"), (["fr-FR"], "en"), (["zh-Hant-TW"], "en"),
        ] {
            XCTAssertEqual(
                Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: preferences).first,
                expected, "\(preferences)")
        }
    }

    func testLanguageChoiceSetsThePreferredLanguageAndSystemClearsIt() throws {
        let domain = try makeTemporaryFolder().appending(path: "defaults").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: domain) }
        // The scheme's language argument hides stored values.
        func saved() -> [String]? { defaults.persistentDomain(forName: domain)?["AppleLanguages"] as? [String] }
        let store = SettingsStore(defaults: defaults)
        for language in SettingsStore.Language.allCases where language != .system {
            store.language = language
            XCTAssertEqual(saved(), [language.rawValue])
            XCTAssertEqual(SettingsStore(defaults: defaults).language, language)
        }
        store.language = .system
        XCTAssertEqual(SettingsStore(defaults: defaults).language, .system)
        XCTAssertNil(saved())
    }

    private func catalog(_ path: String) throws -> Catalog {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: root.appending(path: path)))
    }

    private var bundles: [Bundle] {
        let plugIns =
            (try? FileManager.default.contentsOfDirectory(
                at: Bundle.main.builtInPlugInsURL ?? Bundle.main.bundleURL, includingPropertiesForKeys: nil)) ?? []
        return [Bundle.main] + plugIns.filter { $0.pathExtension == "appex" }.compactMap(Bundle.init(url:))
    }

    /// Maps each argument number to its type.
    private func arguments(_ text: String) -> [Int: String] {
        var next = 1
        var types: [Int: String] = [:]
        for match in text.replacing("%%", with: "").matches(of: /%(?:(\d+)\$)?(@|lld|ld|d|lf|f|llu|u)/) {
            let number = match.output.1.flatMap { Int($0) } ?? next
            if match.output.1 == nil { next += 1 }
            types[number] = String(match.output.2)
        }
        return types
    }
}
