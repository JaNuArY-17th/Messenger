import Foundation

@MainActor
protocol SearchSession: AnyObject {
    var groupCreateErrorMessage: String? { get set }
    var groupDraftSelections: [RemoteSearchResult] { get set }
    var isCreatingGroup: Bool { get set }
    var isSearchingRemote: Bool { get set }
    var newChatGroupMode: Bool { get set }
    var newChatSearchHasCompleted: Bool { get set }
    var newChatSearchQuery: String { get set }
    var newChatSearchResults: [RemoteSearchResult] { get set }
    var remoteSearchResults: [RemoteSearchResult] { get set }
    var searchFocusTrigger: Int { get set }
    var searchQuery: String { get set }
    var showNewChatSheet: Bool { get set }
    func clearGroupDraftSelections()
    func closeNewChat()
    func createGroupFromDraft()
    func finishNewChatSheetDismissal()
    func isGroupSelected(_ result: RemoteSearchResult) -> Bool
    func openNewChat()
    func searchNewChatRecipients(_ query: String)
    func selectNewChatRecipient(_ result: RemoteSearchResult)
    func selectRemoteSearchResult(_ result: RemoteSearchResult)
    func toggleNewChatGroupSelection(_ result: RemoteSearchResult)
    func triggerRemoteSearch()
    func quickSwitchSearch(_ query: String) async -> [RemoteSearchResult]
}

extension SearchSession {
    func quickSwitchSearch(_ query: String) async -> [RemoteSearchResult] { [] }
}
