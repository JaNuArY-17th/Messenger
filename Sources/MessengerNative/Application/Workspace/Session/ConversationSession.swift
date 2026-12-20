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
    var isLoadingReactionDetails: Bool { get set }
    var isOtherTyping: Bool { get set }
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
    func loadThreadParticipants()
    func messageGroupingInfo(for messageID: String) -> MessageGroupInfo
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
}
