import Foundation
import Observation

@MainActor
@Observable
final class ConversationService {
    var activeHeader: ActiveThreadHeader?
    var themeByThread: [String: ConversationTheme] = [:]
    var messagesByThread: [String: [Message]] = [:]
    var messageTimestampsByThread: [String: MessageTimestampIndex] = [:]
    var isLoadingOlderMessages = false
    var hasMoreCachedHistory = false
    var historyHasMoreBefore: Bool?
    var historyAvailability = "unknown"
    var historyConnectionStatus = "disconnected"
    var isOtherTyping: Bool = false
    var typingSenders: [TypingSender] = []
    var pendingThreadSwitchID: String?
    var pendingThreadSwitchAt: Date?
    var historyRequest: UUID?
    var historyLoadNeedsRetry = false
    var threadLoadState: ThreadLoadState = .idle
    var latestRevision: Int = 0
    var outgoingSendRevision = 0
    var outgoingSendThreadID: String?
    var incomingSendersByThread: [String: Set<String>] = [:]
    var inspectingReactionsForMessage: Message?
    var reactionDetails: [MessageReactionDetail] = []
    var isLoadingReactionDetails: Bool = false
    var reactionDetailsByMessageID: [String: [MessageReactionDetail]] = [:]
    var groupingByMessageIDByThread: [String: MessageGroupingCache] = [:]
    var groupingGenerationByThread: [String: UInt64] = [:]
    var groupingRevisionByThread: [String: UInt64] = [:]
    var initialHistoryFetchedThreads: Set<String> = []
}
