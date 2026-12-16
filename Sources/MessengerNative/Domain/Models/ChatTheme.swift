import Foundation

public struct ActiveThreadHeader: Codable, Equatable, Sendable {
    public let threadId: String
    public let href: String
    public let title: String
    public let subtitle: String
    public let avatarURL: String?
    public let isGroup: Bool?
    public let isE2EE: Bool

    public init(
        threadId: String,
        href: String,
        title: String,
        subtitle: String = "",
        avatarURL: String? = nil,
        isGroup: Bool? = nil,
        isE2EE: Bool = false
    ) {
        self.threadId = threadId
        self.href = href
        self.title = title
        self.subtitle = subtitle
        self.avatarURL = avatarURL
        self.isGroup = isGroup
        self.isE2EE = isE2EE
    }
}
