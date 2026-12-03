import AppKit
import Engine
import FinderSync
import ServiceManagement
import UserNotifications
import os

enum SystemSettingsPane {
    static let accessibility = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    static let automation = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    static let filesAndFolders = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")
    static let fullDiskAccess = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    static let notifications = Bundle.main.bundleIdentifier.flatMap {
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\($0)")
    }

    static func permissionAccess(_ location: PermissionLocation) -> URL? {
        switch location {
        case .desktop, .documents, .downloads, .removableVolume, .networkVolume: filesAndFolders
        case .trash, .other: fullDiskAccess
        }
    }

    static func open(_ url: URL?) {
        guard let url else {
            Logger(category: "settings").fault("System Settings link is malformed")
            return
        }
        NSWorkspace.shared.open(url)
    }
}

enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isOn: Bool { status == .enabled || status == .requiresApproval }

    static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}

extension UNUserNotificationCenter {
    static func authorizationStatus() async -> UNAuthorizationStatus {
        await current().notificationSettings().authorizationStatus
    }
}

enum FinderExtensionSwitchError: LocalizedError, Equatable {
    case refused
    case unchanged

    var errorDescription: String? {
        switch self {
        case .refused:
            String(
                localized:
                    "MacEase couldn’t turn on its Finder extension by itself. Turn on MacEase in the System Settings window that opened."
            )
        case .unchanged:
            String(
                localized:
                    "macOS didn’t confirm that the Finder extension is on. Turn on MacEase in the System Settings window that opened."
            )
        }
    }
}

extension FIFinderSyncController {
    static let pluginkit = URL(fileURLWithPath: "/usr/bin/pluginkit")

    /// pluginkit exits 0 even for unknown IDs.
    static func turnOnExtension(
        tool: URL = pluginkit, isEnabled: () -> Bool = { isExtensionEnabled }
    ) async throws(FinderExtensionSwitchError) {
        guard let app = Bundle.main.bundleIdentifier else { throw .refused }
        let switcher = Process()
        switcher.executableURL = tool
        switcher.arguments = ["-e", "use", "-i", app + ".FinderSync"]
        let status: Int32
        do {
            status = try await withCheckedThrowingContinuation { continuation in
                switcher.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do { try switcher.run() } catch { continuation.resume(throwing: error) }
            }
        } catch {
            Logger(category: "extension").error(
                "pluginkit failed to start: \(error.localizedDescription, privacy: .public)")
            throw .refused
        }
        guard status == 0 else {
            Logger(category: "extension").error("pluginkit exited with \(status, privacy: .public)")
            throw .refused
        }
        guard isEnabled() else {
            Logger(category: "extension").error("Finder extension still off after pluginkit")
            throw .unchanged
        }
    }
}
