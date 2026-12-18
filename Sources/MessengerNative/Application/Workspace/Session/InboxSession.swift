import Foundation

@MainActor
protocol InboxSession: AnyObject {
    var filteredThreads: [Conversation] { get }
    var hasMoreThreads: Bool { get set }
    var isLoadingMoreThreads: Bool { get set }
    var isLoadingThreads: Bool { get set }
    var isThreadActionRunning: Bool { get set }
    var pinnedThreadIDs: [String] { get }
    var selectedFolder: InboxFolder { get set }
    var showUnreadOnly: Bool { get set }
    var threadActionErrorMessage: String? { get set }
    var threads: [Conversation] { get set }
    var unreadTotalCount: Int { get set }
    var unreadMessageCount: Int? { get }
    var unreadBadgeCount: Int? { get }
    func acceptActiveMessageRequest()
    func archiveActiveThread()
    func hasUncertainSend(threadID: String) -> Bool
    func isKnownDirectThread(_ id: String) -> Bool
    func isThreadBlockedLocally(_ id: String) -> Bool
    func loadUnreadConversations()
    func loadMoreNativeThreads()
    func performSidebarAction(_ action: SidebarAction, threadID: String)
    func setThreadsPinned(_ ids: [String], pinned: Bool)
    func setUnreadFilter(_ enabled: Bool)
    func switchFolder(_ folder: InboxFolder)
}

extension InboxSession {
    func loadUnreadConversations() {}
    var unreadMessageCount: Int? { nil }
    var unreadBadgeCount: Int? { unreadMessageCount }
}
