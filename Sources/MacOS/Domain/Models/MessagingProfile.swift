import Foundation

public struct RemoteSearchResult: Identifiable, Codable, Hashable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let title: String
    public let avatarURL: String?
    public let nativeThreadID: String?
    public let nativeUserID: String?

    public init(
        index: Int,
        title: String,
        avatarURL: String? = nil,
        nativeThreadID: String? = nil,
        nativeUserID: String? = nil
    ) {
        self.index = index
        self.title = title
        self.avatarURL = avatarURL
        self.nativeThreadID = nativeThreadID
        self.nativeUserID = nativeUserID
    }
}

public struct MessagingProfile: Codable, Equatable, Sendable {
    public let name: String
    public let avatarURL: String?
    public let username: String?
    public let nickname: String?

    public init(name: String, avatarURL: String? = nil, username: String? = nil, nickname: String? = nil) {
        self.name = name
        self.avatarURL = avatarURL
        self.username = username
        self.nickname = nickname
    }
}

public typealias MessengerProfile = MessagingProfile
