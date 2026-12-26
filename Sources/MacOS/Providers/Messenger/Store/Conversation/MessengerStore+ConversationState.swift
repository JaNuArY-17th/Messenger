import Foundation

extension MessengerStore {
    public var activeHeader: ActiveThreadHeader? {
        get { conversationService.activeHeader }
        set { conversationService.activeHeader = newValue }
        _modify { yield &conversationService.activeHeader }
    }
    public var messagesByThread: [String: [Message]] {
        get { conversationService.messagesByThread }
        set { conversationService.messagesByThread = newValue }
        _modify { yield &conversationService.messagesByThread }
    }
    var messageTimestampsByThread: [String: MessageTimestampIndex] {
        get { conversationService.messageTimestampsByThread }
        set { conversationService.messageTimestampsByThread = newValue }
        _modify { yield &conversationService.messageTimestampsByThread }
    }
    public internal(set) var isLoadingOlderMessages: Bool {
        get { conversationService.isLoadingOlderMessages }
        set { conversationService.isLoadingOlderMessages = newValue }
        _modify { yield &conversationService.isLoadingOlderMessages }
    }
    var hasMoreCachedHistory: Bool {
        get { conversationService.hasMoreCachedHistory }
        set { conversationService.hasMoreCachedHistory = newValue }
        _modify { yield &conversationService.hasMoreCachedHistory }
    }
    var historyHasMoreBefore: Bool? {
        get { conversationService.historyHasMoreBefore }
        set { conversationService.historyHasMoreBefore = newValue }
        _modify { yield &conversationService.historyHasMoreBefore }
    }
    var historyAvailability: String {
        get { conversationService.historyAvailability }
        set { conversationService.historyAvailability = newValue }
        _modify { yield &conversationService.historyAvailability }
    }
    var historyConnectionStatus: String {
        get { conversationService.historyConnectionStatus }
        set { conversationService.historyConnectionStatus = newValue }
        _modify { yield &conversationService.historyConnectionStatus }
    }
    public var isOtherTyping: Bool {
        get { conversationService.isOtherTyping }
        set { conversationService.isOtherTyping = newValue }
        _modify { yield &conversationService.isOtherTyping }
    }
    public var typingSenders: [TypingSender] {
        get { conversationService.typingSenders }
        set { conversationService.typingSenders = newValue }
        _modify { yield &conversationService.typingSenders }
    }
    var pendingThreadSwitchID: String? {
        get { conversationService.pendingThreadSwitchID }
        set { conversationService.pendingThreadSwitchID = newValue }
        _modify { yield &conversationService.pendingThreadSwitchID }
    }
    var pendingThreadSwitchAt: Date? {
        get { conversationService.pendingThreadSwitchAt }
        set { conversationService.pendingThreadSwitchAt = newValue }
        _modify { yield &conversationService.pendingThreadSwitchAt }
    }
    var historyRequest: UUID? {
        get { conversationService.historyRequest }
        set { conversationService.historyRequest = newValue }
        _modify { yield &conversationService.historyRequest }
    }
    var historyLoadNeedsRetry: Bool {
        get { conversationService.historyLoadNeedsRetry }
        set { conversationService.historyLoadNeedsRetry = newValue }
        _modify { yield &conversationService.historyLoadNeedsRetry }
    }
    public var threadLoadState: ThreadLoadState {
        get { conversationService.threadLoadState }
        set { conversationService.threadLoadState = newValue }
        _modify { yield &conversationService.threadLoadState }
    }
    public var latestRevision: Int {
        get { conversationService.latestRevision }
        set { conversationService.latestRevision = newValue }
        _modify { yield &conversationService.latestRevision }
    }
    public internal(set) var outgoingSendRevision: Int {
        get { conversationService.outgoingSendRevision }
        set { conversationService.outgoingSendRevision = newValue }
        _modify { yield &conversationService.outgoingSendRevision }
    }
    public internal(set) var outgoingSendThreadID: String? {
        get { conversationService.outgoingSendThreadID }
        set { conversationService.outgoingSendThreadID = newValue }
        _modify { yield &conversationService.outgoingSendThreadID }
    }
    public var incomingSendersByThread: [String: Set<String>] {
        get { conversationService.incomingSendersByThread }
        set { conversationService.incomingSendersByThread = newValue }
        _modify { yield &conversationService.incomingSendersByThread }
    }
    public var inspectingReactionsForMessage: Message? {
        get { conversationService.inspectingReactionsForMessage }
        set { conversationService.inspectingReactionsForMessage = newValue }
        _modify { yield &conversationService.inspectingReactionsForMessage }
    }
    public var reactionDetails: [MessageReactionDetail] {
        get { conversationService.reactionDetails }
        set { conversationService.reactionDetails = newValue }
        _modify { yield &conversationService.reactionDetails }
    }
    public var isLoadingReactionDetails: Bool {
        get { conversationService.isLoadingReactionDetails }
        set { conversationService.isLoadingReactionDetails = newValue }
        _modify { yield &conversationService.isLoadingReactionDetails }
    }
    var reactionDetailsByMessageID: [String: [MessageReactionDetail]] {
        get { conversationService.reactionDetailsByMessageID }
        set { conversationService.reactionDetailsByMessageID = newValue }
        _modify { yield &conversationService.reactionDetailsByMessageID }
    }
    var groupingByMessageIDByThread: [String: MessageGroupingCache] {
        get { conversationService.groupingByMessageIDByThread }
        set { conversationService.groupingByMessageIDByThread = newValue }
        _modify { yield &conversationService.groupingByMessageIDByThread }
    }
    var groupingGenerationByThread: [String: UInt64] {
        get { conversationService.groupingGenerationByThread }
        set { conversationService.groupingGenerationByThread = newValue }
        _modify { yield &conversationService.groupingGenerationByThread }
    }
    var groupingRevisionByThread: [String: UInt64] {
        get { conversationService.groupingRevisionByThread }
        set { conversationService.groupingRevisionByThread = newValue }
        _modify { yield &conversationService.groupingRevisionByThread }
    }
    var initialHistoryFetchedThreads: Set<String> {
        get { conversationService.initialHistoryFetchedThreads }
        set { conversationService.initialHistoryFetchedThreads = newValue }
        _modify { yield &conversationService.initialHistoryFetchedThreads }
    }
}
