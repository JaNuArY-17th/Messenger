import Foundation

extension WorkspaceStore {
    var l10n: L10n { L10n(language: appLanguage) }
    var accentTheme: AccentTheme {
        get { settingsService.accentTheme }
        set { settingsService.accentTheme = newValue }
    }
    var lastCustomAccentHex: String {
        get { settingsService.lastCustomAccentHex }
        set { settingsService.lastCustomAccentHex = newValue }
    }
    var recentAccentColors: [String] {
        settingsService.recentAccentColors
    }
    func recordRecentAccentColor(_ hex: String) {
        settingsService.recordRecentAccentColor(hex)
    }
    var appLanguage: AppLanguage {
        get { settingsService.appLanguage }
        set { settingsService.appLanguage = newValue }
    }
    var bubbleCornerRadius: Double {
        get { settingsService.bubbleCornerRadius }
        set { settingsService.bubbleCornerRadius = newValue }
    }
    var bubbleDensity: BubbleDensity {
        get { settingsService.bubbleDensity }
        set { settingsService.bubbleDensity = newValue }
    }
    var messageFontSize: Double {
        get { settingsService.messageFontSize }
        set { settingsService.messageFontSize = newValue }
    }
    var notificationsEnabled: Bool {
        get { settingsService.notificationsEnabled }
        set {
            settingsService.notificationsEnabled = newValue
            if newValue, settingsService.isNotificationsEnabled(for: .zalo), let zalo = zaloSession {
                Task { await zalo.rescheduleLocalReminders() }
            }
        }
    }
    func isNotificationsEnabled(for provider: MessagingProviderID) -> Bool {
        settingsService.isNotificationsEnabled(for: provider)
    }
    func isPlatformNotificationToggleOn(for provider: MessagingProviderID) -> Bool {
        !settingsService.disabledNotificationProviders.contains(provider)
    }
    func setNotificationsEnabled(_ enabled: Bool, for provider: MessagingProviderID) {
        settingsService.setNotificationsEnabled(enabled, for: provider)
        if enabled, provider == .zalo, settingsService.notificationsEnabled, let zalo = zaloSession {
            Task { await zalo.rescheduleLocalReminders() }
        }
    }
}
