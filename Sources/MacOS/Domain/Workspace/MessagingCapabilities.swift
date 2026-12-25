import Foundation

struct MessagingCapabilities: OptionSet, Sendable {
    let rawValue: UInt32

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
}
