import Foundation

/// Event names shared by the injected JavaScript bridge and the native app.
public enum BridgeEvent: String, Codable, Sendable {
    case activeHeader
    case authState
    case connectionStatus
    case fileSendState
    case lightspeedStatus
    case messageAck
    case messageDelta
    case messages
    case metrics
    case profile
    case searchResults
    case textSendState
    case threads
    case typing
}

public struct EngineMetrics: Codable, Equatable, Sendable {
    public let domNodeCount: Int
    public let imageCount: Int
    public let svgCount: Int
    public let threadCount: Int
    public let messageCount: Int
    public let updatedAt: Double

    public static let empty = EngineMetrics(
        domNodeCount: 0,
        imageCount: 0,
        svgCount: 0,
        threadCount: 0,
        messageCount: 0,
        updatedAt: 0
    )

    public init(
        domNodeCount: Int,
        imageCount: Int,
        svgCount: Int,
        threadCount: Int,
        messageCount: Int,
        updatedAt: Double
    ) {
        self.domNodeCount = domNodeCount
        self.imageCount = imageCount
        self.svgCount = svgCount
        self.threadCount = threadCount
        self.messageCount = messageCount
        self.updatedAt = updatedAt
    }
}

public struct RemoteSearchResult: Identifiable, Codable, Hashable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let title: String
    public let avatarURL: String?

    public init(index: Int, title: String, avatarURL: String? = nil) {
        self.index = index
        self.title = title
        self.avatarURL = avatarURL
    }
}

public struct MessengerProfile: Codable, Equatable, Sendable {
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

public struct LightspeedStatus: Codable, Equatable, Sendable {
    public let isAvailable: Bool
    public let databaseName: String?
    public let storeNames: [String]
    public let threadCount: Int
    public let messageCount: Int
    public let contactCount: Int
    public let reactionCount: Int
    public let attachmentCount: Int
    public let schemaSample: [String: [String]]?

    public static let unavailable = LightspeedStatus(
        isAvailable: false,
        databaseName: nil,
        storeNames: [],
        threadCount: 0,
        messageCount: 0,
        contactCount: 0,
        reactionCount: 0,
        attachmentCount: 0,
        schemaSample: nil
    )

    public init(
        isAvailable: Bool,
        databaseName: String? = nil,
        storeNames: [String] = [],
        threadCount: Int = 0,
        messageCount: Int = 0,
        contactCount: Int = 0,
        reactionCount: Int = 0,
        attachmentCount: Int = 0,
        schemaSample: [String: [String]]? = nil
    ) {
        self.isAvailable = isAvailable
        self.databaseName = databaseName
        self.storeNames = storeNames
        self.threadCount = threadCount
        self.messageCount = messageCount
        self.contactCount = contactCount
        self.reactionCount = reactionCount
        self.attachmentCount = attachmentCount
        self.schemaSample = schemaSample
    }
}
