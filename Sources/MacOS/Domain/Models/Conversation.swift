import Foundation

public enum InboxFolder: String, CaseIterable, Identifiable, Codable, Sendable {
    case chats
    case contacts
    case hidden
    case marketplace
    case requests
    case archive

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chats: return "Chats"
        case .contacts: return "Contacts"
        case .hidden: return "Hidden"
        case .marketplace: return "Marketplace"
        case .requests: return "Requests"
        case .archive: return "Archive"
        }
    }


}

public struct ConversationAvatarMember: Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let avatarURL: String
}

public struct Conversation: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let href: String
    public let title: String
    public let snippet: String
    public let timestampText: String
    public let avatarURL: String?
    public let avatarMembers: [ConversationAvatarMember]?
    public let memberCount: Int?
    public let isUnread: Bool
    public let isActive: Bool
    public let isE2EE: Bool
    public let customEmoji: String?
    public let customEmojiImageURL: String?
    public let isMuted: Bool
    public let lastActivityTimestampMs: Int64?
    public let unreadCount: Int
    public let muteExpireTimeMs: Int64?
    public let participantIDs: [String]
    public let folder: String?
    public let dataSource: String?
    public let lastMessageOutgoing: Bool
    public let lastSenderName: String?
    public let lastMessageKind: String?
    public let lastAttachmentName: String?

    public enum SnippetIcon: Equatable, Sendable {
        case gallery
        case paperclip
    }

    public struct SnippetDisplay: Equatable, Sendable {
        public let prefix: String
        public let icon: SnippetIcon?
        public let text: String
    }

    public init(
        id: String,
        href: String,
        title: String,
        snippet: String,
        timestampText: String,
        avatarURL: String? = nil,
        avatarMembers: [ConversationAvatarMember]? = nil,
        memberCount: Int? = nil,
        isUnread: Bool = false,
        isActive: Bool = false,
        isE2EE: Bool = false,
        customEmoji: String? = nil,
        customEmojiImageURL: String? = nil,
        isMuted: Bool = false,
        lastActivityTimestampMs: Int64? = nil,
        unreadCount: Int = 0,
        muteExpireTimeMs: Int64? = nil,
        participantIDs: [String] = [],
        folder: String? = nil,
        dataSource: String? = nil,
        lastMessageOutgoing: Bool = false,
        lastSenderName: String? = nil,
        lastMessageKind: String? = nil,
        lastAttachmentName: String? = nil
    ) {
        self.id = id
        self.href = href
        self.title = title
        self.snippet = snippet
        self.timestampText = timestampText
        self.avatarURL = avatarURL
        self.avatarMembers = avatarMembers
        self.memberCount = memberCount
        self.isUnread = isUnread
        self.isActive = isActive
        self.isE2EE = isE2EE
        self.customEmoji = customEmoji
        self.customEmojiImageURL = customEmojiImageURL
        self.isMuted = isMuted
        self.lastActivityTimestampMs = lastActivityTimestampMs
        self.unreadCount = unreadCount
        self.muteExpireTimeMs = muteExpireTimeMs
        self.participantIDs = participantIDs
        self.folder = folder
        self.dataSource = dataSource
        self.lastMessageOutgoing = lastMessageOutgoing
        self.lastSenderName = lastSenderName
        self.lastMessageKind = lastMessageKind
        self.lastAttachmentName = lastAttachmentName
    }

    enum CodingKeys: String, CodingKey {
        case id, href, title, snippet, timestampText, avatarURL, avatarMembers, memberCount, isUnread, isActive, isE2EE, isMuted, customEmoji, customEmojiImageURL
        case lastActivityTimestampMs, unreadCount, muteExpireTimeMs, participantIDs, folder, dataSource
        case lastMessageOutgoing, lastSenderName, lastMessageKind, lastAttachmentName
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        href = try c.decode(String.self, forKey: .href)
        title = try c.decode(String.self, forKey: .title)
        snippet = try c.decodeIfPresent(String.self, forKey: .snippet) ?? ""
        timestampText = try c.decodeIfPresent(String.self, forKey: .timestampText) ?? ""
        avatarURL = try c.decodeIfPresent(String.self, forKey: .avatarURL)
        avatarMembers = try c.decodeIfPresent([ConversationAvatarMember].self, forKey: .avatarMembers)
        memberCount = try c.decodeIfPresent(Int.self, forKey: .memberCount)
        isUnread = try c.decodeIfPresent(Bool.self, forKey: .isUnread) ?? false
        isActive = try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        isE2EE = try c.decodeIfPresent(Bool.self, forKey: .isE2EE) ?? false
        customEmoji = try c.decodeIfPresent(String.self, forKey: .customEmoji)
        customEmojiImageURL = try c.decodeIfPresent(String.self, forKey: .customEmojiImageURL)
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        lastActivityTimestampMs = try c.decodeIfPresent(Int64.self, forKey: .lastActivityTimestampMs)
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? (isUnread ? 1 : 0)
        muteExpireTimeMs = try c.decodeIfPresent(Int64.self, forKey: .muteExpireTimeMs)
        participantIDs = try c.decodeIfPresent([String].self, forKey: .participantIDs) ?? []
        folder = try c.decodeIfPresent(String.self, forKey: .folder)
        dataSource = try c.decodeIfPresent(String.self, forKey: .dataSource)
        lastMessageOutgoing = try c.decodeIfPresent(Bool.self, forKey: .lastMessageOutgoing) ?? false
        lastSenderName = try c.decodeIfPresent(String.self, forKey: .lastSenderName)
        lastMessageKind = try c.decodeIfPresent(String.self, forKey: .lastMessageKind)
        lastAttachmentName = try c.decodeIfPresent(String.self, forKey: .lastAttachmentName)
    }

    public func snippetDisplay(youLabel: String, fallback: String, photoLabel: String = "Photo", fileLabel: String = "File") -> SnippetDisplay {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = trimmed
        var prefix = ""
        if lastMessageOutgoing {
            if body.hasPrefix("Bạn: ") {
                prefix = "Bạn: "
                body = String(body.dropFirst("Bạn: ".count))
            } else if body.hasPrefix("You: ") {
                prefix = "You: "
                body = String(body.dropFirst("You: ".count))
            } else if body.hasPrefix("\(youLabel): ") {
                prefix = "\(youLabel): "
                body = String(body.dropFirst("\(youLabel): ".count))
            } else {
                prefix = "\(youLabel): "
            }
        } else if let sender = lastSenderName?.trimmingCharacters(in: .whitespacesAndNewlines), !sender.isEmpty {
            if body.hasPrefix("\(sender): ") {
                body = String(body.dropFirst("\(sender): ".count))
            }
            prefix = "\(sender): "
        }

        let cleanKind = lastMessageKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let resolvedKind: String
        if !cleanKind.isEmpty {
            resolvedKind = cleanKind
        } else if body == "[Sticker]" || body == "[Nhãn dán]" {
            resolvedKind = "sticker"
        } else if body == "[Photo]" || body == "[Ảnh]" || body == "[Hình ảnh]" {
            resolvedKind = "image"
        } else if body == "[Link]" || Self.isStandaloneURL(body) {
            resolvedKind = "link"
        } else if body == "[File]" {
            resolvedKind = "file"
        } else {
            resolvedKind = ""
        }

        switch resolvedKind {
        case "image":
            return SnippetDisplay(prefix: prefix, icon: .gallery, text: photoLabel)
        case "file":
            let name = lastAttachmentName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = !name.isEmpty ? name : (!body.isEmpty && body != "[File]" && body != "Attachment" && body != "[Attachment]" ? body : fileLabel)
            return SnippetDisplay(prefix: prefix, icon: .paperclip, text: label)
        case "sticker":
            return SnippetDisplay(prefix: prefix, icon: nil, text: "[Sticker]")
        case "link":
            return SnippetDisplay(prefix: prefix, icon: nil, text: "[Link]")
        case "call":
            let name = lastAttachmentName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = !name.isEmpty ? name : (!body.isEmpty && body != "Attachment" && body != "[Attachment]" ? body : "[Call]")
            return SnippetDisplay(prefix: prefix, icon: nil, text: Self.stripCallDuration(label))
        default:
            guard !body.isEmpty else { return SnippetDisplay(prefix: "", icon: nil, text: fallback) }
            return SnippetDisplay(prefix: prefix, icon: nil, text: body)
        }
    }

    private static func stripCallDuration(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: " · ", options: .backwards) else { return trimmed }
        let suffix = trimmed[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard suffix.contains(":") else { return trimmed }
        let parts = suffix.split(separator: ":")
        let allDigits = !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        return allDigits ? trimmed[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
    }

    private static func isStandaloneURL(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return false
        }
        return true
    }

    public func formattedSnippet(youLabel: String, fallback: String) -> String {
        let d = snippetDisplay(youLabel: youLabel, fallback: fallback)
        return d.prefix + d.text
    }
}

public typealias ThreadItem = Conversation
