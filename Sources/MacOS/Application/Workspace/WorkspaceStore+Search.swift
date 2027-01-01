import Foundation

struct QuickSwitchRemoteItem: Identifiable, Hashable, Sendable {
    let provider: MessagingProviderID
    let account: MessagingAccountID?
    let result: RemoteSearchResult

    var id: String {
        let key = result.nativeThreadID ?? result.nativeUserID ?? "\(result.index)"
        return "\(provider.rawValue):\(account?.value ?? ""):\(key)"
    }
}

extension WorkspaceStore {
    var groupCreateErrorMessage: String? {
        get { session.groupCreateErrorMessage }
        set { session.groupCreateErrorMessage = newValue }
    }
    var groupDraftSelections: [RemoteSearchResult] {
        get { session.groupDraftSelections }
        set { session.groupDraftSelections = newValue }
    }
    var isCreatingGroup: Bool {
        get { session.isCreatingGroup }
        set { session.isCreatingGroup = newValue }
    }
    var isSearchingRemote: Bool {
        get { session.isSearchingRemote }
        set { session.isSearchingRemote = newValue }
    }
    var newChatGroupMode: Bool {
        get { session.newChatGroupMode }
        set { session.newChatGroupMode = newValue }
    }
    var newChatSearchHasCompleted: Bool {
        get { session.newChatSearchHasCompleted }
        set { session.newChatSearchHasCompleted = newValue }
    }
    var newChatSearchQuery: String {
        get { session.newChatSearchQuery }
        set { session.newChatSearchQuery = newValue }
    }
    var newChatSearchResults: [RemoteSearchResult] {
        get { session.newChatSearchResults }
        set { session.newChatSearchResults = newValue }
    }
    var remoteSearchResults: [RemoteSearchResult] {
        get { session.remoteSearchResults }
        set { session.remoteSearchResults = newValue }
    }
    var searchFocusTrigger: Int {
        get { session.searchFocusTrigger }
        set { session.searchFocusTrigger = newValue }
    }
    var searchQuery: String {
        get { session.searchQuery }
        set {
            if activeProviderID == .zalo, let zalo = zaloAdapter {
                for accountStore in zalo.connectedStores { accountStore.searchQuery = newValue }
            } else {
                session.searchQuery = newValue
            }
        }
    }
    var showNewChatSheet: Bool {
        get { session.showNewChatSheet }
        set { session.showNewChatSheet = newValue }
    }
    func clearGroupDraftSelections() {
        session.clearGroupDraftSelections()
    }
    func closeNewChat() {
        session.closeNewChat()
    }
    func createGroupFromDraft() {
        session.createGroupFromDraft()
    }
    func finishNewChatSheetDismissal() {
        session.finishNewChatSheetDismissal()
    }
    func isGroupSelected(_ result: RemoteSearchResult) -> Bool {
        session.isGroupSelected(result)
    }
    func openNewChat() {
        if activeProviderID == .zalo { prepareZaloAccountForNewChat() }
        session.openNewChat()
    }
    func searchNewChatRecipients(_ query: String) {
        session.searchNewChatRecipients(query)
    }
    func selectNewChatRecipient(_ result: RemoteSearchResult) {
        session.selectNewChatRecipient(result)
    }
    func selectRemoteSearchResult(_ result: RemoteSearchResult) {
        session.selectRemoteSearchResult(result)
    }
    func toggleNewChatGroupSelection(_ result: RemoteSearchResult) {
        session.toggleNewChatGroupSelection(result)
    }
    func triggerRemoteSearch() {
        if activeProviderID == .zalo && selectedFolder == .hidden {
            session.remoteSearchResults = []
            session.isSearchingRemote = false
            return
        }
        session.triggerRemoteSearch()
    }
}
