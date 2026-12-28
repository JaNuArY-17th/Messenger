import Foundation

struct BackendMessage: Decodable, Identifiable, Sendable {
    let id: String
    let threadID: String
    let senderID: String
    let senderName: String?
    let senderAvatarURL: String?
    let body: String
    let timestamp: Int64
    let outgoing: Bool
    let deliveryStatus: String?
    let replyTo: ReplyPreview?
    let readReceipts: [MessageReadReceipt]?
    let reactions: [BackendReaction]
    let reactionDetails: [MessageReactionDetail]?
    let attachments: [MessageAttachment]
    let poll: PollContent?
    let isEdited: Bool?
    let isPinned: Bool?
    let canForward: Bool?
    let isAdmin: Bool?
    let mentions: [MessageMention]?
}

struct BackendMessagesPage: Decodable, Sendable {
    let theme: ConversationTheme?
    let threadEmoji: ThreadEmojiResponse?
    let messages: [BackendMessage]
    let hasMoreCached: Bool
    let hasMoreAfter: Bool?
    let historyState: String
    let hasMoreBefore: Bool?
    let connectionStatus: String
}

struct BackendHistoryLoadResult: Decodable, Sendable {
    let state: String
    let historyState: String
    let hasMoreBefore: Bool?
    let messagesFetched: Int
}

struct BackendReaction: Decodable, Sendable {
    let emoji: String
    let count: Int
    let actorIDs: [String]?
}

struct BackendTypingStatus: Decodable, Sendable {
    let isTyping: Bool
    let senders: [TypingSender]?
}

struct BackendTypingAck: Decodable, Sendable {
    let typing: Bool
    let encrypted: Bool?
}

struct BackendHistoryStatus: Decodable, Sendable {
    let available: Bool
    let enrolled: Bool
    let backfillState: String
    let state: String
}

struct BackendHistoryRestoreResult: Decodable, Sendable {
    let available: Bool?
    let enrolled: Bool?
    let backfillState: String?
    let state: String
    let error: String?
    let attemptsRemaining: Int?
}

struct BackendSyncEvent: Decodable, Sendable {
    let sequence: Int64
    let threadID: String
}

struct BackendSyncEventBatch: Decodable, Sendable {
    let cursor: Int64
    let resetRequired: Bool
    let connectionStatus: String?
    let events: [BackendSyncEvent]
}

struct BackendEventCursor: Decodable, Sendable {
    let cursor: Int64
}

struct BackendSendResult: Decodable, Sendable {
    let clientRequestID: String
    let state: String
    let offlineThreadingID: String?
    let messageID: String?
    let attachmentID: String?
}

struct BackendOutboxState: Decodable, Sendable {
    let state: String
}



struct BackendDraft: Decodable, Sendable {
    let body: String
}

struct SendTextRequest: Encodable, Sendable {
    let clientRequestID: String
    let threadID: String
    let body: String
    let replyToMessageID: String?
    let mentions: [MessageMention]?
}

struct TypingRequest: Encodable, Sendable {
    let typing: Bool
}

struct DraftRequest: Encodable, Sendable {
    let body: String
}

struct ReactionRequest: Encodable, Sendable {
    let threadID: String
    let messageID: String
    let emoji: String
}

struct EditMessageRequest: Encodable, Sendable {
    let threadID: String
    let text: String
}

struct UnsendMessageRequest: Encodable, Sendable {
    let threadID: String
    let scope: String
}

struct HistoryRequest: Encodable, Sendable {
    let beforeMessageID: String
}

struct HistoryRestoreRequest: Encodable, Sendable {
    let pin: String?
    let recoveryCode: String?
}

struct BackendMutationResult: Decodable, Sendable {
    let state: String
}

struct BackendProfile: Decodable, Sendable {
    let accountID: String
    let name: String
    let avatarURL: String
}
