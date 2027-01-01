import XCTest

@testable import MacEase

@MainActor
final class FeedbackSettingsTests: XCTestCase {
    func testNotificationDefaultsAndResetPreserveLegacyActivityPreferences() throws {
        let defaults = try makeIsolatedDefaults()
        let first = SettingsStore(defaults: defaults)
        XCTAssertTrue(first.notificationsEnabled)
        for key in ["shows", "v22Migrated", "closesAfterSuccess", "closesAfterCancel", "closesAfterFailure"] {
            XCTAssertNil(defaults.object(forKey: "activity.\(key)"))
        }

        defaults.set(false, forKey: "activity.shows")
        defaults.set(true, forKey: "activity.closesAfterFailure")
        first.notificationsEnabled = false
        let second = SettingsStore(defaults: defaults)
        XCTAssertFalse(second.notificationsEnabled)
        second.resetAll()
        XCTAssertTrue(second.notificationsEnabled)
        XCTAssertNil(defaults.object(forKey: "activity.v22Migrated"))
        XCTAssertEqual(defaults.object(forKey: "activity.shows") as? Bool, false)
        XCTAssertTrue(defaults.bool(forKey: "activity.closesAfterFailure"))
    }

    func testStoredReleaseKeepsVersionAndReplacesLegacyURLWithLocalizedSite() throws {
        let defaults = try makeIsolatedDefaults()
        let settings = SettingsStore(defaults: defaults)
        defaults.set("99.0.0", forKey: "availableReleaseVersion")
        defaults.set("https://github.com/TKY-27/MacEase/releases/latest", forKey: "availableReleasePageURL")
        settings.language = .english
        let updates = UpdateChecker(settings: settings, defaults: defaults)
        XCTAssertEqual(updates.availableRelease?.version, "99.0.0")
        XCTAssertNil(defaults.object(forKey: "availableReleasePageURL"))
        XCTAssertEqual(updates.officialDownloadURL.absoluteString, "https://macease-site.pages.dev/#download")
        settings.language = .japanese
        XCTAssertEqual(updates.officialDownloadURL.absoluteString, "https://macease-site.pages.dev/ja/#download")
    }

    func testSystemLanguageOpensTheDownloadPageInTheLanguageTheAppShows() throws {
        for (preferences, path) in [
            (["fr-FR", "ja-JP"], "ja/"), (["ja-JP"], "ja/"), (["ko-KR", "ja-JP"], ""), (["zh-Hans-CN"], ""),
            (["fr-FR"], ""),
        ] {
            let defaults = try makeIsolatedDefaults()
            let updates = UpdateChecker(
                settings: SettingsStore(defaults: defaults), defaults: defaults,
                systemLocalization: Bundle.preferredLocalizations(
                    from: Bundle.main.localizations, forPreferences: preferences
                ).first)
            XCTAssertEqual(
                updates.officialDownloadURL.absoluteString, "https://macease-site.pages.dev/\(path)#download",
                "\(preferences)")
        }
    }
}
