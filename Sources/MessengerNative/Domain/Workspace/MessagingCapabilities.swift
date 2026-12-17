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

    static let messenger: Self = [
        .attachments, .stickers, .gifs, .replies, .reactions,
        .editing, .unsending, .forwarding, .polls
    ]
}
