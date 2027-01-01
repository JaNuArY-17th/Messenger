import Foundation
import Observation

enum ZaloContactsSection: String, CaseIterable, Identifiable, Sendable {
    case friends
    case groups
    case friendRequests
    case groupInvitations

    var id: String { rawValue }
}

@MainActor @Observable
final class ZaloStore: MessagingSession {
    let zaloCalls = ZaloCallController()
    @ObservationIgnored var process = BackendProcess(provider: .zalo)
    let fixedAccountSlot: String
    var accountSlots: [ZaloAccountSlot] = []
    var selectedAccountSlot = "default"
    var inactiveUnreadCounts: [String: Int] = [:]
    @ObservationIgnored var accountMonitorTask: Task<Void, Never>?
    @ObservationIgnored var accountMonitorProcess: BackendProcess?
    @ObservationIgnored var switchingAccount = false
    @ObservationIgnored var backendStartWaiters: Set<UUID> = []
    var backendStartTask: Task<Void, Never>?
    var isStartingBackend: Bool { backendStartTask != nil }
    var hiddenThreadsUnlocked = false
    @ObservationIgnored var hiddenZaloThreads: [Conversation] = []
    var visibleZaloThreads: [Conversation] = []
    var categories: [ZaloCategory] = []
    var threadCategories: [String: [ZaloCategory]] = [:]
    var selectedZaloCategoryIDs: Set<String> = []
    var strangerFilterAvailable = false
    var strangerFilterEnabled = false
    var strangerThreadIDs: Set<String> = []
    var showCategoryManagement = false
    var selectedContactsSection: ZaloContactsSection = .friends
    var contactsSearchQuery = ""
    var showContactsAddFriendSheet = false
    var zaloThemePalette: ZaloThemePalette? = {
        guard let data = UserDefaults.standard.data(forKey: "zalo.themePalette") else { return nil }
        return try? ZaloThemePalette.read(data)
    }()

    init(accountSlot: String = "default") {
        self.fixedAccountSlot = accountSlot
    }

    func setZaloThemePalette(_ palette: ZaloThemePalette?) {
        zaloThemePalette = palette
        if let palette, let data = try? JSONEncoder().encode(palette) {
            UserDefaults.standard.set(data, forKey: "zalo.themePalette")
        } else {
            UserDefaults.standard.removeObject(forKey: "zalo.themePalette")
        }
    }

    var zaloWallpaper: String?
    var zaloWallpaperDim = 0.15
    var moderationThreadID: String?
    @ObservationIgnored var eventTask: Task<Void, Never>?
    @ObservationIgnored var typingExpiryTask: Task<Void, Never>?
    var messageCache: [String: [Message]] = [:]
    @ObservationIgnored var groupingByThread: [String: MessageGroupingCache] = [:]
    var groupingRevisionByThread: [String: Int] = [:]
    @ObservationIgnored var groupingGenerationByThread: [String: Int] = [:]
    @ObservationIgnored var olderHistoryRequestID: UUID?
    var groupIDs: Set<String> = []
    var account: String?
    var qrImage: String = ""
    var qrStatus: String = ""
    var needsPostLoginImportPrompt = false
    let backupImport = ZaloBackupImportController()
    var phoneSyncStatus: ZaloPhoneSyncStatus?
    var phoneSyncError: String?
    var phoneSyncBusy = false
    @ObservationIgnored var generation = UUID()
    @ObservationIgnored var historyExhausted: Set<String> = []
    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var remoteSearchTask: Task<Void, Never>?
    @ObservationIgnored var participantSearchTask: Task<Void, Never>?
    @ObservationIgnored var suppressTypingOnDraftChange = false
    @ObservationIgnored var draftThreads: Set<String> = []
    @ObservationIgnored var drafts: [String: String] = [:]
    @ObservationIgnored var logoutTask: Task<Void, Never>?
    var blockedThreads: [String: Bool] = [:]
    var selectedThreadID: String?
    var renderedMessages: [Message] { selectedThreadID.flatMap { messageCache[$0] } ?? [] }
    var canCreatePollInActiveThread: Bool { activeThreadIsGroup }
    var pastedImagesByThread: [String: [PastedChatImage]] = [:]
    var pendingFilesByThread: [String: [ZaloPendingFile]] = [:]
    var pendingFiles: [ZaloPendingFile] { selectedThreadID.flatMap { pendingFilesByThread[$0] } ?? [] }
    var sendingPastedThreadID: String?
    var pastedImages: [PastedChatImage] { selectedThreadID.flatMap { pastedImagesByThread[$0] } ?? [] }
    var isSendingPastedImages: Bool { sendingPastedThreadID != nil && sendingPastedThreadID == selectedThreadID }
    var hasSendablePastedImages: Bool {
        pastedImages.contains { $0.state == .ready } && !pastedImages.contains { $0.state != .ready }
    }
    var activeHeader: ActiveThreadHeader? = nil
    var authState: AuthState = .loading
    var composerFocusTrigger: Int = 0
    @ObservationIgnored var lastTypingSentAt: Date?
    @ObservationIgnored var lastTypingThread: String?
    var currentDraft: String = "" {
        didSet {
            if let thread = selectedThreadID {
                drafts[thread] = currentDraft
            }
            guard !suppressTypingOnDraftChange, !currentDraft.isEmpty, let thread = selectedThreadID, let api else { return }
            let now = Date()
            guard lastTypingThread != thread || lastTypingSentAt.map({ now.timeIntervalSince($0) >= 4 }) != false else { return }
            lastTypingThread = thread
            lastTypingSentAt = now
            Task { await api.sendTyping(thread: thread) }
        }
    }
    func setCurrentDraftProgrammatically(_ text: String) {
        suppressTypingOnDraftChange = true
        currentDraft = text
        suppressTypingOnDraftChange = false
    }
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
    func matchesCategoryFilter(threadID: String, categoryIDs: Set<String>, strangersOnly: Bool) -> Bool {
        (categoryIDs.isEmpty || !(Set(threadCategories[threadID, default: []].map(\.id)).isDisjoint(with: categoryIDs))) &&
        (!strangersOnly || strangerThreadIDs.contains(threadID))
    }
    var filteredThreads: [Conversation] {
        let hiddenIDs = Set(hiddenZaloThreads.map(\.id))
        return threads.filter {
            (selectedFolder == .hidden ? hiddenThreadsUnlocked && hiddenIDs.contains($0.id) : !hiddenIDs.contains($0.id)) &&
            (!showUnreadOnly || $0.isUnread) &&
            matchesCategoryFilter(threadID: $0.id, categoryIDs: selectedZaloCategoryIDs, strangersOnly: strangerFilterEnabled) &&
            (searchQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(searchQuery))
        }
    }
    var activeThread: Conversation? { threads.first { $0.id == selectedThreadID } }
    var activeThreadIsGroup: Bool { selectedThreadID.map { groupIDs.contains($0) } ?? false }
    var activeMessages: [Message] { renderedMessages }
    var hasHiddenCachedOlderMessages: Bool { hasMoreCachedHistory }
    var historyReachedBeginning: Bool { !hasMoreCachedHistory && historyHasMoreBefore == false }

    func savedDraftText(for threadID: String) -> String? {
        DraftPreviewFormatter.normalize(drafts[threadID])
    }
}
