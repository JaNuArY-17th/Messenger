import XCTest
@testable import MessengerNative

@MainActor
private final class MockCompilerBackend: MessengerBackend {
    var onPayload: (@MainActor (BridgePayload) -> Void)?
    var onCookiesUpdated: (@MainActor ([HTTPCookie]) -> Void)?
    private(set) var connectionStatus: ConnectionStatus = .connected

    private let streamStorage: AsyncStream<BackendTopicEvent>
    private let continuation: AsyncStream<BackendTopicEvent>.Continuation
    private var seq: UInt64 = 0

    var eventStream: AsyncStream<BackendTopicEvent> { streamStorage }

    var openThreadHandler: (@MainActor (String, String, TimeInterval) async throws -> BackendResponse<ThreadSnapshot>)?
    var sendMessageHandler: (@MainActor (String, String, String?, String?, String) async throws -> BackendResponse<SendMessageAck>)?

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: BackendTopicEvent.self)
        self.streamStorage = stream
        self.continuation = continuation
    }

    func emit(_ kind: BackendTopicEvent.Kind, topic: String = "mock/event") {
        seq &+= 1
        continuation.yield(BackendTopicEvent(seq: seq, topic: topic, kind: kind))
    }

    func start() {}
    func startWithFacebookLogin() {}
    func importSessionCookies(_ cookies: [ParsedCookie]) {}
    func reload() {}
    func clearSessionData() {}
    func setAuthenticated(_ isReady: Bool) {}
    func setUltraLite(_ enabled: Bool) {}
    func setLightspeedActive(_ active: Bool) {}
    func forceSync() {}
    func returnToMessengerHome() {}
    func submitLogin(email: String, password: String) {}
    func clickContinueAs() {}
    func clickSwitchAccount() {}
    func submitTwoFactorCode(_ code: String) {}
    func submitE2EEPin(_ pin: String) {}
    func openE2EERestore() {}
    func submitRestoreCode(_ code: String, completion: (@MainActor (Bool) -> Void)?) { completion?(true) }
    func switchRestoreMethod(_ method: String) {}
    func selectThread(href: String) {}
    func loadThreadURL(href: String) {}
    func switchFolder(_ folder: InboxFolder) {}
    func searchThreads(_ query: String) {}
    func selectSearchResult(index: Int) {}
    func sendQuickReaction() {}
    func toggleMuteThread(threadID: String, completion: (@MainActor (Bool) -> Void)?) { completion?(true) }
    func startCall(video: Bool) {}
    func probeLightspeedSchema() {}

    func openThread(
        threadID: String,
        href: String,
        timeoutSeconds: TimeInterval
    ) async throws -> BackendResponse<ThreadSnapshot> {
        if let openThreadHandler {
            return try await openThreadHandler(threadID, href, timeoutSeconds)
        }
        return BackendResponse(
            requestID: UUID().uuidString,
            data: ThreadSnapshot(threadID: threadID, header: nil, messages: [])
        )
    }

    func sendMessage(
        threadID: String,
        text: String,
        replyToID: String?,
        replyRequestID: String?,
        clientRequestID: String
    ) async throws -> BackendResponse<SendMessageAck> {
        if let sendMessageHandler {
            return try await sendMessageHandler(threadID, text, replyToID, replyRequestID, clientRequestID)
        }
        return BackendResponse(
            requestID: clientRequestID,
            data: SendMessageAck(clientRequestID: clientRequestID, threadID: threadID, status: .sent)
        )
    }

    func sendFile(
        data: Data,
        filename: String,
        mimeType: String,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        completion(true)
    }

    func replyToMessage(messageID: String, threadID: String, requestID: String) async -> ReplyPreparationStatus {
        .prepared
    }

    func cancelReply(requestID: String) {}
    func reactToMessage(messageID: String, threadID: String, emoji: String) {}
    func fetchReactionDetails(messageID: String, threadID: String) async -> [MessageReactionDetail] { [] }

    func fetchOlderMessages(
        requestID: UUID,
        threadID: String,
        oldestID: String
    ) async throws -> BackendResponse<[ChatMessage]> {
        BackendResponse(requestID: requestID.uuidString, data: [], hasMore: false)
    }

    func jumpToLatest(requestID: UUID, threadID: String) async throws -> BackendResponse<[ChatMessage]> {
        BackendResponse(requestID: requestID.uuidString, data: [])
    }

    func loadMoreThreads(requestID: UUID, knownIDs: [String]) async throws -> BackendResponse<[ThreadItem]> {
        BackendResponse(requestID: requestID.uuidString, data: [], hasMore: false)
    }
}

final class CompilerBackendTests: XCTestCase {
    @MainActor
    func testRapidThreadSwitchCancelsStaleOpenAndShowsSkeletonUntilSettled() async throws {
        let mock = MockCompilerBackend()
        let store = MessengerStore(backend: mock, autoStart: false)

        let t1 = ThreadItem(id: "t1", href: "/t/t1/", title: "Alice", snippet: "", timestampText: "")
        let t2 = ThreadItem(id: "t2", href: "/t/t2/", title: "Bob", snippet: "", timestampText: "")

        mock.openThreadHandler = { threadID, _, timeout in
            XCTAssertEqual(timeout, 10)
            if threadID == "t1" {
                try await Task.sleep(for: .milliseconds(250))
                try Task.checkCancellation()
            } else {
                try await Task.sleep(for: .milliseconds(40))
            }
            let header = ActiveThreadHeader(threadId: threadID, href: "/t/\(threadID)/", title: threadID == "t1" ? "Alice" : "Bob")
            let msg = ChatMessage(id: "m-\(threadID)", domIndex: 0, senderName: "Sender", isOutgoing: false, text: "Hi from \(threadID)", timestampText: "Now")
            return BackendResponse(
                requestID: UUID().uuidString,
                data: ThreadSnapshot(threadID: threadID, header: header, messages: [msg])
            )
        }

        store.selectThread(t1)
        XCTAssertEqual(store.threadLoadState, .loading(threadID: "t1"))

        store.selectThread(t2)
        XCTAssertEqual(store.threadLoadState, .loading(threadID: "t2"))

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(store.selectedThreadID, "t2")
        XCTAssertEqual(store.threadLoadState, .idle)
        XCTAssertEqual(store.activeHeader?.threadId, "t2")
        XCTAssertEqual(store.messagesByThread["t2"]?.map(\.text), ["Hi from t2"])
        XCTAssertNil(store.messagesByThread["t1"])
    }

    @MainActor
    func testOpenThreadTimeoutTransitionsToEmptyTimeoutForRetry() async throws {
        let mock = MockCompilerBackend()
        let store = MessengerStore(backend: mock, autoStart: false)
        mock.openThreadHandler = { _, _, _ in
            throw BackendError.timeout
        }

        store.selectThread(ThreadItem(id: "t-timeout", href: "/t/t-timeout/", title: "Slow", snippet: "", timestampText: ""))
        try await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(store.threadLoadState, .emptyTimeout(threadID: "t-timeout"))
    }

    @MainActor
    func testOptimisticMessageTransitionsFromSendingToSentOnBackendAck() async throws {
        let mock = MockCompilerBackend()
        let store = MessengerStore(backend: mock, autoStart: false)
        store.selectedThreadID = "t-send"

        mock.sendMessageHandler = { threadID, _, _, _, clientRequestID in
            try await Task.sleep(for: .milliseconds(30))
            return BackendResponse(
                requestID: clientRequestID,
                data: SendMessageAck(clientRequestID: clientRequestID, threadID: threadID, status: .sent)
            )
        }

        store.currentDraft = "Hello Compiler"
        store.sendCurrentDraft()

        let initial = store.messagesByThread["t-send"]?.first
        XCTAssertEqual(initial?.deliveryStatus, "Sending")
        XCTAssertEqual(initial?.isOptimistic, true)

        try await Task.sleep(for: .milliseconds(80))
        let acked = store.messagesByThread["t-send"]?.first
        XCTAssertEqual(acked?.deliveryStatus, "Sent")
        XCTAssertEqual(acked?.isOptimistic, true)
    }

    @MainActor
    func testEventStreamUpdatesConnectionStatus() async throws {
        let mock = MockCompilerBackend()
        let store = MessengerStore(backend: mock, autoStart: false)

        mock.emit(.connectionStatusChanged(.reconnecting), topic: "transport/connection")
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(store.connectionStatus, .reconnecting)

        mock.emit(.connectionStatusChanged(.connected), topic: "transport/connection")
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(store.connectionStatus, .connected)
    }
}
