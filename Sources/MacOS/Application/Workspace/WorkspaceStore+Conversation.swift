import Foundation

extension WorkspaceStore {
    var activeHeader: ActiveThreadHeader? {
        get { session.activeHeader }
        set { session.activeHeader = newValue }
    }
    var activeMessages: [Message] {
        get { session.activeMessages }
    }
    var activeThread: Conversation? {
        get { session.activeThread }
    }
    var activeThreadIsGroup: Bool {
        get { session.activeThreadIsGroup }
    }
    var hasHiddenCachedOlderMessages: Bool {
        get { session.hasHiddenCachedOlderMessages }
    }
    var hasMoreCachedHistory: Bool {
        get { session.hasMoreCachedHistory }
        set { session.hasMoreCachedHistory = newValue }
    }
    var historyAvailability: String {
        get { session.historyAvailability }
        set { session.historyAvailability = newValue }
    }
    var historyConnectionStatus: String {
        get { session.historyConnectionStatus }
        set { session.historyConnectionStatus = newValue }
    }
    var historyHasMoreBefore: Bool? {
        get { session.historyHasMoreBefore }
        set { session.historyHasMoreBefore = newValue }
    }
    var historyLoadNeedsRetry: Bool {
        get { session.historyLoadNeedsRetry }
        set { session.historyLoadNeedsRetry = newValue }
    }
    var historyReachedBeginning: Bool {
        get { session.historyReachedBeginning }
    }
    var incomingSendersByThread: [String: Set<String>] {
        get { session.incomingSendersByThread }
        set { session.incomingSendersByThread = newValue }
    }
    var inspectingReactionsForMessage: Message? {
        get { session.inspectingReactionsForMessage }
        set { session.inspectingReactionsForMessage = newValue }
    }
    var isLoadingOlderMessages: Bool {
        get { session.isLoadingOlderMessages }
        set { session.isLoadingOlderMessages = newValue }
    }
    var isJumpingToMessage: Bool {
        get { session.isJumpingToMessage }
        set { session.isJumpingToMessage = newValue }
    }
    var isViewingSearchSlice: Bool { session.isViewingSearchSlice }
    var isLoadingReactionDetails: Bool {
        get { session.isLoadingReactionDetails }
        set { session.isLoadingReactionDetails = newValue }
    }
    var isOtherTyping: Bool {
        get { session.isOtherTyping }
        set { session.isOtherTyping = newValue }
    }
    var typingSenders: [TypingSender] {
        get { session.typingSenders }
        set { session.typingSenders = newValue }
    }
    var isThreadParticipantsLoading: Bool {
        get { session.isThreadParticipantsLoading }
        set { session.isThreadParticipantsLoading = newValue }
    }
    var participantActionErrorMessage: String? {
        get { session.participantActionErrorMessage }
        set { session.participantActionErrorMessage = newValue }
    }
    var participantSearchQuery: String {
        get { session.participantSearchQuery }
        set { session.participantSearchQuery = newValue }
    }
    var participantSearchResults: [RemoteSearchResult] {
        get { session.participantSearchResults }
        set { session.participantSearchResults = newValue }
    }
    var previewImageURL: String? {
        get { session.previewImageURL }
        set { session.previewImageURL = newValue }
    }
    var reactionDetails: [MessageReactionDetail] {
        get { session.reactionDetails }
        set { session.reactionDetails = newValue }
    }
    var renderedMessages: [Message] {
        get { session.renderedMessages }
    }
    var selectedThreadID: String? {
        get { session.selectedThreadID }
    }
    var showThreadInfo: Bool {
        get { session.showThreadInfo }
        set { session.showThreadInfo = newValue }
    }
    var threadLoadState: ThreadLoadState {
        get { session.threadLoadState }
        set { session.threadLoadState = newValue }
    }
    var threadParticipants: [ThreadParticipant] {
        get { session.threadParticipants }
        set { session.threadParticipants = newValue }
    }
    func addThreadParticipant(_ contactID: String) {
        session.addThreadParticipant(contactID)
    }
    func closeReactionDetails() {
        session.closeReactionDetails()
    }
    func indexForVisibleMessage(_ id: String) -> Int? {
        session.indexForVisibleMessage(id)
    }
    func loadOlderMessages() {
        session.loadOlderMessages()
    }
    func loadOlderPage(for threadID: String) async -> Bool {
        await session.loadOlderPage(for: threadID)
    }
    func loadMessagesAround(threadID: String, messageID: String, timestampMs: Int64) async -> Bool {
        await session.loadMessagesAround(threadID: threadID, messageID: messageID, timestampMs: timestampMs)
    }
    func loadThreadParticipants() {
        session.loadThreadParticipants()
    }
    func messageGroupingInfo(for messageID: String) -> MessageGroupInfo {
        session.messageGroupingInfo(for: messageID)
    }
    func openReactionDetails(for message: Message) {
        session.openReactionDetails(for: message)
    }
    func react(to message: Message, emoji: String) {
        session.react(to: message, emoji: emoji)
    }
    func setReadVisibility(threadID: String?, messageID: String?, timestamp: Int64) {
        session.setReadVisibility(threadID: threadID, messageID: messageID, timestamp: timestamp)
    }
    func readHistory() {
        session.readHistory()
    }
    func refreshProfileAvatar() {
        session.refreshProfileAvatar()
    }
    func removeThreadParticipant(_ contactID: String) {
        session.removeThreadParticipant(contactID)
    }
    func threadNicknames(threadID: String, refresh: Bool = false) async throws -> ThreadNicknames {
        try await session.threadNicknames(threadID: threadID, refresh: refresh)
    }
    func setThreadNickname(_ nickname: String, contactID: String, threadID: String) async throws {
        try await session.setThreadNickname(nickname, contactID: contactID, threadID: threadID)
    }
    func setThreadEmoji(_ emoji: String, threadID: String) async throws {
        try await session.setThreadEmoji(emoji, threadID: threadID)
    }
    func renameActiveThread(_ name: String) {
        session.renameActiveThread(name)
    }
    func retryActiveThreadLoad() {
        session.retryActiveThreadLoad()
    }
    func searchMessagesInThread(threadID: String, query: String) async -> [InThreadMessageMatch] {
        await session.searchMessagesInThread(threadID: threadID, query: query)
    }
    func searchThreadParticipantsToAdd(_ query: String) {
        session.searchThreadParticipantsToAdd(query)
    }
    func selectThread(_ thread: Conversation) {
        session.selectThread(thread)
    }
    func openDirectChat(userID: String, name: String, avatarURL: String?) {
        let cleanID = userID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        session.openDirectChat(userID: cleanID, name: name, avatarURL: avatarURL)
    }
    func toggleMuteActiveThread() {
        session.toggleMuteActiveThread()
    }
    func updateThreadParticipantAdmin(_ contactID: String, isAdmin: Bool) {
        session.updateThreadParticipantAdmin(contactID, isAdmin: isAdmin)
    }
    func voteOnPoll(_ message: Message, option: PollOptionContent) {
        session.voteOnPoll(message, option: option)
    }
}
