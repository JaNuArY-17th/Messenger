import Foundation

public struct ConversationTheme: Codable, Equatable, Sendable {
    let themeId: Int64?
    let name: String?
    let appColorMode: String?
    let wallpaper: String?
    let outgoing, incoming, outgoingText, incomingText, adminText, quotedIncoming: String?
    let composer, input, controls, composerSecondaryButton, placeholder: String?
    let header, title, subtitle, tertiaryText, headerButtons, background: String?
    let deliveryReceipt, primaryButton, hotLike: String?
    var gradient: [String]? = nil

    public init(
        themeId: Int64? = nil,
        name: String? = nil,
        appColorMode: String? = nil,
        wallpaper: String? = nil,
        outgoing: String? = nil,
        incoming: String? = nil,
        outgoingText: String? = nil,
        incomingText: String? = nil,
        adminText: String? = nil,
        quotedIncoming: String? = nil,
        composer: String? = nil,
        input: String? = nil,
        controls: String? = nil,
        composerSecondaryButton: String? = nil,
        placeholder: String? = nil,
        header: String? = nil,
        title: String? = nil,
        subtitle: String? = nil,
        tertiaryText: String? = nil,
        headerButtons: String? = nil,
        background: String? = nil,
        deliveryReceipt: String? = nil,
        primaryButton: String? = nil,
        hotLike: String? = nil,
        gradient: [String]? = nil
    ) {
        self.themeId = themeId
        self.name = name
        self.appColorMode = appColorMode
        self.wallpaper = wallpaper
        self.outgoing = outgoing
        self.incoming = incoming
        self.outgoingText = outgoingText
        self.incomingText = incomingText
        self.adminText = adminText
        self.quotedIncoming = quotedIncoming
        self.composer = composer
        self.input = input
        self.controls = controls
        self.composerSecondaryButton = composerSecondaryButton
        self.placeholder = placeholder
        self.header = header
        self.title = title
        self.subtitle = subtitle
        self.tertiaryText = tertiaryText
        self.headerButtons = headerButtons
        self.background = background
        self.deliveryReceipt = deliveryReceipt
        self.primaryButton = primaryButton
        self.hotLike = hotLike
        self.gradient = gradient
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
