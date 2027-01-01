import Foundation
import Observation

@MainActor
@Observable
final class InboxService {
    var selectedFolder: InboxFolder = .chats
    var messengerProfile: MessagingProfile?
    var threads: [Conversation] = []
    var unifiedInboxThreads: [Conversation] = []
    var unifiedInboxAccountID: String?
    var threadGeneration: UInt64 = 0
    var threadPageCursor: BackendThreadPageCursor?
    var threadPageFolder: InboxFolder?
    var hasMoreThreads = false
    var isLoadingMoreThreads = false
    var remoteSearchResults: [RemoteSearchResult] = []
    var newChatSearchResults: [RemoteSearchResult] = []
    var newChatSearchHasCompleted = false
    var isLoadingThreads: Bool = false
    var isSearchingRemote: Bool = false
    var threadBackfillBatchCount: Int = -1
    var threadBackfillDelayMs: Int = 2000
    var threadBackfillStatus: String = "idle"
    var threadBackfillPagesLoaded: Int = 0
    var threadIsGroupByID: [String: Bool] = [:]
    var isNewChatSearchActive = false
    var newChatSearchQuery: String = ""
    var sidebarPreferenceRevision = 0
    var threadParticipants: [ThreadParticipant] = []
    var participantSearchResults: [RemoteSearchResult] = []
    var participantSearchQuery = ""
    var isThreadParticipantsLoading = false
    var participantActionErrorMessage: String?
    var newChatGroupMode = false
    var groupDraftSelections: [RemoteSearchResult] = []
    var isCreatingGroup = false
    var groupCreateErrorMessage: String?
    var threadActionErrorMessage: String?
    var isThreadActionRunning = false
    var isPollSending = false
    var pollSendErrorMessage: String?
    var searchQuery = ""
    var showUnreadOnly = false
    var selectedContactsSection: MessengerContactsSection = .people
    var messengerContacts: [MessengerContactItem] = []
    var messengerContactGroups: [MessengerGroupItem] = []
    var isLoadingContacts = false
    var contactsErrorMessage: String?
}
