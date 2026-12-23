import Foundation
import Observation

@MainActor @Observable
final class ZaloStore: MessagingSession {
    @ObservationIgnored let process = BackendProcess(provider: .zalo)
    @ObservationIgnored var eventTask: Task<Void, Never>?
    var messageCache: [String: [Message]] = [:]
    @ObservationIgnored var groupingByThread: [String: MessageGroupingCache] = [:]
    var groupingRevisionByThread: [String: Int] = [:]
    @ObservationIgnored var groupingGenerationByThread: [String: Int] = [:]
    @ObservationIgnored var olderHistoryRequestID: UUID?
    var groupIDs: Set<String> = []
    var account: String?
    var qrImage: String = ""
    var qrStatus: String = ""
    var phoneSyncStatus: ZaloPhoneSyncStatus?
    var phoneSyncError: String?
    var phoneSyncBusy = false
    @ObservationIgnored var generation = UUID()
    @ObservationIgnored var historyExhausted: Set<String> = []
    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var remoteSearchTask: Task<Void, Never>?
    @ObservationIgnored var draftThreads: Set<String> = []
    @ObservationIgnored var drafts: [String: String] = [:]
    @ObservationIgnored var logoutTask: Task<Void, Never>?
    var blockedThreads: [String: Bool] = [:]
    var selectedThreadID: String?
    var renderedMessages: [Message] { selectedThreadID.flatMap { messageCache[$0] } ?? [] }
    var isE2EEPinChallengeActive: Bool { false }
    var canCreatePollInActiveThread: Bool { activeThreadIsGroup }
    var pastedImagesByThread: [String: [PastedChatImage]] = [:]
    var sendingPastedThreadID: String?
    var pastedImages: [PastedChatImage] { selectedThreadID.flatMap { pastedImagesByThread[$0] } ?? [] }
    var isSendingPastedImages: Bool { sendingPastedThreadID != nil && sendingPastedThreadID == selectedThreadID }
    var hasSendablePastedImages: Bool {
        pastedImages.contains { $0.state == .ready } && !pastedImages.contains { $0.state != .ready }
    }
    var activeHeader: ActiveThreadHeader? = nil
    var authState: AuthState = .loading
    var composerFocusTrigger: Int = 0
    var currentDraft: String = ""
    var editingMessageID: String? = nil
    var fileSendErrorMessage: String? = nil
    var forwardingMessage: Message? = nil
    var gifCatalog: [RecentGIF] = []
    var gifCatalogErrorMessage: String? = nil
    var groupCreateErrorMessage: String? = nil
    var groupDraftSelections: [RemoteSearchResult] = []
    var hasMoreCachedHistory: Bool = false
    var hasMoreThreads: Bool = false
    var historyAvailability: String = ""
    var historyConnectionStatus: String = ""
    var historyHasMoreBefore: Bool? = nil
    var historyLoadNeedsRetry: Bool = false
    var incomingSendersByThread: [String: Set<String>] = [:]
    var inspectingReactionsForMessage: Message? = nil
    var isCreatingGroup: Bool = false
    var isLoadingGifs: Bool = false
    var isLoadingMoreThreads: Bool = false
    var isLoadingOlderMessages: Bool = false
    var isLoadingReactionDetails: Bool = false
    var isLoadingThreads: Bool = false
    var isOtherTyping: Bool = false
    var isPollSending: Bool = false
    var isSearchingRemote: Bool = false
    var isSendingFile: Bool = false
    var isSendingPickerMedia: Bool = false
    var isThreadActionRunning: Bool = false
    var isThreadParticipantsLoading: Bool = false
    var latestRevision: Int = 0
    var newChatGroupMode: Bool = false
    var newChatSearchHasCompleted: Bool = false
    var newChatSearchQuery: String = ""
    var newChatSearchResults: [RemoteSearchResult] = []
    var outgoingSendRevision: Int = 0
    var outgoingSendThreadID: String? = nil
    var participantActionErrorMessage: String? = nil
    var participantSearchQuery: String = ""
    var participantSearchResults: [RemoteSearchResult] = []
    var pendingUnsendMessage: Message? = nil
    var pollSendErrorMessage: String? = nil
    var preparingReply: Bool = false
    var previewImageURL: String? = nil
    var profile: MessagingProfile? = nil
    var reactionDetails: [MessageReactionDetail] = []
    var remoteSearchResults: [RemoteSearchResult] = []
    var replyFailed: Bool = false
    var replyFailureMessage: String? = nil
    var replyingToMessage: Message? = nil
    var pendingDraftMentions: [MessageMention] = []
    var searchFocusTrigger: Int = 0
    var searchQuery: String = ""
    var selectedFolder: InboxFolder = .chats
    var showNewChatSheet: Bool = false
    var showRestoreSheet: Bool = false
    var showThreadInfo: Bool = false
    var showUnreadOnly: Bool = false
    var stickerCatalog: [StickerItem] = []
    var threadActionErrorMessage: String? = nil
    var threadLoadState: ThreadLoadState = .idle
    var threadParticipants: [ThreadParticipant] = []
    var threads: [Conversation] = []
    var uncertainSends: [UncertainSend] = []
    var unreadTotalCount: Int = 0
    var recoveryState: SessionConnectionState = .online
    var pinnedThreadIDs: [String] = []
    var unreadBadgeCount: Int? { unreadTotalCount }
    var filteredThreads: [Conversation] { threads.filter { (!showUnreadOnly || $0.isUnread) && (searchQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(searchQuery)) } }
    var activeThread: Conversation? { threads.first { $0.id == selectedThreadID } }
    var activeThreadIsGroup: Bool { selectedThreadID.map { groupIDs.contains($0) } ?? false }
    var activeMessages: [Message] { renderedMessages }
    var hasHiddenCachedOlderMessages: Bool { hasMoreCachedHistory }
    var historyReachedBeginning: Bool { !hasMoreCachedHistory && historyHasMoreBefore == false }
}
