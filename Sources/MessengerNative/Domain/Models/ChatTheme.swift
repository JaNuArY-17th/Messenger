import Foundation

public struct ChatTheme: Codable, Equatable, Sendable {
    public let backgroundColorHex: String?
    public let backgroundGradientHexes: [String]
    public let backgroundImageURL: String?
    public let outgoingBubbleHexes: [String]
    public let outgoingTextHex: String?
    public let incomingBubbleHex: String?
    public let incomingTextHex: String?
    public let accentHex: String?
    public let quickReactionEmoji: String?

    public init(
        backgroundColorHex: String? = nil,
        backgroundGradientHexes: [String] = [],
        backgroundImageURL: String? = nil,
        outgoingBubbleHexes: [String] = [],
        outgoingTextHex: String? = nil,
        incomingBubbleHex: String? = nil,
        incomingTextHex: String? = nil,
        accentHex: String? = nil,
        quickReactionEmoji: String? = nil
    ) {
        self.backgroundColorHex = backgroundColorHex
        self.backgroundGradientHexes = backgroundGradientHexes
        self.backgroundImageURL = backgroundImageURL
        self.outgoingBubbleHexes = outgoingBubbleHexes
        self.outgoingTextHex = outgoingTextHex
        self.incomingBubbleHex = incomingBubbleHex
        self.incomingTextHex = incomingTextHex
        self.accentHex = accentHex
        self.quickReactionEmoji = quickReactionEmoji
    }
}

public struct ActiveThreadHeader: Codable, Equatable, Sendable {
    public let threadId: String
    public let href: String
    public let title: String
    public let subtitle: String
    public let avatarURL: String?
    public let isE2EE: Bool
    public let theme: ChatTheme?

    public init(
        threadId: String,
        href: String,
        title: String,
        subtitle: String = "",
        avatarURL: String? = nil,
        isE2EE: Bool = false,
        theme: ChatTheme? = nil
    ) {
        self.threadId = threadId
        self.href = href
        self.title = title
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.isE2EE = isE2EE
        self.theme = theme
    }
}
