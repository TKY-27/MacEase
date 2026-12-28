import Foundation

@main
struct FeedbackFixture {
    @MainActor
    static func main() {
        let suiteName = "feedback-fixture-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Could not create isolated defaults")
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = SettingsStore(defaults: defaults)
        precondition(first.notificationsEnabled)
        for key in ["shows", "v22Migrated", "closesAfterSuccess", "closesAfterCancel", "closesAfterFailure"] {
            precondition(defaults.object(forKey: "activity.\(key)") == nil)
        }

        defaults.set(false, forKey: "activity.shows")
        defaults.set(true, forKey: "activity.closesAfterFailure")
        first.notificationsEnabled = false
        let second = SettingsStore(defaults: defaults)
        precondition(!second.notificationsEnabled)
        second.resetAll()
        precondition(second.notificationsEnabled)
        precondition(defaults.object(forKey: "activity.v22Migrated") == nil)
        precondition(defaults.object(forKey: "activity.shows") as? Bool == false)
        precondition(defaults.bool(forKey: "activity.closesAfterFailure"))

        defaults.set("99.0.0", forKey: "availableReleaseVersion")
        defaults.set("https://github.com/TKY-27/MacEase/releases/latest", forKey: "availableReleasePageURL")
        second.language = .english
        let updates = UpdateChecker(settings: second, defaults: defaults)
        precondition(updates.availableRelease?.version == "99.0.0", "Stored release must remain available")
        precondition(
            updates.officialDownloadURL.absoluteString == "https://macease-site.pages.dev/#download",
            "Stored release must use the English official site")
        precondition(defaults.object(forKey: "availableReleasePageURL") == nil, "Legacy URL must be removed")

        second.language = .japanese
        precondition(
            updates.officialDownloadURL.absoluteString == "https://macease-site.pages.dev/ja/#download",
            "Japanese UI must use the Japanese official site")
    }
}
