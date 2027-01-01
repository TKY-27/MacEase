import Foundation
import Observation
import os

@MainActor
@Observable
final class UpdateChecker {
    struct Release: Equatable {
        let version: String
    }

    private static let endpoint = URL(string: "https://api.github.com/repos/TKY-27/MacEase/releases/latest")
    private static let lastCheckKey = "lastUpdateCheck"
    private static let availableVersionKey = "availableReleaseVersion"
    private static let availablePageURLKey = "availableReleasePageURL"
    private static let lastNotificationKey = "lastUpdateNotification"
    private static let notifiedVersionKey = "notifiedReleaseVersion"
    private static let interval: TimeInterval = 24 * 60 * 60
    private static let downloadURL = URL(string: "https://macease-site.pages.dev/#download")
    private static let japaneseDownloadURL = URL(string: "https://macease-site.pages.dev/ja/#download")

    var currentVersion: String { runningVersion.description }
    private(set) var availableVersion: String?
    var availableRelease: Release? {
        guard let availableVersion else { return nil }
        return Release(version: availableVersion)
    }
    @ObservationIgnored var onAvailableRelease: ((Release) -> Bool)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let runningVersion: SemanticVersion
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let systemLocalization: String?
    @ObservationIgnored private let logger = Logger(category: "updates")

    init(
        settings: SettingsStore, defaults: UserDefaults = .standard, session: URLSession = .shared,
        systemLocalization: String? = Bundle.main.preferredLocalizations.first
    ) {
        guard let running = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            let local = SemanticVersion(running)
        else { preconditionFailure("The app version must be semantic") }
        self.defaults = defaults
        self.settings = settings
        self.session = session
        self.systemLocalization = systemLocalization
        runningVersion = local
        let storedVersion = defaults.string(forKey: Self.availableVersionKey)
        if let storedVersion, let remote = SemanticVersion(storedVersion), remote > local {
            availableVersion = remote.description
        } else if storedVersion != nil {
            defaults.removeObject(forKey: Self.availableVersionKey)
        }
        defaults.removeObject(forKey: Self.availablePageURLKey)
    }

    var officialDownloadURL: URL {
        let isJapanese =
            settings.language == .japanese
            || (settings.language == .system && systemLocalization == "ja")
        guard let destination = isJapanese ? Self.japaneseDownloadURL : Self.downloadURL else {
            preconditionFailure("Official download URL is invalid")
        }
        return destination
    }

    func check(force: Bool = false) async {
        guard force || settings.checksForUpdatesAutomatically else { return }
        let last = defaults.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) >= Self.interval, let endpoint = Self.endpoint else { return }
        defaults.set(Date(), forKey: Self.lastCheckKey)
        var request = URLRequest(url: endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let latest = try JSONDecoder().decode(LatestRelease.self, from: data)
            applyLatestRelease(latest.tagName, checkedAt: Date())
        } catch {
            let failure = error as NSError
            logger.error(
                "Update check failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
        }
    }

    func applyLatestRelease(_ tagName: String, checkedAt date: Date) {
        guard let remote = SemanticVersion(tagName) else { return }
        guard remote > runningVersion else {
            availableVersion = nil
            defaults.removeObject(forKey: Self.availableVersionKey)
            return
        }
        let version = remote.description
        availableVersion = version
        defaults.set(version, forKey: Self.availableVersionKey)
        let lastNotification = defaults.object(forKey: Self.lastNotificationKey) as? Date ?? .distantPast
        let notifiedVersion = defaults.string(forKey: Self.notifiedVersionKey)
        guard notifiedVersion != version || date.timeIntervalSince(lastNotification) >= Self.interval else { return }
        guard onAvailableRelease?(Release(version: version)) == true else { return }
        defaults.set(date, forKey: Self.lastNotificationKey)
        defaults.set(version, forKey: Self.notifiedVersionKey)
    }

    private struct LatestRelease: Decodable {
        let tagName: String

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
        }
    }
}

struct SemanticVersion: Comparable, CustomStringConvertible {
    let components: [Int]

    init?(_ text: String) {
        let trimmed = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let core = trimmed.split(separator: "-").first.map(String.init) ?? trimmed
        let parts = core.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0 != nil }) else { return nil }
        components = parts.compactMap { $0 } + Array(repeating: 0, count: 3 - parts.count)
    }

    var description: String { components.map(String.init).joined(separator: ".") }

    static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        lhs.components.lexicographicallyPrecedes(rhs.components)
    }
}
