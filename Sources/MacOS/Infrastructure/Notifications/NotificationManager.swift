import AppKit
import Foundation
import Observation
import OSLog
@preconcurrency import UserNotifications

@MainActor
@Observable
public final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = NotificationManager()

    private static nonisolated let logger = Logger(subsystem: "com.local.messengernative", category: "Notifications")

    public let isBundledApp: Bool
    public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    private var isRequestingAuthorization = false
    public var isEnabled: Bool = true {
        didSet { if !isEnabled { removeZaloReminders() } }
    }
    public var language: AppLanguage = .system
    private var l10n: L10n { L10n(language: language) }
    var disabledProviders: Set<MessagingProviderID> = [] {
        didSet { if disabledProviders.contains(.zalo) { removeZaloReminders() } }
    }
    func isEnabled(for provider: MessagingProviderID) -> Bool {
        isEnabled && !disabledProviders.contains(provider)
    }
    public var onOpenThread: (@MainActor (String, String?) -> Void)?
    var onOpenProviderThread: (@MainActor (MessagingProviderID, String, String?) -> Void)?
    var onOpenCall: (@MainActor (MessagingAccountID) -> Void)?

    private override init() {
        self.isBundledApp = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        super.init()
        if isBundledApp {
            UNUserNotificationCenter.current().delegate = self
            Task { await self.refreshAuthorizationStatus() }
        } else {
            Self.logger.warning("Running outside an .app bundle; UNUserNotificationCenter is disabled.")
        }
    }

    struct NotificationDisplayContent: Equatable, Sendable {
        let title: String
        let subtitle: String
        let body: String
    }

    static func shouldDeliverMessageNotification(isAppActive: Bool, isSelectedThread: Bool) -> Bool {
        !(isAppActive && isSelectedThread)
    }

    static func resolveMessageContent(
        threadTitle: String,
        senderName: String?,
        isGroup: Bool,
        body: String,
        fallbackBody: String,
        platformPrefix: String? = nil,
        formatGroupSubtitle: (String) -> String = { "To \($0)" }
    ) -> NotificationDisplayContent {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSender = senderName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedTitle = threadTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPrefix = platformPrefix?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        func applyPrefix(_ base: String) -> String {
            guard !trimmedPrefix.isEmpty else { return base }
            return base.isEmpty ? trimmedPrefix : "\(trimmedPrefix) • \(base)"
        }

        if isGroup, !trimmedSender.isEmpty, trimmedSender != trimmedTitle {
            let groupLabel = formatGroupSubtitle(trimmedTitle)
            let cleanedBody: String
            if trimmedBody.hasPrefix("\(trimmedSender): ") {
                cleanedBody = String(trimmedBody.dropFirst(trimmedSender.count + 2))
            } else {
                cleanedBody = trimmedBody
            }
            return NotificationDisplayContent(
                title: applyPrefix(trimmedSender),
                subtitle: groupLabel,
                body: cleanedBody.isEmpty ? fallbackBody : cleanedBody
            )
        }

        return NotificationDisplayContent(
            title: applyPrefix(trimmedTitle),
            subtitle: "",
            body: trimmedBody.isEmpty ? fallbackBody : trimmedBody
        )
    }

    @discardableResult
    public func refreshAuthorizationStatus() async -> UNAuthorizationStatus {
        guard isBundledApp else { return .denied }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
        return settings.authorizationStatus
    }

    public func requestAuthorizationIfNeeded(force: Bool = false) {
        guard isBundledApp, !isRequestingAuthorization else { return }
        isRequestingAuthorization = true
        Task { [weak self] in
            defer { self?.isRequestingAuthorization = false }
            guard let self else { return }
            let currentStatus = await self.refreshAuthorizationStatus()
            guard force || currentStatus == .notDetermined else { return }
            do {
                let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
                let updated = await self.refreshAuthorizationStatus()
                Self.logger.info("Notification authorization result: granted=\(granted, privacy: .public), status=\(updated.rawValue, privacy: .public)")
            } catch {
                Self.logger.error("Failed to request notification authorization: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    @discardableResult
    public func requestAuthorizationFromUser() async -> UNAuthorizationStatus {
        guard isBundledApp else { return .denied }
        guard !isRequestingAuthorization else { return authorizationStatus }
        isRequestingAuthorization = true
        defer { isRequestingAuthorization = false }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            let updated = await refreshAuthorizationStatus()
            Self.logger.info("User-triggered notification authorization: granted=\(granted, privacy: .public), status=\(updated.rawValue, privacy: .public)")
            return updated
        } catch {
            Self.logger.error("User-triggered notification authorization failed: \(error.localizedDescription, privacy: .public)")
            return await refreshAuthorizationStatus()
        }
    }

    public func openSystemNotificationSettings() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.local.messengernative"
        let candidates = [
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(bundleID)",
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.notifications"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    public func sendTestNotification() async throws {
        guard isBundledApp else {
            throw NSError(domain: "NotificationManager", code: 1, userInfo: [
                NSLocalizedDescriptionKey: l10n.notifications.errorRequiresBundle
            ])
        }
        let status = await refreshAuthorizationStatus()
        if status == .notDetermined {
            _ = await requestAuthorizationFromUser()
        }
        let finalStatus = await refreshAuthorizationStatus()
        guard finalStatus == .authorized || finalStatus == .provisional else {
            throw NSError(domain: "NotificationManager", code: 2, userInfo: [
                NSLocalizedDescriptionKey: l10n.notifications.errorPermissionDenied
            ])
        }
        let content = UNMutableNotificationContent()
        content.title = "Messenger"
        content.body = l10n.notifications.testBody
        content.sound = .default
        let request = UNNotificationRequest(identifier: "test_\(UUID().uuidString)", content: content, trigger: nil)
        try await UNUserNotificationCenter.current().add(request)
    }

    public static func badgeLabel(for unreadCount: Int) -> String? {
        unreadCount > 0 ? "\(unreadCount)" : nil
    }

    public func updateDockBadge(unreadCount: Int) {
        let clamped = max(0, unreadCount)
        let dockTile = NSApplication.shared.dockTile
        dockTile.badgeLabel = Self.badgeLabel(for: clamped)
        dockTile.display()
        if isBundledApp {
            Task {
                do {
                    try await UNUserNotificationCenter.current().setBadgeCount(clamped)
                } catch {
                    Self.logger.debug("Failed to update UNUserNotificationCenter badge count: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private func enqueue(_ request: UNNotificationRequest) {
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                Self.logger.error("Failed to deliver notification \(request.identifier, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func notifyIncomingCall(account: MessagingAccountID) {
        guard isBundledApp, isEnabled(for: account.provider) else { return }
        let content = UNMutableNotificationContent()
        content.title = l10n.notifications.incomingCallTitle(account.provider.title)
        content.body = l10n.notifications.incomingCallBody
        content.sound = .default
        content.userInfo = ["callProvider": account.provider.rawValue, "callAccount": account.value]
        let request = UNNotificationRequest(identifier: "call_\(account.provider.rawValue)_\(UUID().uuidString)",
                                            content: content, trigger: nil)
        enqueue(request)
    }

    public func notifyIncomingMessage(
        threadTitle: String,
        body: String,
        threadId: String,
        accountID: String? = nil,
        isSelectedThread: Bool = false,
        senderName: String? = nil,
        isGroup: Bool = false
    ) {
        guard isBundledApp, isEnabled(for: .messenger) else { return }
        guard Self.shouldDeliverMessageNotification(isAppActive: NSApp.isActive, isSelectedThread: isSelectedThread) else { return }

        let resolved = Self.resolveMessageContent(
            threadTitle: threadTitle,
            senderName: senderName,
            isGroup: isGroup,
            body: body,
            fallbackBody: l10n.notifications.sentAttachment,
            platformPrefix: MessagingProviderID.messenger.title,
            formatGroupSubtitle: { l10n.notifications.toGroup($0) }
        )
        let content = UNMutableNotificationContent()
        content.title = resolved.title
        content.subtitle = resolved.subtitle
        content.body = resolved.body
        content.sound = .default
        content.threadIdentifier = threadId
        var info = ["threadId": threadId]
        if let accountID { info["accountID"] = accountID }
        content.userInfo = info

        let request = UNNotificationRequest(
            identifier: "msg_\(threadId)_\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        enqueue(request)
    }

    func notifyZaloMessage(
        _ thread: Conversation,
        account: String,
        isSelectedThread: Bool = false,
        isGroup: Bool = false
    ) {
        guard isBundledApp, isEnabled(for: .zalo) else { return }
        guard Self.shouldDeliverMessageNotification(isAppActive: NSApp.isActive, isSelectedThread: isSelectedThread) else { return }
        let resolved = Self.resolveMessageContent(
            threadTitle: thread.title,
            senderName: thread.lastSenderName,
            isGroup: isGroup,
            body: thread.snippet,
            fallbackBody: l10n.notifications.newZaloMessage,
            platformPrefix: MessagingProviderID.zalo.title,
            formatGroupSubtitle: { l10n.notifications.toGroup($0) }
        )
        let content = UNMutableNotificationContent()
        content.title = resolved.title
        content.subtitle = resolved.subtitle
        content.body = resolved.body
        content.sound = .default
        content.threadIdentifier = "zalo:\(account):\(thread.id)"
        content.userInfo = ["provider": MessagingProviderID.zalo.rawValue, "threadId": thread.id, "accountID": account]
        let request = UNNotificationRequest(identifier: "zalo_msg_\(UUID().uuidString)", content: content, trigger: nil)
        enqueue(request)
    }

    func notifyInstagramMessage(
        _ thread: Conversation,
        account: String,
        isSelectedThread: Bool = false,
        isGroup: Bool = false
    ) {
        guard isBundledApp, isEnabled(for: .instagram) else { return }
        guard Self.shouldDeliverMessageNotification(isAppActive: NSApp.isActive, isSelectedThread: isSelectedThread) else { return }
        let resolved = Self.resolveMessageContent(
            threadTitle: thread.title,
            senderName: thread.lastSenderName,
            isGroup: isGroup,
            body: thread.snippet,
            fallbackBody: l10n.notifications.newInstagramMessage,
            platformPrefix: MessagingProviderID.instagram.title,
            formatGroupSubtitle: { l10n.notifications.toGroup($0) }
        )
        let content = UNMutableNotificationContent()
        content.title = resolved.title
        content.subtitle = resolved.subtitle
        content.body = resolved.body
        content.sound = .default
        content.threadIdentifier = "instagram:\(account):\(thread.id)"
        content.userInfo = ["provider": MessagingProviderID.instagram.rawValue, "threadId": thread.id, "accountID": account]
        let request = UNNotificationRequest(identifier: "ig_msg_\(UUID().uuidString)", content: content, trigger: nil)
        enqueue(request)
    }

    func scheduleZaloReminder(_ reminder: ZaloLocalReminder, account: String) async throws -> Bool {
        guard isBundledApp else { return false }
        let identifier = "zalo_reminder_\(account)_\(reminder.id)"
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        let delay = Double(reminder.remindAt) / 1000 - Date().timeIntervalSince1970
        guard isEnabled(for: .zalo), !reminder.completed, delay > 0 else { return false }
        let settings = await center.notificationSettings()
        guard isEnabled(for: .zalo), settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return false }
        let content = UNMutableNotificationContent()
        content.title = l10n.notifications.zaloReminderTitle
        content.body = reminder.title
        content.sound = .default
        content.userInfo = ["provider": MessagingProviderID.zalo.rawValue, "threadId": reminder.threadID, "accountID": account]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delay), repeats: false)
        try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
        return true
    }

    func removeZaloReminder(_ id: String, account: String) {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["zalo_reminder_\(account)_\(id)"])
    }

    func removeZaloReminders(account: String? = nil) {
        guard isBundledApp else { return }
        let prefix = account.map { "zalo_reminder_\($0)_" } ?? "zalo_reminder_"
        Task {
            let center = UNUserNotificationCenter.current()
            let requests = await center.pendingNotificationRequests()
            center.removePendingNotificationRequests(withIdentifiers: requests.map(\.identifier).filter { $0.hasPrefix(prefix) })
        }
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let provider = userInfo["callProvider"] as? String,
           let id = MessagingProviderID(rawValue: provider),
           let account = userInfo["callAccount"] as? String {
            Task { @MainActor in
                if id == .zalo {
                    if let appDelegate = AppDelegate.shared {
                        appDelegate.exitBackgroundMode(openWindowIfNeeded: true)
                    } else {
                        NSApp.activate(ignoringOtherApps: true)
                        AppDelegate.resolveMainWindow(from: NSApp.windows)?.makeKeyAndOrderFront(nil)
                    }
                } else {
                    self.onOpenCall?(MessagingAccountID(provider: id, value: account))
                }
            }
            completionHandler()
            return
        }
        let threadId = (userInfo["threadId"] as? String) ?? response.notification.request.content.threadIdentifier
        let accountID = userInfo["accountID"] as? String
        let provider = (userInfo["provider"] as? String).flatMap(MessagingProviderID.init(rawValue:))
        Task { @MainActor in
            if let appDelegate = AppDelegate.shared {
                appDelegate.exitBackgroundMode(openWindowIfNeeded: true)
            } else {
                NSApp.activate(ignoringOtherApps: true)
                if let win = AppDelegate.resolveMainWindow(from: NSApp.windows) {
                    win.makeKeyAndOrderFront(nil)
                }
            }
            if !threadId.isEmpty {
                if let provider { self.onOpenProviderThread?(provider, threadId, accountID) }
                else { self.onOpenThread?(threadId, accountID) }
            }
        }
        completionHandler()
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
