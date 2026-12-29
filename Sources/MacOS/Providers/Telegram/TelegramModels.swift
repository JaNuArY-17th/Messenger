import Foundation

enum TelegramError: LocalizedError, Equatable {
    case unsupported
    case invalidSession
    case missingCredentials
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .unsupported: "This action is unavailable for Telegram."
        case .invalidSession: "Sign in to Telegram again."
        case .missingCredentials: "Enter your Telegram API ID and API Hash from my.telegram.org/apps."
        case .serverError(let message): message
        }
    }
}

struct TelegramHealth: Decodable, Sendable {
    let status: String
    let connectionStatus: String?
    let protocolVersion: Int?
}

struct TelegramStatus: Decodable, Sendable {
    let authenticated: Bool
    let connected: Bool
    let connectionState: String?
    let accountId: String?
    let username: String?
    let displayName: String?
    let phone: String?
    let avatarUrl: String?
    let isPremium: Bool?
    let hasApiCredentials: Bool
    let authStep: String
    let qrUrl: String?
    let qrExpiresAt: Int64?
    let error: String?
    let revision: Int64

    var profile: MessagingProfile? {
        guard authenticated else { return nil }
        let name = (displayName?.isEmpty == false ? displayName : nil)
            ?? (username.map { "@\($0)" })
            ?? phone
            ?? "Telegram"
        return MessagingProfile(
            name: name,
            avatarURL: TelegramMediaLoader.normalizedURLString(avatarUrl),
            username: username,
            nickname: nil
        )
    }
}

struct TelegramQRStart: Decodable, Sendable {
    let qrUrl: String
    let expiresAt: Int64?
    let status: String?
}

struct TelegramRevision: Decodable, Sendable {
    let revision: Int64
}

struct TelegramFolder: Identifiable, Codable, Hashable, Sendable {
    let id: Int
    let title: String
    let emoji: String?
    let pinnedThreadIds: [String]?
    let includeContacts: Bool?
    let includeGroups: Bool?
    let includeChannels: Bool?
    let includeBots: Bool?
    let excludeMuted: Bool?
    let excludeArchived: Bool?
}

struct TelegramCallbackResponse: Decodable, Sendable {
    let message: String?
    let alert: Bool?
    let url: String?
    let cacheTime: Int?
}

struct TelegramThread: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let type: String
    let username: String?
    let avatarUrl: String?
    let isVerified: Bool?
    let isForum: Bool?
    let isBroadcast: Bool?
    let isPinned: Bool?
    let isMuted: Bool?
    let isArchived: Bool?
    let unreadCount: Int?
    let memberCount: Int?
    let lastMessagePreview: String?
    let lastMessageTimestamp: Int64?
    let autoDeleteSeconds: Int?
    let folderIds: [Int]?
    let lastSeenText: String?

    var isGroup: Bool { type == "group" || type == "supergroup" }
    var isChannel: Bool { type == "channel" || isBroadcast == true }
    var isSavedMessages: Bool { type == "saved" }

    var conversation: Conversation {
        let timestampMs = normalizedMilliseconds(lastMessageTimestamp)
        let unread = unreadCount ?? 0
        return Conversation(
            id: id,
            href: username.map { "https://t.me/\($0)" } ?? "tg://resolve?peer=\(id)",
            title: title,
            snippet: lastMessagePreview ?? "",
            timestampText: timestampMs.map { TelegramDates.inbox($0) } ?? "",
            avatarURL: TelegramMediaLoader.normalizedURLString(avatarUrl),
            memberCount: memberCount,
            isUnread: unread > 0,
            isMuted: isMuted ?? false,
            lastActivityTimestampMs: timestampMs,
            unreadCount: unread,
            folder: (isArchived == true) ? "ARCHIVED" : "INBOX"
        )
    }
}

struct TelegramInboxPage: Decodable, Sendable {
    let threads: [TelegramThread]
    let folders: [TelegramFolder]?
    let hasMore: Bool?
    let nextCursor: String?
    let revision: Int64?
}

struct TelegramEntity: Codable, Hashable, Sendable {
    let type: String
    let offset: Int
    let length: Int
    let url: String?
    let language: String?
    let customEmojiId: String?
}

struct TelegramMedia: Codable, Hashable, Sendable {
    let kind: String
    let mimeType: String?
    let fileName: String?
    let size: Int64?
    let width: Int?
    let height: Int?
    let duration: Double?
    let waveform: Data?
    let isAnimatedSticker: Bool?
    let isVideoSticker: Bool?
    let hasSpoiler: Bool?
    let url: String?

    func attachment(id: String) -> MessageAttachment {
        let mappedKind: String
        switch kind {
        case "photo": mappedKind = "image"
        case "voice": mappedKind = "audio"
        case "video_note": mappedKind = "video"
        case "document": mappedKind = "file"
        default: mappedKind = kind
        }
        let aspectRatio: Double?
        if let w = width, let h = height, w > 0, h > 0 {
            aspectRatio = Double(w) / Double(h)
        } else {
            aspectRatio = nil
        }
        return MessageAttachment(
            id: id,
            kind: mappedKind,
            url: url ?? "",
            aspectRatio: aspectRatio,
            title: fileName,
            previewURL: nil,
            mimeType: mimeType,
            fileSize: size,
            durationMs: duration.map { Int($0 * 1000) }
        )
    }
}

struct TelegramReaction: Codable, Hashable, Sendable {
    let emoji: String
    let count: Int
    let chosen: Bool?
    let isCustom: Bool?
    let customEmojiId: String?
}

struct TelegramPollOption: Codable, Hashable, Sendable {
    let text: String
    let voters: Int?
    let chosen: Bool?
    let correct: Bool?
}

struct TelegramPoll: Codable, Hashable, Sendable {
    let id: String?
    let question: String
    let options: [TelegramPollOption]
    let isQuiz: Bool?
    let isMultiple: Bool?
    let isAnonymous: Bool?
    let isClosed: Bool?
    let totalVoters: Int?
    let correctOptionIndex: Int?
    let explanation: String?

    var pollContent: PollContent {
        pollContent(messageId: nil)
    }

    func pollContent(messageId: String?) -> PollContent {
        let seed = messageId.map { "\($0):\(question)" } ?? question
        let numericID = id.flatMap(Int64.init) ?? stablePollID(for: seed)
        return PollContent(
            pollID: numericID,
            question: question,
            options: options.enumerated().map { idx, opt in
                PollOptionContent(
                    optionID: Int64(idx),
                    text: opt.text,
                    voteCount: opt.voters ?? 0,
                    voted: opt.chosen ?? false
                )
            }
        )
    }
}

struct TelegramBotButton: Codable, Hashable, Sendable {
    let text: String
    let data: String?
    let url: String?
}

struct TelegramMessage: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let threadId: String
    let senderId: String
    let senderName: String
    let senderAvatarUrl: String?
    let isOutgoing: Bool
    let timestamp: Int64
    let text: String
    let entities: [TelegramEntity]?
    let replyToId: String?
    let topicId: Int?
    let editTimestamp: Int64?
    let isPinned: Bool?
    let isSilent: Bool?
    let hasSpoiler: Bool?
    let viewCount: Int?
    let forwardFrom: String?
    let media: TelegramMedia?
    let reactions: [TelegramReaction]?
    let poll: TelegramPoll?
    let buttons: [[TelegramBotButton]]?

    enum CodingKeys: String, CodingKey {
        case id, threadId, senderId, senderName, senderAvatarUrl, isOutgoing, timestamp, text, entities
        case replyToId, topicId, editTimestamp, isPinned, isSilent, hasSpoiler
        case viewCount, forwardFrom, media, reactions, poll, buttons
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try decodeLossyString(c, forKey: .id)
        threadId = try c.decode(String.self, forKey: .threadId)
        senderId = try decodeLossyStringIfPresent(c, forKey: .senderId) ?? ""
        senderName = try c.decodeIfPresent(String.self, forKey: .senderName) ?? ""
        senderAvatarUrl = try c.decodeIfPresent(String.self, forKey: .senderAvatarUrl)
        isOutgoing = try c.decodeIfPresent(Bool.self, forKey: .isOutgoing) ?? false
        timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        entities = try c.decodeIfPresent([TelegramEntity].self, forKey: .entities)
        replyToId = try decodeLossyStringIfPresent(c, forKey: .replyToId)
        topicId = try c.decodeIfPresent(Int.self, forKey: .topicId)
        editTimestamp = try c.decodeIfPresent(Int64.self, forKey: .editTimestamp)
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned)
        isSilent = try c.decodeIfPresent(Bool.self, forKey: .isSilent)
        hasSpoiler = try c.decodeIfPresent(Bool.self, forKey: .hasSpoiler)
        viewCount = try c.decodeIfPresent(Int.self, forKey: .viewCount)
        forwardFrom = try c.decodeIfPresent(String.self, forKey: .forwardFrom)
        media = try c.decodeIfPresent(TelegramMedia.self, forKey: .media)
        reactions = try c.decodeIfPresent([TelegramReaction].self, forKey: .reactions)
        poll = try c.decodeIfPresent(TelegramPoll.self, forKey: .poll)
        buttons = try c.decodeIfPresent([[TelegramBotButton]].self, forKey: .buttons)
    }

    var message: Message {
        let timestampMs = normalizedMilliseconds(timestamp) ?? 0
        let dates = TelegramDates.message(timestampMs)
        let attachments = media.map { [$0.attachment(id: id)] } ?? []
        let mappedReactions = (reactions ?? []).map {
            MessageReaction(emoji: $0.emoji, count: $0.count, actorIDs: [])
        }
        let reply = replyToId.map { ReplyPreview(senderName: "", snippet: "", targetID: $0) }
        return Message(
            id: id,
            senderName: isOutgoing ? "You" : senderName,
            senderID: senderId,
            senderAvatarURL: TelegramMediaLoader.normalizedURLString(senderAvatarUrl),
            isOutgoing: isOutgoing,
            text: text,
            timestampText: dates.time,
            timestampMs: timestampMs > 0 ? timestampMs : nil,
            sectionTimestamp: dates.section,
            attachments: attachments,
            reactions: mappedReactions,
            replyTo: reply,
            isEdited: (editTimestamp ?? 0) > 0,
            isPinned: isPinned ?? false,
            canForward: true,
            poll: poll?.pollContent(messageId: id)
        )
    }
}

struct TelegramMessagePage: Decodable, Sendable {
    let messages: [TelegramMessage]
    let hasMore: Bool?
    let nextBeforeId: String?

    enum CodingKeys: String, CodingKey {
        case messages, hasMore, nextBeforeId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        messages = try c.decodeIfPresent([TelegramMessage].self, forKey: .messages) ?? []
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore)
        nextBeforeId = try decodeLossyStringIfPresent(c, forKey: .nextBeforeId)
    }
}

struct TelegramTopic: Identifiable, Codable, Hashable, Sendable {
    let id: Int
    let title: String
    let iconEmoji: String?
    let iconColor: Int?
    let isClosed: Bool?
    let isPinned: Bool?
    let unreadCount: Int?
    let lastMessageTimestamp: Int64?
}

struct TelegramScheduledMessage: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let threadId: String
    let text: String
    let scheduleDate: Int64
    let isSilent: Bool?
    let hasSpoiler: Bool?

    enum CodingKeys: String, CodingKey {
        case id, threadId, text, scheduleDate, isSilent, hasSpoiler
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try decodeLossyString(c, forKey: .id)
        threadId = try c.decodeIfPresent(String.self, forKey: .threadId) ?? ""
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        scheduleDate = try c.decodeIfPresent(Int64.self, forKey: .scheduleDate) ?? 0
        isSilent = try c.decodeIfPresent(Bool.self, forKey: .isSilent)
        hasSpoiler = try c.decodeIfPresent(Bool.self, forKey: .hasSpoiler)
    }
}

struct TelegramBotCommand: Identifiable, Codable, Hashable, Sendable {
    let command: String
    let description: String
    var id: String { command }
}

struct TelegramMember: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let username: String?
    let avatarUrl: String?
    let role: String?
    let isSelf: Bool?

    var participant: ThreadParticipant {
        ThreadParticipant(
            contactID: id,
            name: name,
            nickname: username ?? "",
            avatarURL: TelegramMediaLoader.normalizedURLString(avatarUrl) ?? "",
            isAdmin: role == "admin" || role == "owner" || role == "creator",
            isSelf: isSelf ?? false
        )
    }
}

struct TelegramStickerItem: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let emoji: String?
    let url: String?
    let isAnimated: Bool?
    let isVideo: Bool?
}

struct TelegramStickerPack: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let title: String
    let shortName: String?
    let isCustomEmoji: Bool?
    let stickers: [TelegramStickerItem]
}

struct TelegramMembersResponse: Decodable, Sendable {
    let members: [TelegramMember]
}

struct TelegramStickersResponse: Decodable, Sendable {
    let packs: [TelegramStickerPack]
}

struct TelegramFoldersResponse: Decodable, Sendable {
    let folders: [TelegramFolder]
}

struct TelegramTopicsResponse: Decodable, Sendable {
    let topics: [TelegramTopic]
}

struct TelegramScheduledResponse: Decodable, Sendable {
    let messages: [TelegramScheduledMessage]
}

struct TelegramBotCommandsResponse: Decodable, Sendable {
    let commands: [TelegramBotCommand]
}

struct TelegramSearchResult: Decodable, Sendable {
    let threads: [TelegramThread]?
    let messages: [TelegramMessage]?
}

struct TelegramTTLResponse: Codable, Sendable {
    let seconds: Int
}

struct TelegramCommentsPage: Decodable, Sendable {
    let messages: [TelegramMessage]
    let discussionThreadId: String?
}

enum TelegramDates {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    static func inbox(_ timestampMs: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000.0)
        if Calendar.current.isDateInToday(date) {
            return timeFormatter.string(from: date)
        }
        return dayFormatter.string(from: date)
    }

    static func message(_ timestampMs: Int64) -> (time: String, section: String) {
        let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000.0)
        return (timeFormatter.string(from: date), dayFormatter.string(from: date))
    }
}

func stablePollID(for seed: String) -> Int64 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in seed.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 1_099_511_628_211
    }
    return Int64(bitPattern: hash & 0x7FFF_FFFF_FFFF_FFFF)
}

private func normalizedMilliseconds(_ raw: Int64?) -> Int64? {
    guard let raw, raw > 0 else { return nil }
    return raw < 10_000_000_000 ? raw * 1000 : raw
}

private func decodeLossyString<K: CodingKey>(_ container: KeyedDecodingContainer<K>, forKey key: K) throws -> String {
    if let s = try? container.decode(String.self, forKey: key) {
        return s
    }
    let i = try container.decode(Int64.self, forKey: key)
    return String(i)
}

private func decodeLossyStringIfPresent<K: CodingKey>(_ container: KeyedDecodingContainer<K>, forKey key: K) throws -> String? {
    guard container.contains(key), (try? container.decodeNil(forKey: key)) != true else { return nil }
    if let s = try? container.decode(String.self, forKey: key) {
        return s
    }
    if let i = try? container.decode(Int64.self, forKey: key) {
        return String(i)
    }
    return nil
}
