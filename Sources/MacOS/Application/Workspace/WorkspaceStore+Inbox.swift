import Foundation

extension WorkspaceStore {
    var filteredThreads: [Conversation] {
        get { session.filteredThreads }
    }
    var hasMoreThreads: Bool {
        get { session.hasMoreThreads }
        set { session.hasMoreThreads = newValue }
    }
    var isLoadingMoreThreads: Bool {
        get { session.isLoadingMoreThreads }
        set { session.isLoadingMoreThreads = newValue }
    }
    var isLoadingThreads: Bool {
        get { session.isLoadingThreads }
        set { session.isLoadingThreads = newValue }
    }
    var isThreadActionRunning: Bool {
        get { session.isThreadActionRunning }
        set { session.isThreadActionRunning = newValue }
    }
    var pinnedThreadIDs: [String] {
        get { session.pinnedThreadIDs }
    }
    var selectedFolder: InboxFolder {
        get { session.selectedFolder }
        set { session.selectedFolder = newValue }
    }
    var showUnreadOnly: Bool {
        get { session.showUnreadOnly }
        set {
            if activeProviderID == .zalo, let zalo = zaloAdapter {
                for accountStore in zalo.connectedStores { accountStore.showUnreadOnly = newValue }
            } else {
                session.showUnreadOnly = newValue
            }
        }
    }
    var threadActionErrorMessage: String? {
        get { session.threadActionErrorMessage }
        set { session.threadActionErrorMessage = newValue }
    }
    var threads: [Conversation] {
        get { session.threads }
        set { session.threads = newValue }
    }
    var unreadTotalCount: Int {
        get { session.unreadTotalCount }
        set { session.unreadTotalCount = newValue }
    }
    func acceptActiveMessageRequest() {
        session.acceptActiveMessageRequest()
    }
    func archiveActiveThread() {
        session.archiveActiveThread()
    }
    func hasUncertainSend(threadID: String) -> Bool {
        session.hasUncertainSend(threadID: threadID)
    }
    func isKnownDirectThread(_ id: String) -> Bool {
        session.isKnownDirectThread(id)
    }
    func isThreadBlockedLocally(_ id: String) -> Bool {
        session.isThreadBlockedLocally(id)
    }
    func loadMoreNativeThreads() {
        session.loadMoreNativeThreads()
    }
    func performSidebarAction(_ action: SidebarAction, threadID: String) {
        session.performSidebarAction(action, threadID: threadID)
    }
    func setThreadsPinned(_ ids: [String], pinned: Bool) {
        session.setThreadsPinned(ids, pinned: pinned)
    }
    func setUnreadFilter(_ enabled: Bool) {
        if activeProviderID == .zalo, let zalo = zaloAdapter {
            for accountStore in zalo.connectedStores { accountStore.setUnreadFilter(enabled) }
        } else {
            session.setUnreadFilter(enabled)
        }
    }
    func switchFolder(_ folder: InboxFolder) {
        if activeProviderID == .zalo, let zalo = zaloAdapter {
            let accounts = zalo.connectedStores
            if folder == .hidden {
                for account in accounts {
                    account.remoteSearchTask?.cancel()
                    account.remoteSearchResults = []
                    account.isSearchingRemote = false
                }
                let current = zalo.store
                Task {
                    await current.unlockHiddenThreads()
                    guard current.hiddenThreadsUnlocked, activeProviderID == .zalo,
                          zaloAdapter?.store === current else { return }
                    for account in accounts {
                        if account !== current {
                            account.hiddenThreadsUnlocked = true
                            await account.refreshInbox()
                        }
                        account.switchFolder(.hidden)
                    }
                }
            } else {
                for account in accounts {
                    account.lockHiddenThreads()
                    account.switchFolder(folder)
                }
            }
            return
        }
        session.switchFolder(folder)
    }

    func lockZaloHiddenThreads() {
        guard let zalo = zaloAdapter else { return }
        for account in zalo.connectedStores { account.lockHiddenThreads() }
    }
}
