import AppKit
import Foundation
@preconcurrency import UserNotifications

@MainActor
public final class NotificationManager {
    public static let shared = NotificationManager()

    private let isBundledApp: Bool
    private var permissionRequested = false

    private init() {
        self.isBundledApp = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public func requestAuthorizationIfNeeded() {
        guard isBundledApp, !permissionRequested else { return }
        permissionRequested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    public func updateDockBadge(unreadCount: Int) {
        NSApp.dockTile.badgeLabel = unreadCount > 0 ? "\(unreadCount)" : nil
    }

    public func notifyIncomingMessage(threadTitle: String, body: String, threadId: String) {
        guard isBundledApp else { return }
        guard !NSApp.isActive else { return }

        let content = UNMutableNotificationContent()
        content.title = threadTitle
        content.body = body.isEmpty ? "Sent an attachment" : body
        content.sound = .default
        content.threadIdentifier = threadId

        let request = UNNotificationRequest(
            identifier: "msg_\(threadId)_\(Int(Date().timeIntervalSince1970))",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}
