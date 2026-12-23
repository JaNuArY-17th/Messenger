import Foundation

public struct StickerItem: Decodable, Identifiable, Sendable {
    public let stickerID: String
    public let attachmentID: String
    public let mimeType: String?
    public let width: Int64?
    public let height: Int64?
    public let updatedAt: Int64?
    public var cateID: Int? = nil
    public var stickerType: Int? = nil
    public var url: String? = nil
    public var spriteURL: String? = nil
    public var totalFrames: Int? = nil
    public var frameDurationMs: Int? = nil

    public var id: String { stickerID }

    public var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

struct StickerPack: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    var iconURL: String? = nil
}

struct PackSticker: Decodable, Identifiable, Sendable {
    let packID: String
    let stickerID: String
    let label: String
    let url: String
    let width: Int
    let height: Int
    var cateID: Int? = nil
    var stickerType: Int? = nil
    var spriteURL: String? = nil
    var totalFrames: Int? = nil
    var frameDurationMs: Int? = nil

    var id: String { stickerID }
    var aspectRatio: Double? {
        guard width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

struct StickerSearchResult: Decodable, Sendable {
    let items: [PackSticker]
    let partial: Bool
}

struct RemoteGIF: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let width: Int
    let height: Int

    var aspectRatio: Double? {
        guard width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }

}

public struct RecentGIF: Decodable, Identifiable, Sendable {
    public let attachmentID: String
    public let filename: String?
    public let mimeType: String?
    public let width: Int64?
    public let height: Int64?
    public let fileSize: Int64?
    public let hasLocalData: Bool?
    public let updatedAt: Int64?

    public var id: String { attachmentID }

    public var aspectRatio: Double? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return Double(width) / Double(height)
    }
}

struct ForwardTarget: Decodable, Sendable {
    let threadID: String
    let title: String
    let snippet: String
    let avatarURL: String?
}

struct UncertainSend: Decodable, Identifiable, Sendable {
    let clientRequestID: String
    let threadID: String
    let body: String
    let createdAt: Int64

    var id: String { clientRequestID }
}

public struct ThreadParticipant: Decodable, Identifiable, Hashable, Sendable {
    public let contactID: String
    public let name: String
    public internal(set) var nickname: String
    public let avatarURL: String
    public internal(set) var isAdmin: Bool?
    public let isSelf: Bool
    var profileName: String?
    var canEditNickname: Bool?
    var partial: Bool?

    var primaryName: String {
        let profile = (profileName ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
        return profile.isEmpty ? displayName : profile
    }

    public init(contactID: String, name: String, nickname: String, avatarURL: String, isAdmin: Bool?, isSelf: Bool) {
        self.contactID = contactID
        self.name = name
        self.nickname = nickname
        self.avatarURL = avatarURL
        self.isAdmin = isAdmin
        self.isSelf = isSelf
    }

    public var id: String { contactID }

    public var displayName: String {
        if !nickname.isEmpty { return nickname }
        if !name.isEmpty { return name }
        return contactID
    }
}

struct ThreadNicknames: Decodable, Sendable {
    let supported: Bool
    let participants: [ThreadParticipant]
}
