import Foundation

public struct AuthPromptInfo: Codable, Equatable, Sendable {
    public let stage: String
    public let title: String
    public let message: String
    public let errorMessage: String?
    public let continueAsName: String?
    public let requiresCodeInput: Bool
    public let canSwitchAccount: Bool

    public init(
        stage: String,
        title: String,
        message: String,
        errorMessage: String? = nil,
        continueAsName: String? = nil,
        requiresCodeInput: Bool = false,
        canSwitchAccount: Bool = false
    ) {
        self.stage = stage
        self.title = title
        self.message = message
        self.errorMessage = errorMessage
        self.continueAsName = continueAsName
        self.requiresCodeInput = requiresCodeInput
        self.canSwitchAccount = canSwitchAccount
    }
}

public enum AuthState: Equatable, Sendable {
    case loading
    case needsAuth(AuthPromptInfo)
    case ready
}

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

public struct EngineMetrics: Codable, Equatable, Sendable {
    public let domNodeCount: Int
    public let imageCount: Int
    public let svgCount: Int
    public let threadCount: Int
    public let messageCount: Int
    public let updatedAt: Double

    public static let empty = EngineMetrics(
        domNodeCount: 0,
        imageCount: 0,
        svgCount: 0,
        threadCount: 0,
        messageCount: 0,
        updatedAt: 0
    )

    public init(
        domNodeCount: Int,
        imageCount: Int,
        svgCount: Int,
        threadCount: Int,
        messageCount: Int,
        updatedAt: Double
    ) {
        self.domNodeCount = domNodeCount
        self.imageCount = imageCount
        self.svgCount = svgCount
        self.threadCount = threadCount
        self.messageCount = messageCount
        self.updatedAt = updatedAt
    }
}

public struct RemoteSearchResult: Identifiable, Codable, Hashable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let title: String
    public let avatarURL: String?

    public init(index: Int, title: String, avatarURL: String? = nil) {
        self.index = index
        self.title = title
        self.avatarURL = avatarURL
    }
}

public struct MessengerProfile: Codable, Equatable, Sendable {
    public let name: String
    public let avatarURL: String?

    public init(name: String, avatarURL: String? = nil) {
        self.name = name
        self.avatarURL = avatarURL
    }
}

public struct BridgePayload: Codable, Sendable {
    public let type: String
    public let authStatus: String?
    public let authReason: String?
    public let authPrompt: AuthPromptInfo?
    public let unreadTitleCount: Int?
    public let threads: [ThreadItem]?
    public let searchResults: [RemoteSearchResult]?
    public let profile: MessengerProfile?
    public let activeHeader: ActiveThreadHeader?
    public let messages: [ChatMessage]?
    public let isTyping: Bool?
    public let metrics: EngineMetrics?
    public let error: String?
    public let replyTarget: ReplyPreview?
    public let e2eeRestoreAvailable: Bool?
    public let e2eeRestoreMessage: String?
}
