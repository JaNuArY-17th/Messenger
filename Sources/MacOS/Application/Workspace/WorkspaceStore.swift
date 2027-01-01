import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class WorkspaceStore {
    let settingsService: SettingsService
    private let providers: [MessagingProviderID: any MessagingProvider]
    private(set) var activeProviderID: MessagingProviderID {
        didSet {
            guard activeProviderID != oldValue else { return }
            providerMovingForward = (providerOrder.firstIndex(of: activeProviderID) ?? 0) > (providerOrder.firstIndex(of: oldValue) ?? 0)
        }
    }
    private(set) var providerMovingForward = true
    private(set) var headerMovingForward = true
    private(set) var route: WorkspaceRoute = .unified {
        didSet {
            if route != oldValue {
                headerMovingForward = route.navigationIndex(in: providerOrder) > oldValue.navigationIndex(in: providerOrder)
            }
        }
    }
    @ObservationIgnored private var inboxScrollOffsets: [WorkspaceRoute: CGFloat] = [:]
    func rememberInboxScroll(_ offset: CGFloat, for route: WorkspaceRoute) {
        inboxScrollOffsets[route] = max(0, offset)
    }
    func inboxScrollOffset(for route: WorkspaceRoute) -> CGFloat? { inboxScrollOffsets[route] }

    var showQuickSwitcher = false
    var threadInfoSearchRequestID: UUID?
    var zaloSearchHighlightThreadID: String?
    var zaloSearchHighlightQuery = ""
    var unifiedSearch = ""
    var externalConversationError: String?
    var unifiedZaloAccountIDs: Set<String> = [] {
        didSet {
            userDefaults.set(Array(unifiedZaloAccountIDs).sorted(), forKey: Self.unifiedZaloAccountFilterKey)
            if route == .unified { closeZaloConversationHiddenByFilter(unifiedZaloAccountIDs) }
        }
    }
    var zaloInboxAccountIDs: Set<String> = [] {
        didSet {
            userDefaults.set(Array(zaloInboxAccountIDs).sorted(), forKey: Self.zaloInboxAccountFilterKey)
            if route == .provider(.zalo) { closeZaloConversationHiddenByFilter(zaloInboxAccountIDs) }
        }
    }
    var unifiedZaloAccountFilter: String? {
        get { unifiedZaloAccountIDs.count == 1 ? unifiedZaloAccountIDs.first : nil }
        set { unifiedZaloAccountIDs = Set(newValue.map { [$0] } ?? []) }
    }
    var zaloInboxAccountFilter: String? {
        get { zaloInboxAccountIDs.count == 1 ? zaloInboxAccountIDs.first : nil }
        set { zaloInboxAccountIDs = Set(newValue.map { [$0] } ?? []) }
    }
    var unifiedUnreadOnly = false {
        didSet {
            if unifiedUnreadOnly {
                for provider in providers.values where provider.accountID != nil {
                    if provider.id == .zalo, let zalo = provider as? ZaloAdapter {
                        for accountStore in zalo.connectedStores { accountStore.loadUnreadConversations() }
                    } else {
                        provider.session.loadUnreadConversations()
                    }
                }
            }
        }
    }

    func openInThreadSearch() {
        showThreadInfo = true
        threadInfoSearchRequestID = UUID()
    }

    func savedDraftText(for provider: MessagingProviderID, threadID: String) -> String? {
        providers[provider]?.session.savedDraftText(for: threadID)
    }

    func savedDraftText(for item: WorkspaceConversation) -> String? {
        session(for: item.id.account)?.savedDraftText(for: item.id.value)
    }

    func hasUncertainSend(for item: WorkspaceConversation) -> Bool {
        session(for: item.id.account)?.hasUncertainSend(threadID: item.id.value) ?? false
    }

    private static let unifiedPinsKey = "unified.inbox.pins"
    private static let unifiedZaloAccountFilterKey = "unified.inbox.zaloAccount"
    private static let zaloInboxAccountFilterKey = "zalo.inbox.accountFilter"
    private static let providerOrderKey = "workspace.provider.order"
    @ObservationIgnored private let userDefaults: UserDefaults
    private(set) var unifiedPinnedStorageKeys: [String]
    private(set) var providerOrder: [MessagingProviderID]

    init(providers suppliedProviders: [any MessagingProvider]? = nil, userDefaults: UserDefaults = .standard) {
        let settings = SettingsService()
        let providers = suppliedProviders ?? [MessengerAdapter(store: MessengerStore(settingsService: settings)), InstagramAdapter(), ZaloAdapter(), TelegramAdapter(), WhatsAppAdapter()]
        self.settingsService = settings
        self.userDefaults = userDefaults
        self.unifiedZaloAccountIDs = Set(userDefaults.stringArray(forKey: Self.unifiedZaloAccountFilterKey)
            ?? userDefaults.string(forKey: Self.unifiedZaloAccountFilterKey).map { [$0] } ?? [])
        self.zaloInboxAccountIDs = Set(userDefaults.stringArray(forKey: Self.zaloInboxAccountFilterKey)
            ?? userDefaults.string(forKey: Self.zaloInboxAccountFilterKey).map { [$0] } ?? [])
        self.unifiedPinnedStorageKeys = userDefaults.stringArray(forKey: Self.unifiedPinsKey) ?? []
        self.providerOrder = Self.normalizedProviderOrder(from: userDefaults.stringArray(forKey: Self.providerOrderKey))
        precondition(!providers.isEmpty)
        precondition(Set(providers.map(\.id)).count == providers.count)
        self.providers = Dictionary(uniqueKeysWithValues: providers.map { ($0.id, $0) })
        self.activeProviderID = providers[0].id
        NotificationManager.shared.onOpenProviderThread = { [weak self] provider, conversationID, accountID in
            self?.openExternalConversation(provider: provider, id: conversationID, accountID: accountID)
        }
        for provider in providers {
            let id = provider.id
            provider.setOpenConversationHandler { [weak self] conversationID, accountID in
                self?.openExternalConversation(provider: id, id: conversationID, accountID: accountID)
            }
        }
    }

    private var activeProvider: any MessagingProvider { providers[activeProviderID]! }
    var session: any MessagingSession { activeProvider.session }
    var messengerSession: MessengerStore? { providers[.messenger]?.session as? MessengerStore }
    var zaloSession: ZaloStore? { (providers[.zalo] as? ZaloAdapter)?.store }
    var zaloAdapter: ZaloAdapter? { providers[.zalo] as? ZaloAdapter }
    var availableProviders: [MessagingProviderID] {
        providerOrder.filter { providers[$0] != nil }
    }
    func accountID(for provider: MessagingProviderID) -> MessagingAccountID? {
        providers[provider]?.accountID
    }
    var connectedProviders: [MessagingProviderID] {
        providerOrder.filter { id in
            if id == .zalo, let zalo = providers[.zalo] as? ZaloAdapter {
                return zalo.connectedStores.contains { !$0.needsPostLoginImportPrompt }
            }
            return providers[id]?.accountID != nil
        }
    }

    func moveConnectedProvider(_ provider: MessagingProviderID, to targetConnectedIndex: Int) {
        let currentConnected = connectedProviders
        guard let fromIndex = currentConnected.firstIndex(of: provider),
              currentConnected.indices.contains(targetConnectedIndex),
              fromIndex != targetConnectedIndex else { return }

        var reorderedConnected = currentConnected
        let moved = reorderedConnected.remove(at: fromIndex)
        reorderedConnected.insert(moved, at: targetConnectedIndex)

        let connectedSet = Set(reorderedConnected)
        let disconnected = providerOrder.filter { !connectedSet.contains($0) }
        providerOrder = reorderedConnected + disconnected
        userDefaults.set(providerOrder.map(\.rawValue), forKey: Self.providerOrderKey)
    }

    private static func normalizedProviderOrder(from savedRawValues: [String]?) -> [MessagingProviderID] {
        var seen = Set<MessagingProviderID>()
        var result: [MessagingProviderID] = []
        for raw in savedRawValues ?? [] {
            if let id = MessagingProviderID(rawValue: raw), seen.insert(id).inserted {
                result.append(id)
            }
        }
        for id in MessagingProviderID.allCases where seen.insert(id).inserted {
            result.append(id)
        }
        return result
    }
    var hasConnectedAccount: Bool { !connectedProviders.isEmpty }
    var totalUnreadCount: Int {
        providers.values.reduce(0) { total, provider in
            if let zalo = provider as? ZaloAdapter {
                return total + zalo.connectedStores.reduce(0) { $0 + $1.unreadTotalCount }
            }
            return total + (provider.accountID == nil ? 0 : provider.session.unreadTotalCount)
        }
    }
    var allInboxUnreadBadgeCount: Int {
        connectedProviders.reduce(0) { total, provider in
            if provider == .zalo, let zalo = providers[.zalo] as? ZaloAdapter {
                return total + zalo.connectedStores.reduce(0) { $0 + ($1.unreadBadgeCount ?? $1.unreadTotalCount) }
            }
            guard let session = providers[provider]?.session else { return total }
            return total + (session.unreadBadgeCount ?? session.unreadTotalCount)
        }
    }
    func unreadBadgeCount(for provider: MessagingProviderID) -> Int? {
        guard let adapter = providers[provider] else { return nil }
        if provider == .zalo, let zalo = adapter as? ZaloAdapter {
            guard !zalo.connectedStores.isEmpty else { return nil }
            return zalo.connectedStores.reduce(0) { $0 + ($1.unreadBadgeCount ?? $1.unreadTotalCount) }
        }
        guard adapter.accountID != nil else { return nil }
        return adapter.session.unreadBadgeCount
    }
    var allInboxTitle: String { l10n.common.allInbox }
    var activeProviderTitle: String { activeProviderID.title }
    var capabilities: MessagingCapabilities { activeProvider.capabilities }
    func capabilities(for id: MessagingProviderID) -> MessagingCapabilities { providers[id]?.capabilities ?? [] }
    func stopProviders() { for provider in providers.values { provider.stop() } }
    func conversationURL(for href: String) -> URL? { activeProvider.conversationURL(for: href) }
    func profileURL(for href: String) -> URL? { activeProvider.profileURL(for: href) }
    func gifPreviewURL(_ item: RemoteGIF) -> String? { activeProvider.gifPreviewURL(item) }
    func mediaURL(attachmentID: String) -> String? { activeProvider.mediaURL(attachmentID: attachmentID) }

    func openNewChat(for providerID: MessagingProviderID) {
        guard connectedProviders.contains(providerID) else { return }
        activeProviderID = providerID
        if providerID == .zalo { prepareZaloAccountForNewChat() }
        session.openNewChat()
    }
    func prepareZaloAccountForNewChat() {
        guard let zalo = zaloAdapter else { return }
        let filter = route == .unified ? unifiedZaloAccountIDs : zaloInboxAccountIDs
        if let current = zalo.store.account, filter.contains(current) { return }
        if let first = filter.sorted().first(where: { id in zalo.connectedStores.contains { $0.account == id } }),
           zalo.selectAccount(first) { return }
        zalo.selectConnectedAccountIfNeeded()
    }
    func selectNewChatZaloAccount(_ account: String) {
        guard activeProviderID == .zalo, let zalo = zaloAdapter,
              zalo.store.account != account, zalo.connectedStores.contains(where: { $0.account == account }) else { return }
        session.closeNewChat()
        guard zalo.selectAccount(account) else { return }
        session.openNewChat()
    }
    func perform(_ action: SidebarAction, on item: WorkspaceConversation) {
        guard let provider = provider(for: item.id.account) else { return }
        let isHiddenZaloThread = item.id.account.provider == .zalo &&
            (provider.session as? ZaloStore).map { account in
                account.hiddenThreadsUnlocked && account.hiddenZaloThreads.contains { $0.id == item.id.value }
            } == true
        if provider.session.selectedFolder != .chats && !isHiddenZaloThread {
            provider.session.switchFolder(.chats)
        }
        provider.session.performSidebarAction(action, threadID: item.id.value)
    }

    func isKnownDirectThread(_ item: WorkspaceConversation) -> Bool {
        guard let session = session(for: item.id.account) else { return false }
        return session.isKnownDirectThread(item.id.value)
    }

    func isThreadBlockedLocally(_ item: WorkspaceConversation) -> Bool {
        guard let session = session(for: item.id.account) else { return false }
        return session.isThreadBlockedLocally(item.id.value)
    }

    func isPinned(_ item: WorkspaceConversation) -> Bool {
        return unifiedPinnedStorageKeys.contains(item.id.storageKey)
    }

    func setPinned(_ pinned: Bool, on item: WorkspaceConversation) {
        guard allConversations.contains(where: { $0.id == item.id }) else { return }
        var order = unifiedPinnedStorageKeys
        let key = item.id.storageKey
        if pinned {
            if !order.contains(key) { order.append(key) }
        } else {
            order.removeAll { $0 == key }
        }
        unifiedPinnedStorageKeys = order
        userDefaults.set(order, forKey: Self.unifiedPinsKey)
    }

    private func provider(for account: MessagingAccountID) -> (any MessagingProvider)? {
        guard let provider = providers[account.provider] else { return nil }
        if account.provider == .zalo, let zalo = provider as? ZaloAdapter {
            guard zalo.selectAccount(account.value), zalo.accountID == account else { return nil }
            return zalo
        }
        return provider.accountID == account ? provider : nil
    }

    private func session(for account: MessagingAccountID) -> (any MessagingSession)? {
        guard let provider = providers[account.provider] else { return nil }
        if account.provider == .zalo, let zalo = provider as? ZaloAdapter {
            return zalo.connectedStores.first(where: { $0.account == account.value })
        }
        return provider.accountID == account ? provider.session : nil
    }

    var selectedConversationID: WorkspaceConversationID? {
        guard let account = activeProvider.accountID, let id = session.selectedThreadID else { return nil }
        return WorkspaceConversationID(account: account, value: id)
    }
    func accountName(for item: WorkspaceConversation) -> String? {
        accountName(for: item.id.account)
    }
    func zaloAccountAvatar(for account: MessagingAccountID) -> ZaloAccountAvatar? {
        guard account.provider == .zalo, let zalo = providers[.zalo] as? ZaloAdapter,
              let accountStore = zalo.connectedStores.first(where: { $0.account == account.value }) else { return nil }
        let slot = accountStore.accountSlots.first { $0.accountID == account.value }
        let profileURL = accountStore.profile?.avatarURL.flatMap { $0.isEmpty ? nil : $0 }
        return ZaloAccountAvatar(account: account, name: accountStore.profile?.name ?? slot?.name ?? "Zalo",
                                 url: profileURL ?? slot?.avatarURL)
    }
    func accountName(for account: MessagingAccountID) -> String? {
        guard account.provider == .zalo, let zalo = providers[.zalo] as? ZaloAdapter,
              let accountStore = zalo.connectedStores.first(where: { $0.account == account.value }) else { return nil }
        return accountStore.profile?.name ?? accountStore.accountSlots.first(where: { $0.accountID == account.value })?.name
    }
    var selectedAccountName: String? {
        guard activeProviderID == .zalo, let account = activeProvider.accountID else { return nil }
        return accountName(for: account)
    }
    private func closeZaloConversationHiddenByFilter(_ filter: Set<String>) {
        guard activeProviderID == .zalo, let store = zaloAdapter?.store,
              let account = store.account, !filter.isEmpty, !filter.contains(account),
              let thread = store.selectedThreadID else { return }
        store.drafts[thread] = store.currentDraft
        store.selectedThreadID = nil
        store.currentDraft = ""
        store.replyingToMessage = nil
        store.showThreadInfo = false
    }
    var allConversations: [WorkspaceConversation] {
        let conversations = connectedProviders.flatMap { id -> [WorkspaceConversation] in
            if id == .zalo, let zalo = providers[.zalo] as? ZaloAdapter {
                return zalo.connectedStores.flatMap { accountStore -> [WorkspaceConversation] in
                    guard let value = accountStore.account else { return [] }
                    let account = MessagingAccountID(provider: .zalo, value: value)
                    let hiddenIDs = Set(accountStore.hiddenZaloThreads.map(\.id))
                    return accountStore.threads.filter { !hiddenIDs.contains($0.id) }.map {
                        WorkspaceConversation(id: WorkspaceConversationID(account: account, value: $0.id), conversation: $0)
                    }
                }
            }
            guard let provider = providers[id], let account = provider.accountID else { return [] }
            return provider.inboxConversations.map {
                WorkspaceConversation(id: WorkspaceConversationID(account: account, value: $0.id), conversation: $0)
            }
        }
        return WorkspaceInbox.sorted(conversations)
    }
    var unifiedConversations: [WorkspaceConversation] {
        let categorySource = zaloSession
        let categoryIDs = categorySource?.selectedZaloCategoryIDs ?? []
        let strangersOnly = categorySource?.strangerFilterEnabled ?? false
        let accounts = zaloAdapter?.connectedStores ?? []
        let conversations = allConversations.filter { item in
            guard item.id.account.provider == .zalo, !categoryIDs.isEmpty || strangersOnly else { return true }
            guard let account = accounts.first(where: { $0.account == item.id.account.value }) else { return false }
            return account.matchesCategoryFilter(threadID: item.id.value, categoryIDs: categoryIDs, strangersOnly: strangersOnly)
        }
        return WorkspaceInbox.sorted(conversations, query: unifiedSearch, unreadOnly: unifiedUnreadOnly,
                              pinnedStorageKeys: unifiedPinnedStorageKeys, zaloAccountIDs: unifiedZaloAccountIDs)
    }
    var zaloInboxConversations: [WorkspaceConversation] {
        let zalo = providers[.zalo] as? ZaloAdapter
        let conversations = (zalo?.connectedStores ?? []).flatMap { accountStore -> [WorkspaceConversation] in
            guard let value = accountStore.account else { return [] }
            let account = MessagingAccountID(provider: .zalo, value: value)
            return accountStore.filteredThreads.map {
                WorkspaceConversation(id: WorkspaceConversationID(account: account, value: $0.id), conversation: $0)
            }
        }
        return WorkspaceInbox.sorted(conversations, zaloAccountIDs: zaloInboxAccountIDs)
    }

    func startSession() async {
        let tasks = MessagingProviderID.allCases.compactMap { id -> Task<Void, Never>? in
            guard let provider = providers[id] else { return nil }
            return Task { @MainActor in await provider.start() }
        }
        for task in tasks { await task.value }
        if activeProvider.accountID == nil, let first = connectedProviders.first {
            activeProviderID = first
        }
    }

    func navigate(to route: WorkspaceRoute) {
        if case .provider(let id) = route {
            guard connectedProviders.contains(id) else { return }
            activeProviderID = id
        }
        self.route = route
        if route == .unified {
            for provider in providers.values where connectedProviders.contains(provider.id) {
                if provider.id == .zalo, let zalo = provider as? ZaloAdapter {
                    for accountStore in zalo.connectedStores {
                        if accountStore.showUnreadOnly { accountStore.setUnreadFilter(false) }
                        if accountStore.selectedFolder != .chats { accountStore.switchFolder(.chats) }
                    }
                } else {
                    if provider.session.showUnreadOnly { provider.session.setUnreadFilter(false) }
                    if provider.session.selectedFolder != .chats { provider.session.switchFolder(.chats) }
                }
            }
        }
    }

    func selectConversation(_ item: WorkspaceConversation) {
        guard let provider = providers[item.id.account.provider] else { return }
        if item.id.account.provider == .zalo, let zalo = provider as? ZaloAdapter {
            guard zalo.selectAccount(item.id.account.value), zalo.accountID == item.id.account else { return }
        } else if provider.accountID != item.id.account { return }
        activeProviderID = item.id.account.provider
        if case .provider(let id) = route, id != activeProviderID {
            route = .unified
        }
        let isHiddenZaloThread = item.id.account.provider == .zalo &&
            (provider.session as? ZaloStore).map { account in
                account.hiddenThreadsUnlocked && account.hiddenZaloThreads.contains { $0.id == item.id.value }
            } == true
        if provider.session.selectedFolder != .chats && !isHiddenZaloThread {
            provider.session.switchFolder(.chats)
        }
        provider.session.selectThread(item.conversation)
    }

    private func openExternalConversation(provider id: MessagingProviderID, id conversationID: String, accountID: String?) {
        guard let provider = providers[id] else { return }
        externalConversationError = nil
        if id == .zalo {
            guard let zalo = provider as? ZaloAdapter,
                  let accountID = accountID ?? (zalo.connectedStores.count == 1 ? zalo.connectedStores.first?.account : nil),
                  zalo.selectAccount(accountID), zalo.accountID?.value == accountID else {
                externalConversationError = l10n.auth.zaloReloginToOpen
                return
            }
            if !unifiedZaloAccountIDs.isEmpty, !unifiedZaloAccountIDs.contains(accountID) { unifiedZaloAccountIDs = [] }
            if let thread = zalo.store.threads.first(where: { $0.id == conversationID }) {
                if unifiedUnreadOnly && !thread.isUnread { unifiedUnreadOnly = false }
                if !unifiedSearch.isEmpty && WorkspaceInbox.sorted([
                    WorkspaceConversation(id: WorkspaceConversationID(account: MessagingAccountID(provider: .zalo, value: accountID), value: conversationID), conversation: thread)
                ], query: unifiedSearch).isEmpty { unifiedSearch = "" }
            }
        } else if let account = provider.accountID, accountID != nil && account.value != accountID { return }
        guard provider.accountID != nil else { return }
        activeProviderID = id
        route = .unified
        provider.openConversation(id: conversationID)
    }

    var quickSwitchConversations: [WorkspaceConversation] {
        guard case .provider(let id) = route,
              let provider = providers[id] else { return allConversations }
        if id == .zalo { return allConversations.filter { $0.id.account.provider == .zalo } }
        guard let account = provider.accountID else { return allConversations }
        return provider.session.threads.map {
            WorkspaceConversation(id: WorkspaceConversationID(account: account, value: $0.id), conversation: $0)
        }
    }

    func selectQuickSwitchConversation(_ item: WorkspaceConversation) {
        if case .provider(let id) = route, id == item.id.account.provider,
           let provider = providers[id], provider.accountID == item.id.account {
            activeProviderID = id
            provider.session.selectThread(item.conversation)
        } else {
            selectConversation(item)
        }
    }

    func quickSwitchRemoteSearch(_ query: String) async -> [QuickSwitchRemoteItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        let targetProviders: [MessagingProviderID]
        if case .provider(let id) = route {
            targetProviders = [id]
        } else {
            targetProviders = connectedProviders
        }

        var collected: [QuickSwitchRemoteItem] = []
        var seen: Set<String> = []
        for providerID in targetProviders {
            if Task.isCancelled { return [] }
            if providerID == .zalo, let zalo = zaloAdapter {
                for accountStore in zalo.connectedStores {
                    if Task.isCancelled { return [] }
                    let account = accountStore.account.map { MessagingAccountID(provider: .zalo, value: $0) }
                    let rows = await accountStore.quickSwitchSearch(trimmed)
                    for row in rows {
                        let item = QuickSwitchRemoteItem(provider: .zalo, account: account, result: row)
                        if seen.insert(item.id).inserted { collected.append(item) }
                    }
                }
            } else if let provider = providers[providerID], provider.accountID != nil {
                let account = provider.accountID
                let rows = await provider.session.quickSwitchSearch(trimmed)
                for row in rows {
                    let item = QuickSwitchRemoteItem(provider: providerID, account: account, result: row)
                    if seen.insert(item.id).inserted { collected.append(item) }
                }
            }
        }
        return collected
    }

    func selectQuickSwitchRemoteItem(_ item: QuickSwitchRemoteItem) {
        if route != .unified {
            route = .provider(item.provider)
        }
        activeProviderID = item.provider
        if item.provider == .zalo, let zalo = zaloAdapter {
            if let accValue = item.account?.value,
               let accountStore = zalo.connectedStores.first(where: { $0.account == accValue }) {
                zalo.selectAccount(accValue)
                accountStore.selectRemoteSearchResult(item.result)
                return
            }
            zalo.store.selectRemoteSearchResult(item.result)
            return
        }
        guard let provider = providers[item.provider] else { return }
        if item.result.nativeThreadID == nil, let userID = item.result.nativeUserID, !userID.isEmpty {
            provider.session.openDirectChat(userID: userID, name: item.result.title, avatarURL: item.result.avatarURL)
        } else {
            provider.session.selectRemoteSearchResult(item.result)
        }
    }

    func selectThreadByIndex(_ index: Int) {
        if route == .unified || route == .provider(.zalo) {
            let items = route == .unified ? unifiedConversations : zaloInboxConversations
            guard items.indices.contains(index) else { return }
            selectConversation(items[index])
        } else {
            let items = session.filteredThreads
            guard items.indices.contains(index) else { return }
            session.selectThread(items[index])
        }
    }

    var unifiedRecoveryState: SessionConnectionState {
        let states = providers.values.flatMap { provider -> [SessionConnectionState] in
            if provider.id == .zalo, let zalo = provider as? ZaloAdapter {
                return zalo.connectedStores.map(\.recoveryState)
            }
            return provider.accountID != nil ? [provider.session.recoveryState] : []
        }
        if states.contains(.expired) { return .expired }
        if states.contains(.failed) { return .failed }
        if states.contains(.offline) { return .offline }
        if states.contains(.reconnecting) { return .reconnecting }
        if states.contains(.syncing) { return .syncing }
        return .online
    }

    func syncConnectedProviders() {
        for provider in providers.values where connectedProviders.contains(provider.id) {
            if provider.id == .zalo, let zalo = provider as? ZaloAdapter {
                for accountStore in zalo.connectedStores { accountStore.forceSync() }
            } else {
                provider.session.forceSync()
            }
        }
    }

    func signOutExpiredProviders() {
        for provider in providers.values where connectedProviders.contains(provider.id) {
            if provider.id == .zalo, let zalo = provider as? ZaloAdapter {
                for accountStore in zalo.connectedStores where accountStore.recoveryState == .expired {
                    accountStore.signOut()
                }
                zalo.selectConnectedAccountIfNeeded()
            } else if provider.session.recoveryState == .expired {
                provider.session.promptReauthentication()
            }
        }
    }

    func loadMoreUnified() {
        for provider in providers.values where provider.accountID != nil && provider.session.hasMoreThreads && !provider.session.isLoadingMoreThreads {
            provider.session.loadMoreNativeThreads()
        }
    }

    var hasMoreUnified: Bool {
        providers.values.contains { $0.accountID != nil && $0.session.hasMoreThreads }
    }

    func providerSettingsView(for id: MessagingProviderID) -> AnyView? {
        providers[id]?.settingsView { [weak self] in
            guard let self, self.providers[id]?.accountID != nil else { return }
            self.activeProviderID = id
            self.session.openRestoreMessagesSheet()
        }
    }

    func reconcileConnectedProviders() {
        zaloAdapter?.selectConnectedAccountIfNeeded()
        if !connectedProviders.contains(activeProviderID), let first = connectedProviders.first {
            activeProviderID = first
        }
        if case .provider(let id) = route, !connectedProviders.contains(id) {
            route = .unified
        }
    }

    func authenticationView(for id: MessagingProviderID) -> AnyView? {
        providers[id]?.authenticationView()
    }
    func authenticationView() -> AnyView { activeProvider.authenticationView() }
    func restoreView() -> AnyView { activeProvider.restoreView() }
}
