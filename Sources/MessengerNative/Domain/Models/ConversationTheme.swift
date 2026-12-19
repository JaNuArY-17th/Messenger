import Foundation

public struct ConversationTheme: Codable, Equatable, Sendable {
    let wallpaper: String?
    let outgoing, incoming, outgoingText, incomingText, adminText: String?
    let composer, input, controls: String?
    let header, title, subtitle, headerButtons, background: String?
    var gradient: [String]? = nil


}

public struct ActiveThreadHeader: Codable, Equatable, Sendable {
    public let threadId: String
    public let href: String
    public let title: String
    public let subtitle: String
    public let avatarURL: String?
    public let isGroup: Bool?
    public let isE2EE: Bool
    public internal(set) var customEmoji: String?
    public internal(set) var customEmojiImageURL: String?
    public internal(set) var theme: ConversationTheme?

    public init(
        threadId: String,
        href: String,
        title: String,
        subtitle: String = "",
        avatarURL: String? = nil,
        isGroup: Bool? = nil,
        isE2EE: Bool = false,
        customEmoji: String? = nil,
        customEmojiImageURL: String? = nil,
        theme: ConversationTheme? = nil
    ) {
        self.threadId = threadId
        self.href = href
        self.title = title
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.isGroup = isGroup
        self.isE2EE = isE2EE
        self.customEmoji = customEmoji
        self.customEmojiImageURL = customEmojiImageURL
        self.theme = theme
    }
}
