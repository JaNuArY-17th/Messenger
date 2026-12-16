import Foundation

/// Transport-agnostic backend contract for MessengerNative.
/// Today backed by `WebKitCompilerBackend` (WKWebView compiler + ReStore + Network/Socket hooks);
/// can be swapped to a pure native socket/MQTT daemon without changing SwiftUI views or MessengerStore.
@MainActor
public protocol MessengerBackend: AnyObject {
    var onPayload: (@MainActor (BridgePayload) -> Void)? { get set }
    var onCookiesUpdated: (@MainActor ([HTTPCookie]) -> Void)? { get set }
    var eventStream: AsyncStream<BackendTopicEvent> { get }
    var connectionStatus: ConnectionStatus { get }

    func start()
    func startWithFacebookLogin()
    func importSessionCookies(_ cookies: [ParsedCookie])
    func reload()
    func clearSessionData()
    func setAuthenticated(_ isReady: Bool)
    func setUltraLite(_ enabled: Bool)
    func setLightspeedActive(_ active: Bool)
    func forceSync()
    func returnToMessengerHome()

    func submitLogin(email: String, password: String)
    func clickContinueAs()
    func clickSwitchAccount()
    func submitTwoFactorCode(_ code: String)
    func submitE2EEPin(_ pin: String)
    func openE2EERestore()
    func submitRestoreCode(_ code: String, completion: (@MainActor (Bool) -> Void)?)
    func switchRestoreMethod(_ method: String)

    func selectThread(href: String)
    func loadThreadURL(href: String)
    func switchFolder(_ folder: InboxFolder)
    func searchThreads(_ query: String)
    func selectSearchResult(index: Int)
    func sendQuickReaction()
    func toggleMuteThread(threadID: String, completion: (@MainActor (Bool) -> Void)?)
    func startCall(video: Bool)
    func probeLightspeedSchema()

    // MARK: - Compiler Backend Request/Response API
    func openThread(
        threadID: String,
        href: String,
        timeoutSeconds: TimeInterval
    ) async throws -> BackendResponse<ThreadSnapshot>

    func sendMessage(
        threadID: String,
        text: String,
        replyToID: String?,
        replyRequestID: String?,
        clientRequestID: String
    ) async throws -> BackendResponse<SendMessageAck>

    func sendFile(
        data: Data,
        filename: String,
        mimeType: String,
        completion: @escaping @MainActor (Bool) -> Void
    )

    func replyToMessage(
        messageID: String,
        threadID: String,
        requestID: String
    ) async -> ReplyPreparationStatus

    func cancelReply(requestID: String)
    func reactToMessage(messageID: String, threadID: String, emoji: String)
    func fetchReactionDetails(messageID: String, threadID: String) async -> [MessageReactionDetail]

    func fetchOlderMessages(
        requestID: UUID,
        threadID: String,
        oldestID: String
    ) async throws -> BackendResponse<[ChatMessage]>

    func jumpToLatest(
        requestID: UUID,
        threadID: String
    ) async throws -> BackendResponse<[ChatMessage]>

    func loadMoreThreads(
        requestID: UUID,
        knownIDs: [String]
    ) async throws -> BackendResponse<[ThreadItem]>
}
