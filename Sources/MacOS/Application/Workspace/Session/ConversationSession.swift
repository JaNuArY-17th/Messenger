import Foundation

@MainActor
protocol ConversationSession: AnyObject {
    var activeHeader: ActiveThreadHeader? { get set }
    var activeMessages: [Message] { get }
    var activeThread: Conversation? { get }
    var activeThreadIsGroup: Bool { get }
    var hasHiddenCachedOlderMessages: Bool { get }
    var hasMoreCachedHistory: Bool { get set }
    var historyAvailability: String { get set }
    var historyConnectionStatus: String { get set }
    var historyHasMoreBefore: Bool? { get set }
    var historyLoadNeedsRetry: Bool { get set }
    var historyReachedBeginning: Bool { get }
    var incomingSendersByThread: [String: Set<String>] { get set }
    var inspectingReactionsForMessage: Message? { get set }
    var isLoadingOlderMessages: Bool { get set }
    var isJumpingToMessage: Bool { get set }
    var isViewingSearchSlice: Bool { get }
    var isLoadingReactionDetails: Bool { get set }
    var isOtherTyping: Bool { get set }
    var typingSenders: [TypingSender] { get set }
    var isThreadParticipantsLoading: Bool { get set }
    var participantActionErrorMessage: String? { get set }
    var participantSearchQuery: String { get set }
    var participantSearchResults: [RemoteSearchResult] { get set }
    var previewImageURL: String? { get set }
    var reactionDetails: [MessageReactionDetail] { get set }
    var renderedMessages: [Message] { get }
    var selectedThreadID: String? { get }
    var showThreadInfo: Bool { get set }
    var threadLoadState: ThreadLoadState { get set }
    var threadParticipants: [ThreadParticipant] { get set }
    func addThreadParticipant(_ contactID: String)
    func closeReactionDetails()
    func indexForVisibleMessage(_ id: String) -> Int?
    func loadOlderMessages()
    func sharedPage(thread: String, before: SharedCursor) async throws -> SharedPage
    func loadOlderPage(for threadID: String) async -> Bool
    func loadMessagesAround(threadID: String, messageID: String, timestampMs: Int64) async -> Bool
    func loadThreadParticipants()
    func messageGroupingInfo(for messageID: String) -> MessageGroupInfo
    func openDirectChat(userID: String, name: String, avatarURL: String?)
    func openReactionDetails(for message: Message)
    func react(to message: Message, emoji: String)
    func setReadVisibility(threadID: String?, messageID: String?, timestamp: Int64)
    func readHistory()
    func refreshProfileAvatar()
    func removeThreadParticipant(_ contactID: String)
    func setThreadEmoji(_ emoji: String, threadID: String) async throws
    func threadNicknames(threadID: String, refresh: Bool) async throws -> ThreadNicknames
    func setThreadNickname(_ nickname: String, contactID: String, threadID: String) async throws
    func renameActiveThread(_ name: String)
    func retryActiveThreadLoad()
    func searchMessagesInThread(threadID: String, query: String) async -> [InThreadMessageMatch]
    func searchThreadParticipantsToAdd(_ query: String)
    func selectThread(_ thread: Conversation)
    func toggleMuteActiveThread()
    func updateThreadParticipantAdmin(_ contactID: String, isAdmin: Bool)
    func voteOnPoll(_ message: Message, option: PollOptionContent)
}

extension ConversationSession {
    func threadNicknames(threadID: String, refresh: Bool) async throws -> ThreadNicknames { throw CocoaError(.featureUnsupported) }
    func setThreadNickname(_ nickname: String, contactID: String, threadID: String) async throws { throw CocoaError(.featureUnsupported) }
    func setThreadEmoji(_ emoji: String, threadID: String) async throws { throw CocoaError(.featureUnsupported) }
    func setReadVisibility(threadID: String?, messageID: String?, timestamp: Int64) {}
    func openDirectChat(userID: String, name: String, avatarURL: String?) {}
    var typingSenders: [TypingSender] {
        get { [] }
        set {}
    }
    var isJumpingToMessage: Bool {
        get { false }
        set {}
    }
    var isViewingSearchSlice: Bool { false }
    func loadMessagesAround(threadID: String, messageID: String, timestampMs: Int64) async -> Bool { false }
    func searchMessagesInThread(threadID: String, query: String) async -> [InThreadMessageMatch] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return activeMessages.reversed()
            .filter { !$0.text.isEmpty && $0.text.localizedStandardContains(q) }
            .map {
                InThreadMessageMatch(
                    id: $0.id,
                    threadID: threadID,
                    senderID: $0.senderID ?? "",
                    senderName: $0.senderName,
                    senderAvatarURL: $0.senderAvatarURL,
                    body: $0.text,
                    timestamp: $0.timestampMs ?? 0,
                    outgoing: $0.isOutgoing
                )
            }
    }
}
