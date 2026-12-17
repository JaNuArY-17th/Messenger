import Foundation

extension MessengerStore {
    public var accentTheme: AccentTheme {
        get { settingsService.accentTheme }
        set { settingsService.accentTheme = newValue }
        _modify { yield &settingsService.accentTheme }
    }
    public var bubbleDensity: BubbleDensity {
        get { settingsService.bubbleDensity }
        set { settingsService.bubbleDensity = newValue }
        _modify { yield &settingsService.bubbleDensity }
    }
    public var messageFontSize: Double {
        get { settingsService.messageFontSize }
        set { settingsService.messageFontSize = newValue }
        _modify { yield &settingsService.messageFontSize }
    }
    public var bubbleCornerRadius: Double {
        get { settingsService.bubbleCornerRadius }
        set { settingsService.bubbleCornerRadius = newValue }
        _modify { yield &settingsService.bubbleCornerRadius }
    }
    public var appLanguage: AppLanguage {
        get { settingsService.appLanguage }
        set { settingsService.appLanguage = newValue }
        _modify { yield &settingsService.appLanguage }
    }
    public var notificationsEnabled: Bool {
        get { settingsService.notificationsEnabled }
        set { settingsService.notificationsEnabled = newValue }
        _modify { yield &settingsService.notificationsEnabled }
    }
}
