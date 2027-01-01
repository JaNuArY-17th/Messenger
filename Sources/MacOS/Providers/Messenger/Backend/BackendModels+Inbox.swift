import Foundation

struct BackendThread: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let snippet: String
    let lastMessageOutgoing: Bool?
    let lastSenderName: String?
    let lastMessageKind: String?
    let lastAttachmentName: String?
    let avatarURL: String?
    let avatarMembers: [ConversationAvatarMember]?
    let updatedAt: Int64
    let unread: Bool
    let muted: Bool
    let isGroup: Bool?
    let isE2EE: Bool?
    let customEmoji: String?
    let customEmojiImageURL: String?

    init(
        id: String,
        title: String,
        snippet: String,
        lastMessageOutgoing: Bool? = nil,
        lastSenderName: String? = nil,
        lastMessageKind: String? = nil,
        lastAttachmentName: String? = nil,
        avatarURL: String? = nil,
        avatarMembers: [ConversationAvatarMember]? = nil,
        updatedAt: Int64,
        unread: Bool,
        muted: Bool,
        isGroup: Bool? = nil,
        isE2EE: Bool? = nil,
        customEmoji: String? = nil,
        customEmojiImageURL: String? = nil
    ) {
        self.id = id
        self.title = title
        self.snippet = snippet
        self.lastMessageOutgoing = lastMessageOutgoing
        self.lastSenderName = lastSenderName
        self.lastMessageKind = lastMessageKind
        self.lastAttachmentName = lastAttachmentName
        self.avatarURL = avatarURL
        self.avatarMembers = avatarMembers
        self.updatedAt = updatedAt
        self.unread = unread
        self.muted = muted
        self.isGroup = isGroup
        self.isE2EE = isE2EE
        self.customEmoji = customEmoji
        self.customEmojiImageURL = customEmojiImageURL
    }
}

struct BackendThreadPageCursor: Decodable, Sendable {
    let updatedAt: Int64
    let threadID: String
}

struct BackendThreadPage: Decodable, Sendable {
    let threads: [BackendThread]
    let nextCursor: BackendThreadPageCursor?
    let hasMore: Bool
    let unreadCount: Int
    let unreadMessageCount: Int?
}

struct BackendThreadBackfillSettings: Codable, Sendable, Equatable {
    let batchCount: Int
    let batchDelayMs: Int
    let status: String
    let regularCompleted: Bool
    let e2eeCompleted: Bool
    let regularPagesLoaded: Int
    let e2eePagesLoaded: Int
}

struct BackendFetchMoreThreadsResult: Decodable, Sendable {
    let state: String
    let threadsFetched: Int
    let hasMore: Bool
}



struct BackendUserSearchResult: Decodable, Sendable {
    let userID: String
    let title: String
    let avatarURL: String?
}

/// A locally synced group member. `isAdmin == nil` means Messenger has not
/// reported the admin role for this member yet — the UI must not guess.



struct ThreadParticipantList: Decodable, Sendable {
    let threadID: String
    let participants: [ThreadParticipant]
}

struct MuteRequest: Encodable, Sendable {
    let muted: Bool
}

struct ThreadBackfillUpdateRequest: Encodable, Sendable {
    let batchCount: Int
    let batchDelayMs: Int
}

struct OpenChatRequest: Encodable, Sendable {
    let userID: String
}

struct BackendMuteResult: Decodable, Sendable {
    let muted: Bool
}

public enum MessengerContactsSection: String, CaseIterable, Identifiable, Sendable {
    case people
    case groups

    public var id: String { rawValue }
}

public struct MessengerContactItem: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let avatarURL: String
    public let hasThread: Bool
    public let lastActivityMs: Int64
}

public struct MessengerGroupItem: Decodable, Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let avatarURL: String
    public let memberCount: Int
    public let updatedAt: Int64
}

public struct MessengerContactsDirectory: Decodable, Sendable {
    public let contacts: [MessengerContactItem]
    public let groups: [MessengerGroupItem]
}

struct OpenChatResult: Decodable, Sendable {
    let threadID: String
}
