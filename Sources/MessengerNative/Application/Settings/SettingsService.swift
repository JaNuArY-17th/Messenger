import Foundation
import Observation

@MainActor
@Observable
final class SettingsService {
    enum PrefKey {
        static let accentTheme = "messenger.pref.accentTheme"
        static let bubbleDensity = "messenger.pref.bubbleDensity"
        static let messageFontSize = "messenger.pref.messageFontSize"
        static let bubbleCornerRadius = "messenger.pref.bubbleCornerRadius"
        static let appLanguage = "messenger.pref.appLanguage"
        static let notificationsEnabled = "messenger.pref.notificationsEnabled"
        static let disabledNotificationProviders = "messenger.pref.disabledNotificationProviders"
    }

    var accentTheme: AccentTheme {
        didSet { UserDefaults.standard.set(accentTheme.rawValue, forKey: PrefKey.accentTheme) }
    }
    var bubbleDensity: BubbleDensity {
        didSet { UserDefaults.standard.set(bubbleDensity.rawValue, forKey: PrefKey.bubbleDensity) }
    }
    var messageFontSize: Double {
        didSet { UserDefaults.standard.set(messageFontSize, forKey: PrefKey.messageFontSize) }
    }
    var bubbleCornerRadius: Double {
        didSet { UserDefaults.standard.set(bubbleCornerRadius, forKey: PrefKey.bubbleCornerRadius) }
    }
    var appLanguage: AppLanguage {
        didSet { UserDefaults.standard.set(appLanguage.rawValue, forKey: PrefKey.appLanguage) }
    }
    var notificationsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(notificationsEnabled, forKey: PrefKey.notificationsEnabled)
            NotificationManager.shared.isEnabled = notificationsEnabled
        }
    }
    var disabledNotificationProviders: Set<MessagingProviderID> {
        didSet {
            let raw = disabledNotificationProviders.map(\.rawValue).sorted()
            UserDefaults.standard.set(raw, forKey: PrefKey.disabledNotificationProviders)
            NotificationManager.shared.disabledProviders = disabledNotificationProviders
        }
    }

    func isNotificationsEnabled(for provider: MessagingProviderID) -> Bool {
        notificationsEnabled && !disabledNotificationProviders.contains(provider)
    }

    func setNotificationsEnabled(_ enabled: Bool, for provider: MessagingProviderID) {
        if enabled {
            disabledNotificationProviders.remove(provider)
        } else {
            disabledNotificationProviders.insert(provider)
        }
    }

    init() {
        let defaults = UserDefaults.standard
        self.accentTheme = defaults.string(forKey: PrefKey.accentTheme).flatMap(AccentTheme.init(rawValue:)) ?? .messengerBlue
        self.bubbleDensity = defaults.string(forKey: PrefKey.bubbleDensity).flatMap(BubbleDensity.init(rawValue:)) ?? .comfortable
        let savedFontSize = defaults.double(forKey: PrefKey.messageFontSize)
        self.messageFontSize = savedFontSize > 0 ? savedFontSize : 14.0
        let savedRadius = defaults.double(forKey: PrefKey.bubbleCornerRadius)
        self.bubbleCornerRadius = savedRadius > 0 ? savedRadius : 18.0
        self.appLanguage = defaults.string(forKey: PrefKey.appLanguage).flatMap(AppLanguage.init(rawValue:)) ?? .system
        self.notificationsEnabled = defaults.object(forKey: PrefKey.notificationsEnabled) as? Bool ?? true
        let disabledRaw = defaults.stringArray(forKey: PrefKey.disabledNotificationProviders) ?? []
        let disabledSet = Set(disabledRaw.compactMap(MessagingProviderID.init(rawValue:)))
        self.disabledNotificationProviders = disabledSet
        NotificationManager.shared.disabledProviders = disabledSet

    }
}
