import Foundation

enum WhatsAppError: LocalizedError, Equatable, Sendable {
    case unsupported
    case invalidSession
    case broadcastSendUnsupported
    case viewOnceUnavailable
    case invalidPhoneNumber
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            "This action is unavailable for WhatsApp."
        case .invalidSession:
            "Link WhatsApp again to continue."
        case .broadcastSendUnsupported:
            "Sending to WhatsApp broadcast lists is receive-only in companion mode."
        case .viewOnceUnavailable:
            "View-once media cannot be opened on linked companion devices. Open it on your primary phone."
        case .invalidPhoneNumber:
            "Enter a valid phone number in international format (e.g. +14155551234)."
        case .serverError(let message):
            message
        }
    }
}

// MARK: - Inbox Filters

enum WhatsAppInboxFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case unread
    case communities
    case newsletters
    case broadcasts
    case status
    case starred

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All"
        case .unread: "Unread"
        case .communities: "Communities"
        case .newsletters: "Newsletters"
        case .broadcasts: "Broadcasts"
        case .status: "Status"
        case .starred: "Starred"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .unread: "envelope.badge"
        case .communities: "person.3"
        case .newsletters: "megaphone"
        case .broadcasts: "antenna.radiowaves.left.and.right"
        case .status: "circle.dashed"
        case .starred: "star"
        }
    }

    /// Query parameter value sent to `/v1/whatsapp/inbox?filter=...`.
    var backendFilter: String? {
        switch self {
        case .all: "all"
        case .unread: "unread"
        case .communities: "communities"
        case .newsletters: "newsletters"
        case .broadcasts: "broadcasts"
        case .status, .starred: nil
        }
    }
}

// MARK: - Disappearing Timer Options

enum WhatsAppDisappearingTimer: Int, CaseIterable, Identifiable, Sendable {
    case off = 0
    case oneDay = 86_400
    case sevenDays = 604_800
    case ninetyDays = 7_776_000

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .oneDay: "24 hours"
        case .sevenDays: "7 days"
        case .ninetyDays: "90 days"
        }
    }

    static func closest(to seconds: Int?) -> Self {
        guard let seconds, seconds > 0 else { return .off }
        return Self(rawValue: seconds) ?? .sevenDays
    }
}

// MARK: - Pairing Code & LID Helpers

enum WhatsAppFormatting {
    /// Formats an 8-character pairing code as `XXXX-XXXX` for monospace display.
    static func formatPairCode(_ raw: String) -> String {
        let cleaned = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard cleaned.count == 8 else { return raw }
        let mid = cleaned.index(cleaned.startIndex, offsetBy: 4)
        return "\(cleaned[..<mid])-\(cleaned[mid...])"
    }

    /// Resolves a human-friendly display name without leaking raw `@lid` identifiers when possible.
    static func displayIdentity(
        name: String?,
        pushName: String?,
        phone: String?,
        jid: String,
        lid: String? = nil
    ) -> String {
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isRawJID(name) {
            return name
        }
        if let pushName, !pushName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isRawJID(pushName) {
            return pushName
        }
        if let phone, !phone.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return phone.hasPrefix("+") ? phone : "+\(phone)"
        }
        if let user = jid.split(separator: "@").first.map(String.init), !user.isEmpty {
            if jid.hasSuffix("@lid") {
                return "WhatsApp Contact"
            }
            if user.allSatisfy({ $0.isNumber }) {
                return "+\(user)"
            }
            return user
        }
        if let lid, lid.hasSuffix("@lid") {
            return "WhatsApp Contact"
        }
        return "WhatsApp"
    }

    static func stripDeviceSuffix(_ raw: String) -> String {
        guard let at = raw.firstIndex(of: "@") else { return raw }
        let userPart = raw[..<at]
        let serverPart = raw[at...]
        if let colon = userPart.firstIndex(of: ":") {
            return String(userPart[..<colon]) + String(serverPart)
        }
        return raw
    }

    static func isRawJID(_ value: String) -> Bool {
        value.hasSuffix("@s.whatsapp.net")
            || value.hasSuffix("@lid")
            || value.hasSuffix("@g.us")
            || value.hasSuffix("@newsletter")
            || value.hasSuffix("@broadcast")
    }

    /// Normalizes a raw phone number or JID for blocklist updates (`+1 415 555 1234` -> `14155551234@s.whatsapp.net`).
    static func normalizedBlocklistJID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("@") else { return trimmed }
        let digits = trimmed.filter(\.isNumber)
        guard digits.count >= 6 else { return trimmed }
        return "\(digits)@s.whatsapp.net"
    }

    /// Extracts canonical user identifier (stripping device suffix `:N` and domain `@...`) for self-matching.
    static func canonicalUserPart(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let beforeAt = lower.split(separator: "@", maxSplits: 1).first.map(String.init) ?? lower
        let beforeColon = beforeAt.split(separator: ":", maxSplits: 1).first.map(String.init) ?? beforeAt
        return beforeColon
    }
}

// MARK: - Health, Auth, History Sync

struct WhatsAppHealth: Decodable, Sendable {
    let status: String
    let connectionStatus: String?
    let protocolVersion: Int?
}

struct WhatsAppHistorySync: Codable, Hashable, Sendable {
    let phase: String
    let progress: Double?
    let syncedChats: Int?
    let syncedMessages: Int?

    var isActive: Bool {
        let lower = phase.lowercased()
        return lower == "connecting" || lower == "syncing" || lower == "bootstrap" || lower == "recent" || lower == "full" || lower == "on_demand"
    }

    var isComplete: Bool {
        let lower = phase.lowercased()
        return lower == "complete" || lower == "completed" || lower == "idle"
    }

    var normalizedProgress: Double {
        min(max(progress ?? (isComplete ? 1.0 : 0.0), 0.0), 1.0)
    }

    var statusLabel: String {
        switch phase.lowercased() {
        case "connecting": "Connecting to phone…"
        case "bootstrap": "Syncing chats & contacts…"
        case "recent": "Syncing recent messages…"
        case "full": "Syncing full history…"
        case "on_demand": "Fetching older history…"
        case "syncing": "Syncing message history…"
        case "complete", "completed": "History synced"
        default: "Ready"
        }
    }
}

struct WhatsAppStatus: Decodable, Sendable {
    let authenticated: Bool
    let connected: Bool
    let connectionState: String?
    let accountId: String?
    let jid: String?
    let lid: String?
    let phone: String?
    let displayName: String?
    let pushName: String?
    let avatarUrl: String?
    let authStep: String
    let qrCode: String?
    let pairCode: String?
    let expiresAt: Int64?
    let historySync: WhatsAppHistorySync?
    let error: String?
    let revision: Int64

    var profile: MessagingProfile? {
        guard authenticated else { return nil }
        let fallbackJID = jid ?? accountId ?? ""
        let resolvedName = WhatsAppFormatting.displayIdentity(
            name: displayName,
            pushName: pushName,
            phone: phone,
            jid: fallbackJID,
            lid: lid
        )
        let handle = phone.flatMap { $0.isEmpty ? nil : ($0.hasPrefix("+") ? $0 : "+\($0)") }
        let resolvedAvatar = avatarUrl.flatMap { $0.isEmpty ? nil : $0 }
        return MessagingProfile(name: resolvedName, avatarURL: resolvedAvatar, username: handle, nickname: pushName)
    }
}

struct WhatsAppQRStart: Decodable, Sendable {
    let qrCode: String
    let expiresAt: Int64?
    let status: String?
}

struct WhatsAppPairPhoneResponse: Decodable, Sendable {
    let pairCode: String
    let expiresAt: Int64?
    let status: String?
}

struct WhatsAppCancelAuthResponse: Decodable, Sendable {
    let status: String
}

struct WhatsAppRevision: Decodable, Sendable {
    let revision: Int64
}

// MARK: - Labels, Threads, Profile, Inbox

struct WhatsAppLabel: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let color: Int32?
    let deleted: Bool?
    let orderIndex: Int32?
}

struct WhatsAppLabelsResponse: Decodable, Sendable {
    let labels: [WhatsAppLabel]
}

struct WhatsAppThread: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let lid: String?
    let phone: String?
    let title: String?
    let type: String? // dm|group|community|newsletter|broadcast|status
    let avatarUrl: String?
    let isPinned: Bool?
    let isMuted: Bool?
    let muteUntil: Int64?
    let isArchived: Bool?
    let isUnread: Bool?
    let unreadCount: Int?
    let memberCount: Int?
    let ephemeralSeconds: Int?
    let isParentCommunity: Bool?
    let linkedParentId: String?
    let isDefaultSubGroup: Bool?
    let isAnnounce: Bool?
    let isLocked: Bool?
    let isJoinApproval: Bool?
    let memberAddMode: String?
    let topic: String?
    let lastMessageId: String?
    let lastMessagePreview: String?
    let lastMessageTimestamp: Int64?
    let lastMessageFromMe: Bool?
    let labelIds: [String]?

    var resolvedJID: String { id }

    var resolvedTitle: String {
        WhatsAppFormatting.displayIdentity(
            name: title,
            pushName: nil,
            phone: phone,
            jid: id,
            lid: lid
        )
    }

    var effectiveIsGroup: Bool {
        type == "group" || id.hasSuffix("@g.us")
    }

    var effectiveIsCommunity: Bool {
        isParentCommunity == true || type == "community"
    }

    var effectiveIsNewsletter: Bool {
        type == "newsletter" || id.hasSuffix("@newsletter")
    }

    var effectiveIsBroadcast: Bool {
        type == "broadcast" || id.hasSuffix("@broadcast")
    }

    var isDirect: Bool {
        !effectiveIsGroup && !effectiveIsCommunity && !effectiveIsNewsletter && !effectiveIsBroadcast
    }

    var conversation: Conversation {
        let timestampMs = normalizedMilliseconds(lastMessageTimestamp)
        let unread = unreadCount ?? 0
        return Conversation(
            id: id,
            href: "whatsapp://chat/\(id)",
            title: resolvedTitle,
            snippet: lastMessagePreview ?? "",
            timestampText: timestampMs.map { WhatsAppDates.inbox($0) } ?? "",
            avatarURL: (avatarUrl?.isEmpty == false) ? avatarUrl : nil,
            memberCount: memberCount,
            isUnread: (isUnread == true) || unread > 0,
            isMuted: isMuted ?? false,
            lastActivityTimestampMs: timestampMs,
            unreadCount: unread,
            folder: (isArchived == true) ? "ARCHIVED" : "INBOX"
        )
    }
}

struct WhatsAppProfileInfo: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let lid: String?
    let phone: String?
    let displayName: String?
    let pushName: String?
    let businessName: String?
    let about: String?
    let avatarUrl: String?
    let isGroup: Bool?
    let topic: String?
    let memberCount: Int?

    var resolvedName: String {
        WhatsAppFormatting.displayIdentity(
            name: displayName ?? businessName,
            pushName: pushName,
            phone: phone,
            jid: id,
            lid: lid
        )
    }
}

struct WhatsAppInboxPage: Decodable, Sendable {
    let threads: [WhatsAppThread]
    let labels: [WhatsAppLabel]?
    let hasMore: Bool?
    let nextCursor: String?
    let revision: Int64?
}

// MARK: - Message Payloads (Flat Media, Location, Contact, Event, Poll, Receipts)

struct WhatsAppLocation: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double
    let name: String?
    let address: String?
    let url: String?
    let isLive: Bool?
    let comment: String?

    var mapsURL: URL? {
        if let url, !url.isEmpty, let parsed = URL(string: url) { return parsed }
        return URL(string: "https://maps.apple.com/?ll=\(latitude),\(longitude)")
    }

    var coordinateSummary: String {
        String(format: "%.5f, %.5f", latitude, longitude)
    }
}

struct WhatsAppContactCard: Identifiable, Codable, Hashable, Sendable {
    let displayName: String
    let vcard: String?

    var id: String { "\(displayName)|\(resolvedPhone ?? "")" }

    var resolvedPhone: String? {
        guard let vcard else { return nil }
        for line in vcard.components(separatedBy: .newlines) where line.uppercased().contains("TEL") {
            if let colon = line.firstIndex(of: ":") {
                let raw = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !raw.isEmpty { return raw }
            }
        }
        return nil
    }
}

struct WhatsAppEventPayload: Codable, Hashable, Sendable {
    let name: String
    let description: String?
    let startTime: Int64?
    let endTime: Int64?
    let joinLink: String?
    let isCanceled: Bool?
}

struct WhatsAppReaction: Codable, Hashable, Sendable {
    let senderId: String
    let emoji: String
    let timestamp: Int64?
}

struct WhatsAppPollOption: Codable, Hashable, Sendable {
    let name: String
    let votes: Int?
    let voters: [String]?
}

struct WhatsAppPoll: Codable, Hashable, Sendable {
    let question: String
    let selectableCount: Int?
    let options: [WhatsAppPollOption]

    var isMultipleChoice: Bool {
        (selectableCount ?? 1) != 1
    }

    /// Deterministic non-negative 63-bit FNV-1a hash (avoids `abs(Int.min)` trap and per-launch `hashValue`).
    static func deterministicPollID(seed: String) -> Int64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return Int64(hash & 0x7FFF_FFFF_FFFF_FFFF)
    }

    func optionIsVoted(_ option: WhatsAppPollOption, selfIdentities: Set<String>) -> Bool {
        guard !selfIdentities.isEmpty, let voters = option.voters, !voters.isEmpty else { return false }
        let canonicalSelf = Set(selfIdentities.flatMap { id -> [String] in
            let lower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let user = WhatsAppFormatting.canonicalUserPart(lower)
            return user.isEmpty ? [lower] : [lower, user]
        })
        return voters.contains { voter in
            let lower = voter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let user = WhatsAppFormatting.canonicalUserPart(lower)
            return canonicalSelf.contains(lower) || (!user.isEmpty && canonicalSelf.contains(user))
        }
    }

    func pollContent(messageID: String = "", selfIdentities: Set<String> = []) -> PollContent {
        let seed = messageID.isEmpty ? question : messageID
        return PollContent(
            pollID: Self.deterministicPollID(seed: seed),
            question: question,
            options: options.enumerated().map { idx, opt in
                PollOptionContent(
                    optionID: Int64(idx),
                    text: opt.name,
                    voteCount: opt.votes ?? (opt.voters?.count ?? 0),
                    voted: optionIsVoted(opt, selfIdentities: selfIdentities)
                )
            }
        )
    }

    var pollContent: PollContent {
        pollContent()
    }
}

struct WhatsAppMessageReceipt: Identifiable, Codable, Hashable, Sendable {
    let userId: String
    let userName: String?
    let status: String // delivered|read|played
    let timestamp: Int64?

    var id: String { "\(userId)|\(status)" }
}

struct WhatsAppReceiptsResponse: Decodable, Sendable {
    let receipts: [WhatsAppMessageReceipt]
}

struct WhatsAppViewOnceRevealResponse: Decodable, Sendable {
    let revealed: Bool
    let mediaUrl: String?
    let unavailable: Bool?
}

struct WhatsAppMessage: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let threadId: String
    let serverId: Int?
    let senderId: String
    let senderLid: String?
    let senderName: String?
    let isOutgoing: Bool
    let timestamp: Int64
    let text: String
    let messageType: String?
    let replyToId: String?
    let mentions: [String]?
    let isEdited: Bool?
    let isRevoked: Bool?
    let isStarred: Bool?
    let isKept: Bool?
    let isViewOnce: Bool?
    let viewOnceUnavailable: Bool?
    let ephemeralSeconds: Int?
    // Flat media fields matching Go types.go
    let mediaType: String?
    let mimeType: String?
    let fileName: String?
    let mediaSize: Int64?
    let mediaDuration: Int?
    let mediaUrl: String?
    let isVoiceNote: Bool?
    let isVideoNote: Bool?
    let caption: String?
    // Rich payloads & receipts
    let reactions: [WhatsAppReaction]?
    let labelIds: [String]?
    let location: WhatsAppLocation?
    let contacts: [WhatsAppContactCard]?
    let event: WhatsAppEventPayload?
    let poll: WhatsAppPoll?
    let status: String? // sent|delivered|read|played
    let viewsCount: Int?
    let forwardsCount: Int?
    let reactionCounts: [String: Int]?

    enum CodingKeys: String, CodingKey {
        case id, threadId, serverId, senderId, senderLid, senderName
        case isOutgoing, timestamp, text, messageType, replyToId, mentions
        case isEdited, isRevoked, isStarred, isKept, isViewOnce
        case viewOnceUnavailable, ephemeralSeconds
        case mediaType, mimeType, fileName, mediaSize, mediaDuration
        case mediaUrl, isVoiceNote, isVideoNote, caption
        case reactions, labelIds, location, contacts, event, poll
        case status, viewsCount, forwardsCount, reactionCounts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try decodeLossyString(c, forKey: .id)
        threadId = try c.decodeIfPresent(String.self, forKey: .threadId) ?? ""
        serverId = try c.decodeIfPresent(Int.self, forKey: .serverId)
        senderId = try decodeLossyStringIfPresent(c, forKey: .senderId) ?? ""
        senderLid = try c.decodeIfPresent(String.self, forKey: .senderLid)
        senderName = try c.decodeIfPresent(String.self, forKey: .senderName)
        isOutgoing = try c.decodeIfPresent(Bool.self, forKey: .isOutgoing) ?? false
        timestamp = try c.decodeIfPresent(Int64.self, forKey: .timestamp) ?? 0
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        messageType = try c.decodeIfPresent(String.self, forKey: .messageType)
        replyToId = try decodeLossyStringIfPresent(c, forKey: .replyToId)
        mentions = try c.decodeIfPresent([String].self, forKey: .mentions)
        isEdited = try c.decodeIfPresent(Bool.self, forKey: .isEdited)
        isRevoked = try c.decodeIfPresent(Bool.self, forKey: .isRevoked)
        isStarred = try c.decodeIfPresent(Bool.self, forKey: .isStarred)
        isKept = try c.decodeIfPresent(Bool.self, forKey: .isKept)
        isViewOnce = try c.decodeIfPresent(Bool.self, forKey: .isViewOnce)
        viewOnceUnavailable = try c.decodeIfPresent(Bool.self, forKey: .viewOnceUnavailable)
        ephemeralSeconds = try c.decodeIfPresent(Int.self, forKey: .ephemeralSeconds)
        mediaType = try c.decodeIfPresent(String.self, forKey: .mediaType)
        mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        mediaSize = try c.decodeIfPresent(Int64.self, forKey: .mediaSize)
        mediaDuration = try c.decodeIfPresent(Int.self, forKey: .mediaDuration)
        mediaUrl = try c.decodeIfPresent(String.self, forKey: .mediaUrl)
        isVoiceNote = try c.decodeIfPresent(Bool.self, forKey: .isVoiceNote)
        isVideoNote = try c.decodeIfPresent(Bool.self, forKey: .isVideoNote)
        caption = try c.decodeIfPresent(String.self, forKey: .caption)
        reactions = try c.decodeIfPresent([WhatsAppReaction].self, forKey: .reactions)
        labelIds = try c.decodeIfPresent([String].self, forKey: .labelIds)
        location = try c.decodeIfPresent(WhatsAppLocation.self, forKey: .location)
        contacts = try c.decodeIfPresent([WhatsAppContactCard].self, forKey: .contacts)
        event = try c.decodeIfPresent(WhatsAppEventPayload.self, forKey: .event)
        poll = try c.decodeIfPresent(WhatsAppPoll.self, forKey: .poll)
        status = try c.decodeIfPresent(String.self, forKey: .status)
        viewsCount = try c.decodeIfPresent(Int.self, forKey: .viewsCount)
        forwardsCount = try c.decodeIfPresent(Int.self, forKey: .forwardsCount)
        reactionCounts = try c.decodeIfPresent([String: Int].self, forKey: .reactionCounts)
    }

    var resolvedSenderName: String {
        if isOutgoing { return "You" }
        return WhatsAppFormatting.displayIdentity(
            name: senderName,
            pushName: nil,
            phone: nil,
            jid: senderId,
            lid: senderLid
        )
    }

    var isVoiceMessage: Bool {
        isVoiceNote == true || mediaType == "voice" || mediaType == "ptt" || messageType == "voice"
    }

    var displayBodyText: String {
        if !text.isEmpty { return text }
        if let caption, !caption.isEmpty { return caption }
        if isRevoked == true || messageType == "revoked" { return "This message was deleted" }
        if isViewOnce == true || messageType == "view_once_unavailable" {
            return mediaType == "video" ? "View once video" : (isVoiceMessage ? "View once voice message" : "View once photo")
        }
        if let loc = location {
            return loc.name ?? loc.address ?? "Location (\(loc.coordinateSummary))"
        }
        if let firstContact = contacts?.first {
            return "Contact: \(firstContact.displayName)"
        }
        if let ev = event {
            return ev.isCanceled == true ? "Canceled event: \(ev.name)" : "Event: \(ev.name)"
        }
        return ""
    }

    func attachmentMetadata(revealedURL: String? = nil) -> MessageAttachment? {
        guard let mediaType, !mediaType.isEmpty else { return nil }
        let mappedKind: String
        switch mediaType {
        case "photo", "image": mappedKind = "image"
        case "voice", "audio", "ptt": mappedKind = "audio"
        case "video_note", "ptv", "video": mappedKind = "video"
        case "document": mappedKind = "file"
        default: mappedKind = mediaType
        }
        let resolvedURL: String
        if let revealedURL, !revealedURL.isEmpty {
            resolvedURL = WhatsAppMediaLoader.normalizedURLString(revealedURL, threadId: threadId, messageId: id)
        } else if isViewOnce == true {
            resolvedURL = ""
        } else {
            resolvedURL = WhatsAppMediaLoader.normalizedURLString(mediaUrl, threadId: threadId, messageId: id)
        }
        return MessageAttachment(
            id: id,
            kind: mappedKind,
            url: resolvedURL,
            aspectRatio: nil,
            title: fileName,
            previewURL: nil,
            mimeType: mimeType,
            fileSize: mediaSize,
            durationMs: mediaDuration.map { $0 * 1000 }
        )
    }

    private func buildAttachment(revealedURL: String? = nil) -> MessageAttachment? {
        guard let meta = attachmentMetadata(revealedURL: revealedURL) else { return nil }
        guard !meta.url.isEmpty else { return nil }
        return meta
    }

    private func groupedReactions() -> [MessageReaction] {
        guard let reactions, !reactions.isEmpty else {
            return (reactionCounts ?? [:]).map { MessageReaction(emoji: $0.key, count: $0.value, actorIDs: []) }
        }
        var order: [String] = []
        var actors: [String: [String]] = [:]
        for r in reactions {
            if actors[r.emoji] == nil { order.append(r.emoji); actors[r.emoji] = [] }
            actors[r.emoji]?.append(r.senderId)
        }
        return order.map { emoji in
            let ids = actors[emoji] ?? []
            return MessageReaction(emoji: emoji, count: ids.count, actorIDs: ids)
        }
    }

    func toMessage(
        sectionTimestamp: String? = nil,
        revealedViewOnceURL: String? = nil,
        selfIdentities: Set<String> = []
    ) -> Message {
        let timestampMs = normalizedMilliseconds(timestamp) ?? 0
        let dates = WhatsAppDates.message(timestampMs)
        let attachments = buildAttachment(revealedURL: revealedViewOnceURL).map { [$0] } ?? []
        let reply = replyToId.map { ReplyPreview(senderName: "", snippet: "", targetID: $0) }
        return Message(
            id: id,
            senderName: resolvedSenderName,
            senderID: senderId,
            isOutgoing: isOutgoing,
            text: displayBodyText,
            timestampText: dates.time,
            timestampMs: timestampMs > 0 ? timestampMs : nil,
            sectionTimestamp: sectionTimestamp,
            attachments: attachments,
            reactions: groupedReactions(),
            replyTo: reply,
            deliveryStatus: status,
            isEdited: isEdited ?? false,
            isPinned: isKept ?? false,
            canForward: isViewOnce != true && isRevoked != true,
            poll: poll?.pollContent(messageID: id, selfIdentities: selfIdentities)
        )
    }

    var message: Message {
        toMessage(sectionTimestamp: nil)
    }

    /// Recomputes `sectionTimestamp` ONLY on the first message or when the calendar day changes.
    static func withDaySections(_ messages: [Message], calendar: Calendar = .current) -> [Message] {
        var lastDay: Date?
        return messages.map { msg in
            var section: String? = nil
            if let tsMs = msg.timestampMs, tsMs > 0 {
                let date = Date(timeIntervalSince1970: Double(tsMs) / 1000.0)
                if let prev = lastDay {
                    if !calendar.isDate(prev, inSameDayAs: date) {
                        section = WhatsAppDates.message(tsMs).section
                        lastDay = date
                    }
                } else {
                    section = WhatsAppDates.message(tsMs).section
                    lastDay = date
                }
            }
            guard msg.sectionTimestamp != section else { return msg }
            return Message(
                id: msg.id,
                senderName: msg.senderName,
                senderID: msg.senderID,
                senderAvatarURL: msg.senderAvatarURL,
                isOutgoing: msg.isOutgoing,
                text: msg.text,
                timestampText: msg.timestampText,
                timestampMs: msg.timestampMs,
                offlineThreadingID: msg.offlineThreadingID,
                sectionTimestamp: section,
                attachments: msg.attachments,
                reactions: msg.reactions,
                replyTo: msg.replyTo,
                deliveryStatus: msg.deliveryStatus,
                seenByAvatars: msg.seenByAvatars,
                readReceipts: msg.readReceipts,
                dataSource: msg.dataSource,
                isOptimistic: msg.isOptimistic,
                isEdited: msg.isEdited,
                isPinned: msg.isPinned,
                canForward: msg.canForward,
                isAdmin: msg.isAdmin,
                poll: msg.poll,
                mentions: msg.mentions,
                optimisticCreatedAt: msg.optimisticCreatedAt,
                optimisticBaselineCount: msg.optimisticBaselineCount
            )
        }
    }

    static func mapMessages(
        _ rawMessages: [WhatsAppMessage],
        selfIdentities: Set<String> = [],
        revealedURLs: [String: String] = [:]
    ) -> [Message] {
        let mapped = rawMessages.map { raw in
            raw.toMessage(
                sectionTimestamp: nil,
                revealedViewOnceURL: revealedURLs[raw.id],
                selfIdentities: selfIdentities
            )
        }
        return withDaySections(mapped)
    }
}

struct WhatsAppMessagePage: Decodable, Sendable {
    let messages: [WhatsAppMessage]
    let hasMore: Bool?
    let revision: Int64?
}

struct WhatsAppStarredResponse: Decodable, Sendable {
    let messages: [WhatsAppMessage]
}

struct WhatsAppSearchResult: Decodable, Sendable {
    let threads: [WhatsAppThread]?
    let messages: [WhatsAppMessage]?
}

// MARK: - Group Admin & Safety

struct WhatsAppMember: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let lid: String?
    let phone: String?
    let displayName: String?
    let pushName: String?
    let businessName: String?
    let isAdmin: Bool?
    let isSuperAdmin: Bool?
    let isSelf: Bool?
    let avatarUrl: String?

    var resolvedName: String {
        let bestName: String?
        if let d = displayName, !d.isEmpty, d != id, d != lid, d != phone {
            bestName = d
        } else if let b = businessName, !b.isEmpty {
            bestName = b
        } else if let p = pushName, !p.isEmpty {
            bestName = p
        } else {
            bestName = displayName
        }
        return WhatsAppFormatting.displayIdentity(
            name: bestName,
            pushName: pushName,
            phone: phone,
            jid: id,
            lid: lid
        )
    }

    var effectiveIsAdmin: Bool {
        (isAdmin == true) || (isSuperAdmin == true)
    }

    func participant(selfIdentities: Set<String> = []) -> ThreadParticipant {
        let normalizedID = WhatsAppFormatting.stripDeviceSuffix(id).lowercased()
        let normalizedLID = lid.map { WhatsAppFormatting.stripDeviceSuffix($0).lowercased() }
        let matchedSelf = (isSelf == true) ||
            selfIdentities.contains(normalizedID) ||
            (normalizedLID.map { selfIdentities.contains($0) } ?? false)
        let subtitle = (phone?.isEmpty == false && phone != resolvedName) ? (phone ?? "") : ""
        return ThreadParticipant(
            contactID: id,
            name: resolvedName,
            nickname: subtitle,
            avatarURL: avatarUrl ?? "",
            isAdmin: effectiveIsAdmin,
            isSelf: matchedSelf
        )
    }

    var participant: ThreadParticipant {
        participant(selfIdentities: [])
    }
}

struct WhatsAppMembersResponse: Decodable, Sendable {
    let members: [WhatsAppMember]
}

struct WhatsAppInviteLinkResponse: Decodable, Sendable {
    let inviteLink: String
}

struct WhatsAppJoinRequest: Identifiable, Codable, Hashable, Sendable {
    let jid: String
    let requestedAt: Int64?

    var id: String { jid }

    var resolvedName: String {
        WhatsAppFormatting.displayIdentity(name: nil, pushName: nil, phone: nil, jid: jid)
    }
}

struct WhatsAppJoinRequestsResponse: Decodable, Sendable {
    let requests: [WhatsAppJoinRequest]
}

struct WhatsAppGroupSettings: Codable, Hashable, Sendable {
    let announce: Bool?
    let locked: Bool?
    let joinApproval: Bool?
    let memberAddMode: String?
}

struct WhatsAppDisappearingResponse: Codable, Sendable {
    let seconds: Int
}

// MARK: - Communities

struct WhatsAppCommunitySubgroup: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let isDefaultSubGroup: Bool?
}

struct WhatsAppCommunity: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let topic: String?
    let subgroupCount: Int?
    let memberCount: Int?
}

struct WhatsAppCommunitiesResponse: Decodable, Sendable {
    let communities: [WhatsAppCommunity]
}

struct WhatsAppSubgroupsResponse: Decodable, Sendable {
    let subgroups: [WhatsAppCommunitySubgroup]
}

// MARK: - Newsletters (Channels)

struct WhatsAppNewsletter: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let description: String?
    let inviteCode: String?
    let subscriberCount: Int?
    let verificationState: String?
    let role: String?
    let muted: Bool?
    let pictureUrl: String?

    var isVerified: Bool {
        verificationState?.lowercased() == "verified"
    }

    var isFollowing: Bool {
        guard let role, !role.isEmpty else { return false }
        return role.lowercased() != "guest"
    }
}

struct WhatsAppNewslettersResponse: Decodable, Sendable {
    let newsletters: [WhatsAppNewsletter]
}

struct WhatsAppNewsletterMessagesResponse: Decodable, Sendable {
    let messages: [WhatsAppMessage]
}

// MARK: - Status / Stories

struct WhatsAppStatusUpdate: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let senderId: String
    let senderName: String?
    let text: String?
    let backgroundHex: String?
    let mediaType: String?
    let mimeType: String?
    let timestamp: Int64?
    let expiresAt: Int64?

    var resolvedSenderName: String {
        WhatsAppFormatting.displayIdentity(name: senderName, pushName: nil, phone: nil, jid: senderId)
    }
}

struct WhatsAppStatusUpdatesResponse: Decodable, Sendable {
    let updates: [WhatsAppStatusUpdate]
}

// MARK: - Broadcasts (Receive-Only)

struct WhatsAppBroadcastsResponse: Decodable, Sendable {
    let broadcasts: [WhatsAppThread]
}

// MARK: - Privacy, Blocklist, Number Lookup, Identity

struct WhatsAppPrivacySettings: Codable, Hashable, Sendable {
    var groupAdd: String?
    var lastSeen: String?
    var status: String?
    var profile: String?
    var readReceipts: String?
    var online: String?
    var callAdd: String?
    var messages: String?
    var defense: String?
    var stickers: String?
}

struct WhatsAppBlocklistResponse: Decodable, Sendable {
    let jids: [String]
    let dhash: String?
}

struct WhatsAppNumberCheckResult: Identifiable, Codable, Hashable, Sendable {
    let query: String
    let jid: String?
    let isIn: Bool
    let phoneNumber: String?

    var id: String { query }
}

struct WhatsAppCheckNumbersResponse: Decodable, Sendable {
    let results: [WhatsAppNumberCheckResult]
}

struct WhatsAppResolvedIdentity: Codable, Hashable, Sendable {
    let input: String?
    let jid: String?
    let lid: String?
    let phone: String?
}

struct WhatsAppDevice: Identifiable, Codable, Hashable, Sendable {
    let jid: String
    let deviceId: UInt16
    let user: String
    let server: String

    var id: String { jid }
}

struct WhatsAppDevicesResponse: Decodable, Sendable {
    let devices: [WhatsAppDevice]
}

// MARK: - Dates & Lossy Decoding

enum WhatsAppDates {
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
