import Foundation
import SwiftUI

public struct ConversationTheme: Codable, Equatable, Sendable {
    let wallpaper: String?
    let outgoing, incoming, outgoingText, incomingText, adminText: String?
    let composer, input, controls: String?
    let header, title, subtitle, headerButtons, background: String?
    var gradient: [String]? = nil

    func color(_ value: String?) -> Color? {
        guard let value, value.count == 7, value.first == "#",
              let rgb = UInt32(value.dropFirst(), radix: 16) else { return nil }
        return Color(red: Double((rgb >> 16) & 255) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    var gradientColors: [Color] { (gradient ?? []).compactMap { color($0) } }

    func contrastingText(on values: [String]) -> Color? {
        let luminances = values.compactMap { value -> Double? in
            guard value.count == 7, value.first == "#", let rgb = UInt32(value.dropFirst(), radix: 16) else { return nil }
            func linear(_ channel: UInt32) -> Double {
                let s = Double(channel) / 255
                return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear((rgb >> 16) & 255) + 0.7152 * linear((rgb >> 8) & 255) + 0.0722 * linear(rgb & 255)
        }
        guard !luminances.isEmpty else { return nil }
        return luminances.reduce(0, +) / Double(luminances.count) > 0.179 ? .black : .white
    }

    var wallpaperURL: String? {
        guard let wallpaper, let url = URL(string: wallpaper),
              url.scheme == "https", url.host?.lowercased().hasSuffix(".fbcdn.net") == true,
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return wallpaper
    }
}

public struct ActiveThreadHeader: Codable, Equatable, Sendable {
    public let threadId: String
    public let href: String
    public let title: String
    public let subtitle: String
    public let avatarURL: String?
    public let isGroup: Bool?
    public let isE2EE: Bool
    public internal(set) var theme: ConversationTheme?

    public init(
        threadId: String,
        href: String,
        title: String,
        subtitle: String = "",
        avatarURL: String? = nil,
        isGroup: Bool? = nil,
        isE2EE: Bool = false,
        theme: ConversationTheme? = nil
    ) {
        self.threadId = threadId
        self.href = href
        self.title = title
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.isGroup = isGroup
        self.isE2EE = isE2EE
        self.theme = theme
    }
}
