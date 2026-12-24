import Foundation

public struct MessageAttachment: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var compact: Bool? = nil
    public let kind: String // "image" | "link" | "file" | "sticker" | "video" | "audio"
    public let url: String
    public var aspectRatio: Double?
    public let title: String?
    public let previewURL: String?
    public let previewDescription: String?
    public let mimeType: String?
    public let fileSize: Int64?
    public let durationMs: Int?
    public let totalFrames: Int?
    public let playableURL: String?
    public let photoGroupID: String?
    public let photoGroupIndex: Int?
    public let photoGroupTotal: Int?

    public init(
        id: String = UUID().uuidString,
        kind: String,
        url: String,
        aspectRatio: Double? = nil,
        title: String? = nil,
        previewURL: String? = nil,
        previewDescription: String? = nil,
        mimeType: String? = nil,
        fileSize: Int64? = nil,
        durationMs: Int? = nil,
        totalFrames: Int? = nil,
        playableURL: String? = nil,
        photoGroupID: String? = nil,
        photoGroupIndex: Int? = nil,
        photoGroupTotal: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.url = url
        self.aspectRatio = aspectRatio
        self.title = title
        self.previewURL = previewURL
        self.previewDescription = previewDescription
        self.mimeType = mimeType
        self.fileSize = fileSize
        self.durationMs = durationMs
        self.totalFrames = totalFrames
        self.playableURL = playableURL
        self.photoGroupID = photoGroupID
        self.photoGroupIndex = photoGroupIndex
        self.photoGroupTotal = photoGroupTotal
    }
}

public struct MessageReaction: Identifiable, Codable, Hashable, Sendable {
    public var id: String { emoji }
    public let emoji: String
    public let count: Int
    public let actorIDs: [String]

    enum CodingKeys: String, CodingKey {
        case emoji, count, actorIDs
    }

    public init(emoji: String, count: Int = 1, actorIDs: [String] = []) {
        self.emoji = emoji
        self.count = count
        self.actorIDs = actorIDs
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        emoji = try container.decode(String.self, forKey: .emoji)
        count = try container.decodeIfPresent(Int.self, forKey: .count) ?? 1
        actorIDs = try container.decodeIfPresent([String].self, forKey: .actorIDs) ?? []
    }
}

public struct MessageReadReceipt: Identifiable, Codable, Hashable, Sendable {
    public var id: String { userID }
    public let userID: String
    public let name: String?
    public let readTimestampMs: Int64?
    public let avatarURL: String?

    public init(userID: String, name: String? = nil, readTimestampMs: Int64? = nil, avatarURL: String? = nil) {
        self.userID = userID
        self.name = name
        self.readTimestampMs = readTimestampMs
        self.avatarURL = avatarURL
    }
}

public struct MessageReactionDetail: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let reactorName: String
    public let avatarURL: String?
    public let emoji: String
    public let subtitle: String?
    public let profileHref: String?
    public let canRemove: Bool

    public init(
        id: String = UUID().uuidString,
        reactorName: String,
        avatarURL: String? = nil,
        emoji: String,
        subtitle: String? = nil,
        profileHref: String? = nil,
        canRemove: Bool = false
    ) {
        self.id = id
        self.reactorName = reactorName
        self.avatarURL = avatarURL
        self.emoji = emoji
        self.subtitle = subtitle
        self.profileHref = profileHref
        self.canRemove = canRemove
    }
}

public struct ReplyPreview: Codable, Hashable, Sendable {
    public let senderName: String
    public let targetID: String?
    public let snippet: String
    public let attachment: MessageAttachment?

    public init(senderName: String, snippet: String, targetID: String? = nil, attachment: MessageAttachment? = nil) {
        self.attachment = attachment
        self.senderName = senderName
        self.targetID = targetID
        self.snippet = snippet
    }

    public func mediaSize(maxWidth: CGFloat) -> CGSize? {
        guard let attachment, !attachment.url.isEmpty,
              attachment.kind == "image" || attachment.kind == "sticker" else { return nil }
        let width = min(maxWidth, attachment.kind == "sticker" ? 96 : 112)
        let height: CGFloat = attachment.kind == "sticker" ? 96 : 80
        let ratio = CGFloat(max(0.25, min(4, attachment.aspectRatio ?? (attachment.kind == "sticker" ? 1 : 1.4))))
        return CGSize(width: min(width, height * ratio), height: min(height, width / ratio))
    }

    public init(message: Message) {
        let media = message.attachments.first { ["image", "sticker", "link"].contains($0.kind) }
        let snippet = media?.kind == "link" && message.text.isEmpty ? (media?.url ?? "") : message.replyQuoteSnippet
        self.init(senderName: message.isOutgoing ? "You" : message.senderName, snippet: snippet,
                  targetID: message.id, attachment: media?.kind == "link" ? nil : media)
    }
}

public struct PollOptionContent: Identifiable, Codable, Hashable, Sendable {
    public var id: Int64 { optionID }
    public let optionID: Int64
    public let text: String
    public let voteCount: Int
    public let voted: Bool

    public init(optionID: Int64, text: String, voteCount: Int = 0, voted: Bool = false) {
        self.optionID = optionID
        self.text = text
        self.voteCount = voteCount
        self.voted = voted
    }
}

public struct PollContent: Codable, Hashable, Sendable {
    public let pollID: Int64
    public let question: String
    public let options: [PollOptionContent]

    public init(pollID: Int64, question: String, options: [PollOptionContent]) {
        self.pollID = pollID
        self.question = question
        self.options = options
    }
}

public struct MessageMention: Codable, Hashable, Sendable {
    public let userID: String
    public let offset: Int
    public let length: Int
    public let type: String

    public init(userID: String, offset: Int, length: Int, type: String = "person") {
        self.userID = userID
        self.offset = offset
        self.length = length
        self.type = type
    }
}

public enum MentionKind: String, Codable, Hashable, Sendable {
    case person
    case everyone
}

public struct ComposerMention: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let userID: String
    public let kind: MentionKind
    public let insertedText: String
    public var utf16Range: NSRange

    public init(
        id: UUID = UUID(),
        userID: String,
        kind: MentionKind,
        insertedText: String,
        utf16Range: NSRange
    ) {
        self.id = id
        self.userID = userID
        self.kind = kind
        self.insertedText = insertedText
        self.utf16Range = utf16Range
    }

    public var payload: MessageMention {
        MessageMention(
            userID: userID,
            offset: utf16Range.location,
            length: utf16Range.length,
            type: kind.rawValue
        )
    }
}

public struct Message: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var senderName: String
    public let senderID: String?
    public var senderAvatarURL: String?
    public let isOutgoing: Bool
    public let text: String
    public let timestampText: String
    public let timestampMs: Int64?
    public let offlineThreadingID: String?
    public let sectionTimestamp: String?
    public let attachments: [MessageAttachment]
    public let reactions: [MessageReaction]
    public var replyTo: ReplyPreview?
    public let deliveryStatus: String?
    public let seenByAvatars: [String]
    public let readReceipts: [MessageReadReceipt]
    public let dataSource: String?
    public let isOptimistic: Bool
    public let isEdited: Bool
    public let isPinned: Bool
    public let canForward: Bool
    public let poll: PollContent?
    public let mentions: [MessageMention]?
    public let optimisticCreatedAt: Date?
    public let optimisticBaselineCount: Int?

    /// A compact quote for messages that contain only an attachment.
    public var replyQuoteSnippet: String {
        if !text.isEmpty { return text }
        switch attachments.first?.kind {
        case "image": return "[Photo]"
        case "sticker": return "[Sticker]"
        case "video": return "[Video]"
        case "gif": return "[GIF]"
        case "audio": return "[Audio]"
        default: return "[File]"
        }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case senderName
        case senderID, senderAvatarURL
        case isOutgoing
        case text
        case timestampText
        case timestampMs
        case offlineThreadingID
        case sectionTimestamp
        case attachments
        case reactions
        case replyTo
        case deliveryStatus
        case seenByAvatars
        case readReceipts
        case dataSource
        case isOptimistic
        case isEdited
        case isPinned, canForward
        case poll
        case mentions
    }

    public init(
        id: String,
        senderName: String,
        senderID: String? = nil,
        senderAvatarURL: String? = nil,
        isOutgoing: Bool,
        text: String,
        timestampText: String = "",
        timestampMs: Int64? = nil,
        offlineThreadingID: String? = nil,
        sectionTimestamp: String? = nil,
        attachments: [MessageAttachment] = [],
        reactions: [MessageReaction] = [],
        replyTo: ReplyPreview? = nil,
        deliveryStatus: String? = nil,
        seenByAvatars: [String] = [],
        readReceipts: [MessageReadReceipt] = [],
        dataSource: String? = nil,
        isOptimistic: Bool = false,
        isEdited: Bool = false,
        isPinned: Bool = false,
        canForward: Bool = false,
        poll: PollContent? = nil,
        mentions: [MessageMention]? = nil,
        optimisticCreatedAt: Date? = nil,
        optimisticBaselineCount: Int? = nil
    ) {
        self.id = id
        self.senderName = senderName
        self.senderID = senderID
        self.senderAvatarURL = senderAvatarURL
        self.isOutgoing = isOutgoing
        self.text = text
        self.timestampText = timestampText
        self.timestampMs = timestampMs
        self.offlineThreadingID = offlineThreadingID
        self.sectionTimestamp = sectionTimestamp
        self.attachments = attachments
        self.reactions = reactions
        self.replyTo = replyTo
        self.deliveryStatus = deliveryStatus
        self.seenByAvatars = seenByAvatars
        self.readReceipts = readReceipts
        self.dataSource = dataSource
        self.isOptimistic = isOptimistic
        self.isEdited = isEdited
        self.isPinned = isPinned
        self.canForward = canForward
        self.poll = poll
        self.mentions = mentions
        self.optimisticCreatedAt = optimisticCreatedAt
        self.optimisticBaselineCount = optimisticBaselineCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        senderName = try container.decode(String.self, forKey: .senderName)
        senderID = try container.decodeIfPresent(String.self, forKey: .senderID)
        senderAvatarURL = try container.decodeIfPresent(String.self, forKey: .senderAvatarURL)
        isOutgoing = try container.decode(Bool.self, forKey: .isOutgoing)
        text = try container.decode(String.self, forKey: .text)
        timestampText = try container.decodeIfPresent(String.self, forKey: .timestampText) ?? ""
        timestampMs = try container.decodeIfPresent(Int64.self, forKey: .timestampMs)
        offlineThreadingID = try container.decodeIfPresent(String.self, forKey: .offlineThreadingID)
        sectionTimestamp = try container.decodeIfPresent(String.self, forKey: .sectionTimestamp)
        attachments = try container.decodeIfPresent([MessageAttachment].self, forKey: .attachments) ?? []
        reactions = try container.decodeIfPresent([MessageReaction].self, forKey: .reactions) ?? []
        replyTo = try container.decodeIfPresent(ReplyPreview.self, forKey: .replyTo)
        deliveryStatus = try container.decodeIfPresent(String.self, forKey: .deliveryStatus)
        seenByAvatars = try container.decodeIfPresent([String].self, forKey: .seenByAvatars) ?? []
        readReceipts = try container.decodeIfPresent([MessageReadReceipt].self, forKey: .readReceipts) ?? []
        dataSource = try container.decodeIfPresent(String.self, forKey: .dataSource)
        isOptimistic = try container.decodeIfPresent(Bool.self, forKey: .isOptimistic) ?? false
        isEdited = try container.decodeIfPresent(Bool.self, forKey: .isEdited) ?? false
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        canForward = try container.decodeIfPresent(Bool.self, forKey: .canForward) ?? false
        poll = try container.decodeIfPresent(PollContent.self, forKey: .poll)
        mentions = try container.decodeIfPresent([MessageMention].self, forKey: .mentions)
        optimisticCreatedAt = nil
        optimisticBaselineCount = nil
    }

    public var isStandaloneBigEmoji: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 3, attachments.isEmpty, replyTo == nil else {
            return false
        }
        return trimmed.allSatisfy { ch in
            ch.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.isEmoji })
                && !ch.isASCII
        }
    }
}

public typealias ChatMessage = Message

public struct InThreadMessageMatch: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let threadID: String
    public let senderID: String
    public let senderName: String
    public let senderAvatarURL: String?
    public let body: String
    public let timestamp: Int64
    public let outgoing: Bool

    public init(
        id: String,
        threadID: String,
        senderID: String = "",
        senderName: String = "",
        senderAvatarURL: String? = nil,
        body: String,
        timestamp: Int64 = 0,
        outgoing: Bool = false
    ) {
        self.id = id
        self.threadID = threadID
        self.senderID = senderID
        self.senderName = senderName
        self.senderAvatarURL = senderAvatarURL
        self.body = body
        self.timestamp = timestamp
        self.outgoing = outgoing
    }
}
