import AppKit
import Engine
import MenuCatalog
@preconcurrency import UserNotifications
import os

@MainActor
final class BatchNotifier: NSObject {
    private enum Identifier {
        static let category = "batch"
        static let plainCategory = "batch-plain"
        static let showCategory = "batch-show"
        static let permissionCategory = "permission"
        static let batchPermissionCategory = "batch-permission"
        static let permissionShowCategory = "batch-permission-show"
        static let updateCategory = "update"
        static let openUpdate = "openUpdate"
        static let permissions = "permissions"
        static let permissionLocation = "permissionLocation"
        static let undo = "undo"
        static let show = "show"
        static let batchID = "batchID"
    }

    var onUndo: ((UUID) -> Void)?
    var onShow: ((UUID) -> Void)?
    var onDismissBatch: ((UUID) -> Void)?
    var onOpenUpdate: (() -> Void)?
    private let deliver: (UNNotificationRequest, @escaping @Sendable (Error?) -> Void) -> Void
    private let settings: SettingsStore
    private let center = UNUserNotificationCenter.current()
    private let logger = Logger(category: "notifications")

    init(
        settings: SettingsStore,
        deliver: @escaping (UNNotificationRequest, @escaping @Sendable (Error?) -> Void) -> Void = {
            UNUserNotificationCenter.current().add($0, withCompletionHandler: $1)
        }
    ) {
        self.deliver = deliver
        self.settings = settings
        super.init()
        center.delegate = self
        let undo = UNNotificationAction(
            identifier: Identifier.undo,
            title: String(localized: "Undo", comment: "Notification action that reverts a batch")
        )
        let show = UNNotificationAction(
            identifier: Identifier.show,
            title: String(localized: "Show in Finder", comment: "Notification action that reveals outputs"),
            options: [.foreground]
        )
        let permissions = UNNotificationAction(
            identifier: Identifier.permissions,
            title: String(localized: "Open Privacy Settings", comment: "Notification action for denied file access"),
            options: [.foreground]
        )
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Identifier.updateCategory,
                actions: [
                    UNNotificationAction(
                        identifier: Identifier.openUpdate,
                        title: String(localized: "Show Update", comment: "Update notification action"),
                        options: [.foreground])
                ], intentIdentifiers: []),
            UNNotificationCategory(
                identifier: Identifier.category, actions: [undo, show], intentIdentifiers: [],
                options: [.customDismissAction]),
            UNNotificationCategory(
                identifier: Identifier.plainCategory, actions: [], intentIdentifiers: [],
                options: [.customDismissAction]),
            UNNotificationCategory(
                identifier: Identifier.showCategory, actions: [show], intentIdentifiers: [],
                options: [.customDismissAction]),
            UNNotificationCategory(
                identifier: Identifier.permissionCategory, actions: [permissions], intentIdentifiers: [],
                options: [.customDismissAction]),
            UNNotificationCategory(
                identifier: Identifier.batchPermissionCategory, actions: [permissions, undo, show],
                intentIdentifiers: [], options: [.customDismissAction]),
            UNNotificationCategory(
                identifier: Identifier.permissionShowCategory, actions: [permissions, show], intentIdentifiers: [],
                options: [.customDismissAction]),
        ])
    }

    func requestAuthorization() async -> Bool {
        do {
            return try await center.requestAuthorization(options: [.alert, .sound])
        } catch {
            let failure = error as NSError
            logger.error(
                "Notification authorization failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
            return false
        }
    }

    func notify(_ outcome: BatchOutcome, fileNames: [String]? = nil) {
        let summary = BatchSummary(outcome, fileNames: fileNames)
        let content = UNMutableNotificationContent()
        content.title = summary.title
        content.body = summary.body
        content.categoryIdentifier = Identifier.plainCategory
        content.userInfo = [Identifier.batchID: outcome.batchID.uuidString]
        if outcome.record != nil {
            content.categoryIdentifier = outcome.record?.canUndo == true ? Identifier.category : Identifier.showCategory
        }
        if let location = outcome.outcomes.lazy.compactMap({ result -> PermissionLocation? in
            guard case .failed(.permissionDenied(let location)) = result else { return nil }
            return location
        }).first {
            content.categoryIdentifier =
                outcome.record == nil
                ? Identifier.permissionCategory
                : outcome.record?.canUndo == true
                    ? Identifier.batchPermissionCategory : Identifier.permissionShowCategory
            content.userInfo[Identifier.permissionLocation] = location.rawValue
        }
        post(content, id: outcome.batchID.uuidString)
    }

    func notifyStaleMenu() {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "The MacEase menu was updated", comment: "Stale menu notification title")
        content.body = String(localized: "Choose the item again.", comment: "Stale menu notification body")
        post(content, id: UUID().uuidString)
    }

    func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        post(content, id: UUID().uuidString)
    }

    @discardableResult
    func notifyUpdate(title: String, body: String) -> Bool {
        guard settings.notificationsEnabled else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Identifier.updateCategory
        post(content, id: "available-update")
        return true
    }

    func dismiss(batchID: UUID) {
        let identifier = batchID.uuidString
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    private func post(_ content: UNMutableNotificationContent, id: String) {
        guard settings.notificationsEnabled else { return }
        deliver(UNNotificationRequest(identifier: id, content: content, trigger: nil)) { [logger] error in
            if let error {
                let failure = error as NSError
                logger.error(
                    "Notification failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
                )
            }
        }
    }
}

extension BatchNotifier: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let action = response.actionIdentifier
        if response.notification.request.content.categoryIdentifier == Identifier.updateCategory {
            guard action == Identifier.openUpdate || action == UNNotificationDefaultActionIdentifier else { return }
            await MainActor.run { onOpenUpdate?() }
            return
        }
        if action == Identifier.permissions {
            guard
                let locationName = response.notification.request.content.userInfo[Identifier.permissionLocation]
                    as? String, let location = PermissionLocation(rawValue: locationName)
            else { return }
            await MainActor.run { SystemSettingsPane.open(SystemSettingsPane.permissionAccess(location)) }
            return
        }
        guard let idString = response.notification.request.content.userInfo[Identifier.batchID] as? String,
            let id = UUID(uuidString: idString)
        else { return }
        await MainActor.run {
            switch action {
            case UNNotificationDismissActionIdentifier: onDismissBatch?(id)
            case Identifier.undo: onUndo?(id)
            case Identifier.show, UNNotificationDefaultActionIdentifier: onShow?(id)
            default: break
            }
        }
    }
}
