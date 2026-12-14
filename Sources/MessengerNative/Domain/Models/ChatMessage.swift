import Foundation

public struct MessageAttachment: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let kind: String // "image" | "link" | "file" | "sticker"
    public let url: String
    public var aspectRatio: Double?
    public let title: String?

    public init(id: String = UUID().uuidString, kind: String, url: String, title: String? = nil) {
        self.id = id
        self.kind = kind
        self.url = url
        self.title = title
    }
}

public struct MessageReaction: Identifiable, Codable, Hashable, Sendable {
    public var id: String { emoji }
    public let emoji: String
    public let count: Int

    public init(emoji: String, count: Int = 1) {
        self.emoji = emoji
        self.count = count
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

    public init(senderName: String, snippet: String, targetID: String? = nil) {
        self.targetID = targetID
        self.senderName = senderName
        self.snippet = snippet
    }
}

public struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let domIndex: Int
    public let senderName: String
    public let senderID: String?
    public var senderAvatarURL: String?
    public let isOutgoing: Bool
    public let text: String
    public let timestampText: String
    public let sectionTimestamp: String?
    public let attachments: [MessageAttachment]
    public let reactions: [MessageReaction]
    public let replyTo: ReplyPreview?
    public let deliveryStatus: String?
    public let seenByAvatars: [String]
    public let isOptimistic: Bool
    public let optimisticCreatedAt: Date?
    public let optimisticBaselineCount: Int?

    enum CodingKeys: String, CodingKey {
        case id
        case domIndex
        case senderName
        case senderID, senderAvatarURL
        case isOutgoing
        case text
        case timestampText
        case sectionTimestamp
        case attachments
        case reactions
        case replyTo
        case deliveryStatus
        case seenByAvatars
        case isOptimistic
    }

    public init(
        id: String,
        domIndex: Int,
        senderName: String,
        senderID: String? = nil,
        senderAvatarURL: String? = nil,
        isOutgoing: Bool,
        text: String,
        timestampText: String = "",
        sectionTimestamp: String? = nil,
        attachments: [MessageAttachment] = [],
        reactions: [MessageReaction] = [],
        replyTo: ReplyPreview? = nil,
        deliveryStatus: String? = nil,
        seenByAvatars: [String] = [],
        isOptimistic: Bool = false,
        optimisticCreatedAt: Date? = nil,
        optimisticBaselineCount: Int? = nil
    ) {
        self.id = id
        self.domIndex = domIndex
        self.senderName = senderName
        self.senderID = senderID
        self.senderAvatarURL = senderAvatarURL
        self.isOutgoing = isOutgoing
        self.text = text
        self.timestampText = timestampText
        self.sectionTimestamp = sectionTimestamp
        self.attachments = attachments
        self.reactions = reactions
        self.replyTo = replyTo
        self.deliveryStatus = deliveryStatus
        self.seenByAvatars = seenByAvatars
        self.isOptimistic = isOptimistic
        self.optimisticCreatedAt = optimisticCreatedAt
        self.optimisticBaselineCount = optimisticBaselineCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        domIndex = try container.decode(Int.self, forKey: .domIndex)
        senderName = try container.decode(String.self, forKey: .senderName)
        senderID = try container.decodeIfPresent(String.self, forKey: .senderID)
        senderAvatarURL = try container.decodeIfPresent(String.self, forKey: .senderAvatarURL)
        isOutgoing = try container.decode(Bool.self, forKey: .isOutgoing)
        text = try container.decode(String.self, forKey: .text)
        timestampText = try container.decodeIfPresent(String.self, forKey: .timestampText) ?? ""
        sectionTimestamp = try container.decodeIfPresent(String.self, forKey: .sectionTimestamp)
        attachments = try container.decodeIfPresent([MessageAttachment].self, forKey: .attachments) ?? []
        reactions = try container.decodeIfPresent([MessageReaction].self, forKey: .reactions) ?? []
        replyTo = try container.decodeIfPresent(ReplyPreview.self, forKey: .replyTo)
        deliveryStatus = try container.decodeIfPresent(String.self, forKey: .deliveryStatus)
        seenByAvatars = try container.decodeIfPresent([String].self, forKey: .seenByAvatars) ?? []
        isOptimistic = try container.decodeIfPresent(Bool.self, forKey: .isOptimistic) ?? false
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
