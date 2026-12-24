import AppKit
import Foundation
@preconcurrency import UserNotifications

@MainActor
public final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = NotificationManager()

    private let isBundledApp: Bool
    private var permissionRequested = false
    public var isEnabled: Bool = true {
        didSet { if !isEnabled { removeZaloReminders() } }
    }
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
        }
    }

    public func requestAuthorizationIfNeeded() {
        guard isBundledApp, !permissionRequested else { return }
        permissionRequested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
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
                try? await UNUserNotificationCenter.current().setBadgeCount(clamped)
            }
        }
    }

    func notifyIncomingCall(account: MessagingAccountID) {
        guard isBundledApp, isEnabled(for: account.provider) else { return }
        let content = UNMutableNotificationContent()
        content.title = "Incoming \(account.provider.title) call"
        content.body = "Open the call window to answer."
        content.sound = .default
        content.userInfo = ["callProvider": account.provider.rawValue, "callAccount": account.value]
        let request = UNNotificationRequest(identifier: "call_\(account.provider.rawValue)_\(UUID().uuidString)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    public func notifyIncomingMessage(threadTitle: String, body: String, threadId: String, accountID: String? = nil) {
        guard isBundledApp, isEnabled(for: .messenger) else { return }
        guard !NSApp.isActive else { return }

        let content = UNMutableNotificationContent()
        content.title = threadTitle
        content.body = body.isEmpty ? "Sent an attachment" : body
        content.sound = .default
        content.threadIdentifier = threadId
        var info = ["threadId": threadId]
        if let accountID { info["accountID"] = accountID }
        content.userInfo = info

        let request = UNNotificationRequest(
            identifier: "msg_\(threadId)_\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    func notifyZaloMessage(_ thread: Conversation, account: String, accountName: String) {
        guard isBundledApp, isEnabled(for: .zalo), !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = "\(thread.title) · \(accountName)"
        content.body = thread.snippet.isEmpty ? "Tin nhắn Zalo mới" : thread.snippet
        content.sound = .default
        content.threadIdentifier = "zalo:\(account):\(thread.id)"
        content.userInfo = ["provider": MessagingProviderID.zalo.rawValue, "threadId": thread.id, "accountID": account]
        let request = UNNotificationRequest(identifier: "zalo_msg_\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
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
        content.title = "Nhắc hẹn Zalo"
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
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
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
            NSApp.activate(ignoringOtherApps: true)
            if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
                win.makeKeyAndOrderFront(nil)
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
