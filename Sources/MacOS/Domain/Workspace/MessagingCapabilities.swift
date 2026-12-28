import Foundation

struct MessagingCapabilities: OptionSet, Sendable {
    let rawValue: UInt64

    static let attachments = Self(rawValue: 1 << 0)
    static let stickers = Self(rawValue: 1 << 1)
    static let gifs = Self(rawValue: 1 << 2)
    static let replies = Self(rawValue: 1 << 3)
    static let reactions = Self(rawValue: 1 << 4)
    static let editing = Self(rawValue: 1 << 5)
    static let unsending = Self(rawValue: 1 << 6)
    static let forwarding = Self(rawValue: 1 << 7)
    static let polls = Self(rawValue: 1 << 8)

    static let groups = Self(rawValue: 1 << 10)
    static let conversationManagement = Self(rawValue: 1 << 9)
    static let pinning = Self(rawValue: 1 << 11)
    static let groupManagement = Self(rawValue: 1 << 12)
    static let messageRequests = Self(rawValue: 1 << 13)
    static let deletion = Self(rawValue: 1 << 14)
    static let blocking = Self(rawValue: 1 << 15)
    static let outboxResolution = Self(rawValue: 1 << 16)
    static let textRepliesOnly = Self(rawValue: 1 << 17)
    static let mentions = Self(rawValue: 1 << 18)
    static let contacts = Self(rawValue: 1 << 19)

    // Telegram-exclusive capability flags
    static let channels = Self(rawValue: 1 << 20)
    static let forumTopics = Self(rawValue: 1 << 21)
    static let chatFolders = Self(rawValue: 1 << 22)
    static let scheduledMessages = Self(rawValue: 1 << 23)
    static let silentMessages = Self(rawValue: 1 << 24)
    static let spoilers = Self(rawValue: 1 << 25)
    static let videoNotes = Self(rawValue: 1 << 26)
    static let savedMessages = Self(rawValue: 1 << 27)
    static let botCommands = Self(rawValue: 1 << 28)
    static let autoDeleteTimer = Self(rawValue: 1 << 29)
    static let quizPolls = Self(rawValue: 1 << 30)
    static let channelComments = Self(rawValue: 1 << 31)
    static let customEmoji = Self(rawValue: 1 << 32)
    static let forwardPrivacy = Self(rawValue: 1 << 33)

    // WhatsApp-exclusive capability flags (bits 34..51)
    static let pairPhone = Self(rawValue: 1 << 34)
    static let historySync = Self(rawValue: 1 << 35)
    static let communities = Self(rawValue: 1 << 36)
    static let newsletters = Self(rawValue: 1 << 37)
    static let statusStories = Self(rawValue: 1 << 38)
    static let broadcastLists = Self(rawValue: 1 << 39)
    static let viewOnce = Self(rawValue: 1 << 40)
    static let disappearingMessages = Self(rawValue: 1 << 41)
    static let starredMessages = Self(rawValue: 1 << 42)
    static let keepInChat = Self(rawValue: 1 << 43)
    static let groupSafetyControls = Self(rawValue: 1 << 44)
    static let locationMessages = Self(rawValue: 1 << 45)
    static let contactCards = Self(rawValue: 1 << 46)
    static let playedReceipts = Self(rawValue: 1 << 47)
    static let numberLookup = Self(rawValue: 1 << 48)
    static let privacyControls = Self(rawValue: 1 << 49)
    static let labels = Self(rawValue: 1 << 50)
    static let lidResolution = Self(rawValue: 1 << 51)

    static let zalo: Self = [
        .attachments, .stickers, .replies, .reactions, .unsending, .forwarding,
        .polls, .groups, .pinning, .groupManagement, .deletion, .blocking,
        .outboxResolution, .mentions, .contacts
    ]
    static let instagram: Self = [.attachments, .stickers, .replies, .reactions, .editing, .unsending, .forwarding, .groups, .pinning, .groupManagement, .messageRequests, .deletion, .blocking, .outboxResolution, .mentions]

    static let messenger: Self = [
        .attachments, .stickers, .gifs, .replies, .reactions,
        .editing, .unsending, .forwarding, .polls, .conversationManagement, .groups, .pinning, .groupManagement, .messageRequests, .deletion, .blocking, .mentions
    ]

    static let telegram: Self = [
        .attachments, .stickers, .replies, .reactions, .editing, .unsending,
        .forwarding, .polls, .conversationManagement, .groups, .pinning,
        .groupManagement, .deletion, .blocking, .mentions, .contacts,
        .channels, .forumTopics, .chatFolders, .scheduledMessages,
        .silentMessages, .spoilers, .videoNotes, .savedMessages,
        .botCommands, .autoDeleteTimer, .quizPolls, .channelComments,
        .customEmoji, .forwardPrivacy
    ]

    static let whatsapp: Self = [
        .attachments, .stickers, .replies, .reactions, .editing, .unsending,
        .forwarding, .polls, .conversationManagement, .groups, .pinning,
        .groupManagement, .deletion, .blocking, .mentions, .contacts,
        .pairPhone, .historySync, .communities, .newsletters, .statusStories,
        .broadcastLists, .viewOnce, .disappearingMessages, .starredMessages,
        .keepInChat, .groupSafetyControls, .locationMessages, .contactCards,
        .playedReceipts, .numberLookup, .privacyControls, .labels,
        .lidResolution
    ]
}
