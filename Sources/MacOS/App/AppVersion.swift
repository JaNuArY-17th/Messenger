import Foundation

enum AppVersion {
    private static func value(_ key: String) -> String? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var version: String { value("CFBundleShortVersionString") ?? "1.0.3" }

    static var displayName: String {
        guard let channel = value("MessengerReleaseChannel"), !channel.isEmpty else { return version }
        return "\(version) (\(channel))"
    }
}
