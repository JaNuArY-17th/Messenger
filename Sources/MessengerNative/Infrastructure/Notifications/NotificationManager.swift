import AppKit
import Foundation
@preconcurrency import UserNotifications

@MainActor
public final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = NotificationManager()

    private let isBundledApp: Bool
    private var permissionRequested = false
    public var isEnabled: Bool = true
    public var onOpenThread: (@MainActor (String, String?) -> Void)?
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
        guard isBundledApp, isEnabled else { return }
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
        guard isBundledApp, isEnabled else { return }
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
                self.onOpenCall?(MessagingAccountID(provider: id, value: account))
            }
            completionHandler()
            return
        }
        let threadId = (userInfo["threadId"] as? String) ?? response.notification.request.content.threadIdentifier
        let accountID = userInfo["accountID"] as? String
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            if let win = NSApp.windows.first(where: { $0.canBecomeMain }) {
                win.makeKeyAndOrderFront(nil)
            }
            if !threadId.isEmpty {
                self.onOpenThread?(threadId, accountID)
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
