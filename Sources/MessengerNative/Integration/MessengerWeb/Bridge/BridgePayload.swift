import Foundation

/// Stable data contract emitted by the JavaScript bridge and consumed by native features.
public struct BridgePayload: Codable, Sendable {
    public static let currentProtocolVersion = 1

    public let event: BridgeEvent
    public var type: String { event.rawValue }
    public let protocolVersion: Int?
    public let authStatus: String?
    public let authReason: String?
    public let authPrompt: AuthPromptInfo?
    public let unreadTitleCount: Int?
    public let threads: [ThreadItem]?
    public let searchResults: [RemoteSearchResult]?
    public let profile: MessengerProfile?
    public let activeHeader: ActiveThreadHeader?
    public let threadID: String?
    public var messageSession: String?
    public var revision: Int?
    public var messageOrder: [String]?
    public var messages: [ChatMessage]?
    public let isTyping: Bool?
    public let metrics: EngineMetrics?
    public let error: String?
    public let replyTarget: ReplyPreview?
    public let e2eeRestoreAvailable: Bool?
    public let e2eeRestoreMessage: String?
    public let fileSendStatus: String?
    public let lightspeedStatus: LightspeedStatus?
    public let connectionStatus: String?
    public let clientRequestID: String?
    public let serverMessageID: String?

    private enum CodingKeys: String, CodingKey {
        case type, protocolVersion, authStatus, authReason, authPrompt, unreadTitleCount
        case messageSession, revision, messageOrder
        case threads, searchResults, profile, activeHeader, threadID, messages, isTyping, metrics
        case error, replyTarget, e2eeRestoreAvailable, e2eeRestoreMessage, lightspeedStatus
        case connectionStatus, clientRequestID, serverMessageID
        case fileSendStatus = "status"
    }

    func validateRequiredFields(presentFields: Set<String>) throws {
        let missing: String?
        switch event {
        case .authState:
            missing = authStatus == nil && authPrompt == nil ? "authStatus or authPrompt" : nil
        case .fileSendState, .textSendState:
            missing = fileSendStatus == nil ? "status" : nil
        case .threads:
            missing = threads == nil ? "threads" : nil
        case .activeHeader:
            missing = activeHeader == nil ? "activeHeader" : nil
        case .messages, .messageDelta:
            missing = messages == nil ? "messages" : (activeHeader == nil && threadID == nil ? "activeHeader or threadID" : nil)
        case .searchResults:
            missing = searchResults == nil ? "searchResults" : nil
        case .typing:
            missing = isTyping == nil ? "isTyping" : nil
        case .metrics:
            missing = metrics == nil ? "metrics" : nil
        case .profile:
            missing = presentFields.contains("profile") ? nil : "profile"
        case .lightspeedStatus:
            missing = lightspeedStatus == nil ? "lightspeedStatus" : nil
        case .connectionStatus:
            missing = connectionStatus == nil ? "connectionStatus" : nil
        case .messageAck:
            missing = clientRequestID == nil ? "clientRequestID" : (fileSendStatus == nil ? "status" : nil)
        }
        if let missing {
            throw BridgeCodecError.missingRequiredField(event: event, field: missing)
        }
    }

    init(
        event: BridgeEvent,
        protocolVersion: Int? = currentProtocolVersion,
        authStatus: String? = nil,
        authReason: String? = nil,
        authPrompt: AuthPromptInfo? = nil,
        unreadTitleCount: Int? = nil,
        threads: [ThreadItem]? = nil,
        searchResults: [RemoteSearchResult]? = nil,
        profile: MessengerProfile? = nil,
        activeHeader: ActiveThreadHeader? = nil,
        threadID: String? = nil,
        messages: [ChatMessage]? = nil,
        isTyping: Bool? = nil,
        metrics: EngineMetrics? = nil,
        error: String? = nil,
        replyTarget: ReplyPreview? = nil,
        e2eeRestoreAvailable: Bool? = nil,
        e2eeRestoreMessage: String? = nil,
        fileSendStatus: String? = nil,
        lightspeedStatus: LightspeedStatus? = nil,
        connectionStatus: String? = nil,
        clientRequestID: String? = nil,
        serverMessageID: String? = nil
    ) {
        self.event = event
        self.protocolVersion = protocolVersion
        self.authStatus = authStatus
        self.authReason = authReason
        self.authPrompt = authPrompt
        self.unreadTitleCount = unreadTitleCount
        self.threads = threads
        self.searchResults = searchResults
        self.profile = profile
        self.activeHeader = activeHeader
        self.threadID = threadID
        self.messages = messages
        self.isTyping = isTyping
        self.metrics = metrics
        self.error = error
        self.replyTarget = replyTarget
        self.e2eeRestoreAvailable = e2eeRestoreAvailable
        self.e2eeRestoreMessage = e2eeRestoreMessage
        self.fileSendStatus = fileSendStatus
        self.lightspeedStatus = lightspeedStatus
        self.connectionStatus = connectionStatus
        self.clientRequestID = clientRequestID
        self.serverMessageID = serverMessageID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        guard let event = BridgeEvent(rawValue: type) else {
            throw DecodingError.dataCorruptedError(forKey: .type, in: container, debugDescription: "Unknown Messenger bridge event: \(type)")
        }
        self.event = event
        protocolVersion = try container.decodeIfPresent(Int.self, forKey: .protocolVersion)
        authStatus = try container.decodeIfPresent(String.self, forKey: .authStatus)
        authReason = try container.decodeIfPresent(String.self, forKey: .authReason)
        authPrompt = try container.decodeIfPresent(AuthPromptInfo.self, forKey: .authPrompt)
        unreadTitleCount = try container.decodeIfPresent(Int.self, forKey: .unreadTitleCount)
        threads = try container.decodeIfPresent([ThreadItem].self, forKey: .threads)
        searchResults = try container.decodeIfPresent([RemoteSearchResult].self, forKey: .searchResults)
        profile = try container.decodeIfPresent(MessengerProfile.self, forKey: .profile)
        activeHeader = try container.decodeIfPresent(ActiveThreadHeader.self, forKey: .activeHeader)
        threadID = try container.decodeIfPresent(String.self, forKey: .threadID)
        messageSession = try container.decodeIfPresent(String.self, forKey: .messageSession)
        revision = try container.decodeIfPresent(Int.self, forKey: .revision)
        messageOrder = try container.decodeIfPresent([String].self, forKey: .messageOrder)
        messages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages)
        isTyping = try container.decodeIfPresent(Bool.self, forKey: .isTyping)
        metrics = try container.decodeIfPresent(EngineMetrics.self, forKey: .metrics)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        replyTarget = try container.decodeIfPresent(ReplyPreview.self, forKey: .replyTarget)
        e2eeRestoreAvailable = try container.decodeIfPresent(Bool.self, forKey: .e2eeRestoreAvailable)
        e2eeRestoreMessage = try container.decodeIfPresent(String.self, forKey: .e2eeRestoreMessage)
        fileSendStatus = try container.decodeIfPresent(String.self, forKey: .fileSendStatus)
        lightspeedStatus = try container.decodeIfPresent(LightspeedStatus.self, forKey: .lightspeedStatus)
        connectionStatus = try container.decodeIfPresent(String.self, forKey: .connectionStatus)
        clientRequestID = try container.decodeIfPresent(String.self, forKey: .clientRequestID)
        serverMessageID = try container.decodeIfPresent(String.self, forKey: .serverMessageID)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(event.rawValue, forKey: .type)
        try container.encodeIfPresent(protocolVersion, forKey: .protocolVersion)
        try container.encodeIfPresent(authStatus, forKey: .authStatus)
        try container.encodeIfPresent(authReason, forKey: .authReason)
        try container.encodeIfPresent(authPrompt, forKey: .authPrompt)
        try container.encodeIfPresent(unreadTitleCount, forKey: .unreadTitleCount)
        try container.encodeIfPresent(threads, forKey: .threads)
        try container.encodeIfPresent(searchResults, forKey: .searchResults)
        try container.encodeIfPresent(profile, forKey: .profile)
        try container.encodeIfPresent(activeHeader, forKey: .activeHeader)
        try container.encodeIfPresent(threadID, forKey: .threadID)
        try container.encodeIfPresent(messageSession, forKey: .messageSession)
        try container.encodeIfPresent(revision, forKey: .revision)
        try container.encodeIfPresent(messageOrder, forKey: .messageOrder)
        try container.encodeIfPresent(messages, forKey: .messages)
        try container.encodeIfPresent(isTyping, forKey: .isTyping)
        try container.encodeIfPresent(metrics, forKey: .metrics)
        try container.encodeIfPresent(error, forKey: .error)
        try container.encodeIfPresent(replyTarget, forKey: .replyTarget)
        try container.encodeIfPresent(e2eeRestoreAvailable, forKey: .e2eeRestoreAvailable)
        try container.encodeIfPresent(e2eeRestoreMessage, forKey: .e2eeRestoreMessage)
        try container.encodeIfPresent(fileSendStatus, forKey: .fileSendStatus)
        try container.encodeIfPresent(lightspeedStatus, forKey: .lightspeedStatus)
        try container.encodeIfPresent(connectionStatus, forKey: .connectionStatus)
        try container.encodeIfPresent(clientRequestID, forKey: .clientRequestID)
        try container.encodeIfPresent(serverMessageID, forKey: .serverMessageID)
    }
}
