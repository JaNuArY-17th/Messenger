import Foundation

/// Status returned by compiler backend RPCs.
public enum BackendResponseStatus: String, Codable, Sendable {
    case ok
    case timeout
    case cancelled
    case error
}

/// Typed errors emitted by the compiler backend API layer.
public enum BackendError: Error, Sendable, Equatable, LocalizedError {
    case timeout
    case cancelled
    case notAuthenticated
    case bridgeUnavailable
    case invalidResponse(String)
    case operationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .timeout:
            return "The backend request timed out."
        case .cancelled:
            return "The backend request was cancelled."
        case .notAuthenticated:
            return "Messenger session is not authenticated."
        case .bridgeUnavailable:
            return "Backend bridge is unavailable."
        case .invalidResponse(let detail):
            return "Invalid backend response: \(detail)"
        case .operationFailed(let detail):
            return detail
        }
    }
}

/// Standard response envelope returned by all compiler backend API calls.
public struct BackendResponse<T: Sendable>: Sendable {
    public let requestID: String
    public let status: BackendResponseStatus
    public let data: T
    public let cursor: String?
    public let hasMore: Bool

    public init(
        requestID: String,
        status: BackendResponseStatus = .ok,
        data: T,
        cursor: String? = nil,
        hasMore: Bool = false
    ) {
        self.requestID = requestID
        self.status = status
        self.data = data
        self.cursor = cursor
        self.hasMore = hasMore
    }
}

/// Complete, hydrated thread snapshot returned by `openThread` once ready.
public struct ThreadSnapshot: Sendable, Equatable {
    public let threadID: String
    public let header: ActiveThreadHeader?
    public let messages: [ChatMessage]
    public let historyExhausted: Bool
    public let source: String

    public init(
        threadID: String,
        header: ActiveThreadHeader?,
        messages: [ChatMessage],
        historyExhausted: Bool = false,
        source: String = "compiler"
    ) {
        self.threadID = threadID
        self.header = header
        self.messages = messages
        self.historyExhausted = historyExhausted
        self.source = source
    }
}

/// Delivery acknowledgement status for outgoing messages.
public enum DeliveryAckStatus: String, Codable, Sendable {
    case accepted
    case sent
    case failed
    case timeout
}

/// Acknowledgement returned after sending a message or emitted asynchronously via event stream.
public struct SendMessageAck: Codable, Equatable, Sendable {
    public let clientRequestID: String
    public let threadID: String
    public let serverMessageID: String?
    public let status: DeliveryAckStatus

    public init(
        clientRequestID: String,
        threadID: String,
        serverMessageID: String? = nil,
        status: DeliveryAckStatus
    ) {
        self.clientRequestID = clientRequestID
        self.threadID = threadID
        self.serverMessageID = serverMessageID
        self.status = status
    }
}

/// Real-time transport connection state reported by the WebSocket/MQTT hook.
public enum ConnectionStatus: String, Codable, Sendable {
    case connecting
    case connected
    case reconnecting
    case offline
}

/// Ordered, topic-routed real-time event emitted by the compiler backend (Socket/MQTT semantics).
public struct BackendTopicEvent: Sendable {
    public enum Kind: Sendable {
        case authStateChanged(
            authStatus: String?,
            authReason: String?,
            authPrompt: AuthPromptInfo?,
            unreadTitleCount: Int?
        )
        case threadsUpdated(threads: [ThreadItem], unreadTitleCount: Int?)
        case activeHeaderUpdated(ActiveThreadHeader)
        case messagesUpserted(
            threadID: String,
            messages: [ChatMessage],
            header: ActiveThreadHeader?,
            isDelta: Bool,
            messageSession: String?,
            revision: Int?,
            messageOrder: [String]?
        )
        case messageAck(SendMessageAck)
        case typingChanged(threadID: String?, isTyping: Bool)
        case profileUpdated(MessengerProfile)
        case searchResultsUpdated([RemoteSearchResult])
        case metricsUpdated(EngineMetrics)
        case lightspeedStatusUpdated(LightspeedStatus)
        case connectionStatusChanged(ConnectionStatus)
        case fileSendStatusChanged(status: String?, error: String?)
        case e2eeRestoreStateChanged(available: Bool, message: String?)
    }

    public let seq: UInt64
    public let topic: String
    public let timestamp: Date
    public let kind: Kind

    public init(seq: UInt64, topic: String, timestamp: Date = Date(), kind: Kind) {
        self.seq = seq
        self.topic = topic
        self.timestamp = timestamp
        self.kind = kind
    }
}
