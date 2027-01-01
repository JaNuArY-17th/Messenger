import Foundation

extension MessengerStore {
    public var pollSendErrorMessage: String? {
        get { inboxService.pollSendErrorMessage }
        set { inboxService.pollSendErrorMessage = newValue }
        _modify { yield &inboxService.pollSendErrorMessage }
    }
    public var isPollSending: Bool {
        get { inboxService.isPollSending }
        set { inboxService.isPollSending = newValue }
        _modify { yield &inboxService.isPollSending }
    }
    public internal(set) var isThreadActionRunning: Bool {
        get { inboxService.isThreadActionRunning }
        set { inboxService.isThreadActionRunning = newValue }
        _modify { yield &inboxService.isThreadActionRunning }
    }
    public var threadActionErrorMessage: String? {
        get { inboxService.threadActionErrorMessage }
        set { inboxService.threadActionErrorMessage = newValue }
        _modify { yield &inboxService.threadActionErrorMessage }
    }
    public var groupCreateErrorMessage: String? {
        get { inboxService.groupCreateErrorMessage }
        set { inboxService.groupCreateErrorMessage = newValue }
        _modify { yield &inboxService.groupCreateErrorMessage }
    }
    public var isCreatingGroup: Bool {
        get { inboxService.isCreatingGroup }
        set { inboxService.isCreatingGroup = newValue }
        _modify { yield &inboxService.isCreatingGroup }
    }
    public internal(set) var groupDraftSelections: [RemoteSearchResult] {
        get { inboxService.groupDraftSelections }
        set { inboxService.groupDraftSelections = newValue }
        _modify { yield &inboxService.groupDraftSelections }
    }
    public var newChatGroupMode: Bool {
        get { inboxService.newChatGroupMode }
        set { inboxService.newChatGroupMode = newValue }
        _modify { yield &inboxService.newChatGroupMode }
    }
    public var participantActionErrorMessage: String? {
        get { inboxService.participantActionErrorMessage }
        set { inboxService.participantActionErrorMessage = newValue }
        _modify { yield &inboxService.participantActionErrorMessage }
    }
    public internal(set) var isThreadParticipantsLoading: Bool {
        get { inboxService.isThreadParticipantsLoading }
        set { inboxService.isThreadParticipantsLoading = newValue }
        _modify { yield &inboxService.isThreadParticipantsLoading }
    }
    public var participantSearchQuery: String {
        get { inboxService.participantSearchQuery }
        set { inboxService.participantSearchQuery = newValue }
        _modify { yield &inboxService.participantSearchQuery }
    }
    public internal(set) var participantSearchResults: [RemoteSearchResult] {
        get { inboxService.participantSearchResults }
        set { inboxService.participantSearchResults = newValue }
        _modify { yield &inboxService.participantSearchResults }
    }
    public internal(set) var threadParticipants: [ThreadParticipant] {
        get { inboxService.threadParticipants }
        set { inboxService.threadParticipants = newValue }
        _modify { yield &inboxService.threadParticipants }
    }
    public var selectedFolder: InboxFolder {
        get { inboxService.selectedFolder }
        set { inboxService.selectedFolder = newValue }
        _modify { yield &inboxService.selectedFolder }
    }
    public var selectedContactsSection: MessengerContactsSection {
        get { inboxService.selectedContactsSection }
        set { inboxService.selectedContactsSection = newValue }
        _modify { yield &inboxService.selectedContactsSection }
    }
    public internal(set) var messengerContacts: [MessengerContactItem] {
        get { inboxService.messengerContacts }
        set { inboxService.messengerContacts = newValue }
        _modify { yield &inboxService.messengerContacts }
    }
    public internal(set) var messengerContactGroups: [MessengerGroupItem] {
        get { inboxService.messengerContactGroups }
        set { inboxService.messengerContactGroups = newValue }
        _modify { yield &inboxService.messengerContactGroups }
    }
    public internal(set) var isLoadingContacts: Bool {
        get { inboxService.isLoadingContacts }
        set { inboxService.isLoadingContacts = newValue }
        _modify { yield &inboxService.isLoadingContacts }
    }
    public internal(set) var contactsErrorMessage: String? {
        get { inboxService.contactsErrorMessage }
        set { inboxService.contactsErrorMessage = newValue }
        _modify { yield &inboxService.contactsErrorMessage }
    }
    public var messengerProfile: MessagingProfile? {
        get { inboxService.messengerProfile }
        set { inboxService.messengerProfile = newValue }
        _modify { yield &inboxService.messengerProfile }
    }
    public var threads: [Conversation] {
        get { inboxService.threads }
        set { inboxService.threads = newValue }
        _modify { yield &inboxService.threads }
    }
    var threadGeneration: UInt64 {
        get { inboxService.threadGeneration }
        set { inboxService.threadGeneration = newValue }
        _modify { yield &inboxService.threadGeneration }
    }
    var threadPageCursor: BackendThreadPageCursor? {
        get { inboxService.threadPageCursor }
        set { inboxService.threadPageCursor = newValue }
        _modify { yield &inboxService.threadPageCursor }
    }
    var threadPageFolder: InboxFolder? {
        get { inboxService.threadPageFolder }
        set { inboxService.threadPageFolder = newValue }
        _modify { yield &inboxService.threadPageFolder }
    }
    var hasMoreThreads: Bool {
        get { inboxService.hasMoreThreads }
        set { inboxService.hasMoreThreads = newValue }
        _modify { yield &inboxService.hasMoreThreads }
    }
    var isLoadingMoreThreads: Bool {
        get { inboxService.isLoadingMoreThreads }
        set { inboxService.isLoadingMoreThreads = newValue }
        _modify { yield &inboxService.isLoadingMoreThreads }
    }
    public var remoteSearchResults: [RemoteSearchResult] {
        get { inboxService.remoteSearchResults }
        set { inboxService.remoteSearchResults = newValue }
        _modify { yield &inboxService.remoteSearchResults }
    }
    public var newChatSearchResults: [RemoteSearchResult] {
        get { inboxService.newChatSearchResults }
        set { inboxService.newChatSearchResults = newValue }
        _modify { yield &inboxService.newChatSearchResults }
    }
    public var newChatSearchHasCompleted: Bool {
        get { inboxService.newChatSearchHasCompleted }
        set { inboxService.newChatSearchHasCompleted = newValue }
        _modify { yield &inboxService.newChatSearchHasCompleted }
    }
    public var isLoadingThreads: Bool {
        get { inboxService.isLoadingThreads }
        set { inboxService.isLoadingThreads = newValue }
        _modify { yield &inboxService.isLoadingThreads }
    }
    public var isSearchingRemote: Bool {
        get { inboxService.isSearchingRemote }
        set { inboxService.isSearchingRemote = newValue }
        _modify { yield &inboxService.isSearchingRemote }
    }
    public var threadBackfillBatchCount: Int {
        get { inboxService.threadBackfillBatchCount }
        set { inboxService.threadBackfillBatchCount = newValue }
        _modify { yield &inboxService.threadBackfillBatchCount }
    }
    public var threadBackfillDelayMs: Int {
        get { inboxService.threadBackfillDelayMs }
        set { inboxService.threadBackfillDelayMs = newValue }
        _modify { yield &inboxService.threadBackfillDelayMs }
    }
    public internal(set) var threadBackfillStatus: String {
        get { inboxService.threadBackfillStatus }
        set { inboxService.threadBackfillStatus = newValue }
        _modify { yield &inboxService.threadBackfillStatus }
    }
    public internal(set) var threadBackfillPagesLoaded: Int {
        get { inboxService.threadBackfillPagesLoaded }
        set { inboxService.threadBackfillPagesLoaded = newValue }
        _modify { yield &inboxService.threadBackfillPagesLoaded }
    }
    var threadIsGroupByID: [String: Bool] {
        get { inboxService.threadIsGroupByID }
        set { inboxService.threadIsGroupByID = newValue }
        _modify { yield &inboxService.threadIsGroupByID }
    }
    var isNewChatSearchActive: Bool {
        get { inboxService.isNewChatSearchActive }
        set { inboxService.isNewChatSearchActive = newValue }
        _modify { yield &inboxService.isNewChatSearchActive }
    }
    public var searchQuery: String {
        get { inboxService.searchQuery }
        set { inboxService.searchQuery = newValue }
    }
    public var showUnreadOnly: Bool {
        get { inboxService.showUnreadOnly }
        set { inboxService.showUnreadOnly = newValue }
    }
    public var newChatSearchQuery: String {
        get { inboxService.newChatSearchQuery }
        set { inboxService.newChatSearchQuery = newValue }
        _modify { yield &inboxService.newChatSearchQuery }
    }
    var sidebarPreferenceRevision: Int {
        get { inboxService.sidebarPreferenceRevision }
        set { inboxService.sidebarPreferenceRevision = newValue }
        _modify { yield &inboxService.sidebarPreferenceRevision }
    }
}
