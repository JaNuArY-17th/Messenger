import Foundation
import Observation

@MainActor
@Observable
final class SettingsService {
    enum PrefKey {
        static let accentTheme = "messenger.pref.accentTheme"
        static let customAccentHex = "messenger.pref.customAccentHex"
        static let recentAccentColors = "messenger.pref.recentAccentColors"
        static let bubbleDensity = "messenger.pref.bubbleDensity"
        static let messageFontSize = "messenger.pref.messageFontSize"
        static let bubbleCornerRadius = "messenger.pref.bubbleCornerRadius"
        static let appLanguage = "messenger.pref.appLanguage"
        static let notificationsEnabled = "messenger.pref.notificationsEnabled"
        static let disabledNotificationProviders = "messenger.pref.disabledNotificationProviders"
    }

    var accentTheme: AccentTheme {
        didSet {
            UserDefaults.standard.set(accentTheme.rawValue, forKey: PrefKey.accentTheme)
            if let hex = accentTheme.customHex, lastCustomAccentHex != hex {
                lastCustomAccentHex = hex
            }
        }
    }
    var lastCustomAccentHex: String {
        didSet {
            let normalized = AccentColorValue(hex: lastCustomAccentHex)?.hexString ?? AccentTheme.defaultCustomHex
            UserDefaults.standard.set(normalized, forKey: PrefKey.customAccentHex)
        }
    }
    var recentAccentColors: [String] {
        didSet {
            UserDefaults.standard.set(recentAccentColors, forKey: PrefKey.recentAccentColors)
        }
    }
    func recordRecentAccentColor(_ hex: String) {
        guard let normalized = AccentColorValue(hex: hex)?.hexString else { return }
        var updated = recentAccentColors.filter { $0 != normalized }
        updated.insert(normalized, at: 0)
        if updated.count > 8 {
            updated = Array(updated.prefix(8))
        }
        recentAccentColors = updated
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
        didSet {
            UserDefaults.standard.set(appLanguage.rawValue, forKey: PrefKey.appLanguage)
            NotificationManager.shared.language = appLanguage
        }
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
        let savedCustomHex = defaults.string(forKey: PrefKey.customAccentHex)
            .flatMap { AccentColorValue(hex: $0)?.hexString } ?? AccentTheme.defaultCustomHex
        let loadedTheme = defaults.string(forKey: PrefKey.accentTheme).flatMap(AccentTheme.init(rawValue:)) ?? .messengerBlue
        self.lastCustomAccentHex = loadedTheme.customHex ?? savedCustomHex
        self.accentTheme = loadedTheme
        let savedRecents = defaults.stringArray(forKey: PrefKey.recentAccentColors) ?? []
        self.recentAccentColors = Array(
            savedRecents.compactMap { AccentColorValue(hex: $0)?.hexString }.prefix(8)
        )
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
        NotificationManager.shared.language = self.appLanguage
        NotificationManager.shared.isEnabled = self.notificationsEnabled
        NotificationManager.shared.disabledProviders = disabledSet

    }
}
