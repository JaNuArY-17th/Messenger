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
    var unifiedUnreadOnly = false {
        didSet {
            if unifiedUnreadOnly {
                for provider in providers.values where provider.accountID != nil {
                    provider.session.loadUnreadConversations()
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

    private static let unifiedPinsKey = "unified.inbox.pins"
    private static let providerOrderKey = "workspace.provider.order"
    @ObservationIgnored private let userDefaults: UserDefaults
    private(set) var unifiedPinnedStorageKeys: [String]
    private(set) var providerOrder: [MessagingProviderID]

    init(providers suppliedProviders: [any MessagingProvider]? = nil, userDefaults: UserDefaults = .standard) {
        let settings = SettingsService()
        let providers = suppliedProviders ?? [MessengerAdapter(store: MessengerStore(settingsService: settings)), InstagramAdapter(), ZaloAdapter()]
        self.settingsService = settings
        self.userDefaults = userDefaults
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
    var zaloSession: ZaloStore? { (providers[.zalo] as? ZaloAdapter)?.store }
    var availableProviders: [MessagingProviderID] {
        providerOrder.filter { providers[$0] != nil }
    }
    func accountID(for provider: MessagingProviderID) -> MessagingAccountID? {
        providers[provider]?.accountID
    }
    var connectedProviders: [MessagingProviderID] {
        providerOrder.filter { providers[$0]?.accountID != nil }
    }

    func moveConnectedProvider(_ provider: MessagingProviderID, to targetConnectedIndex: Int) {
        let currentConnected = connectedProviders
        guard let fromIndex = currentConnected.firstIndex(of: provider),
              currentConnected.indices.contains(targetConnectedIndex),
              fromIndex != targetConnectedIndex else { return }

        var reorderedConnected = currentConnected
        let moved = reorderedConnected.remove(at: fromIndex)
        reorderedConnected.insert(moved, at: targetConnectedIndex)

        let disconnected = providerOrder.filter { providers[$0]?.accountID == nil }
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
        providers.values.reduce(0) { $0 + ($1.accountID == nil ? 0 : $1.session.unreadTotalCount) }
    }
    var allInboxUnreadBadgeCount: Int {
        connectedProviders.reduce(0) { total, provider in
            guard let session = providers[provider]?.session else { return total }
            return total + (session.unreadBadgeCount ?? session.unreadTotalCount)
        }
    }
    func unreadBadgeCount(for provider: MessagingProviderID) -> Int? {
        guard let adapter = providers[provider], adapter.accountID != nil else { return nil }
        return adapter.session.unreadBadgeCount
    }
    var allInboxTitle: String { l10n.text("Tất cả hộp thư", "All inbox") }
    var activeProviderTitle: String { activeProviderID.title }
    var capabilities: MessagingCapabilities { activeProvider.capabilities }
    func capabilities(for id: MessagingProviderID) -> MessagingCapabilities { providers[id]?.capabilities ?? [] }
    func stopProviders() { for provider in providers.values { provider.stop() } }
    func conversationURL(for href: String) -> URL? { activeProvider.conversationURL(for: href) }
    func profileURL(for href: String) -> URL? { activeProvider.profileURL(for: href) }
    func gifPreviewURL(_ item: RemoteGIF) -> String? { activeProvider.gifPreviewURL(item) }
    func mediaURL(attachmentID: String) -> String? { activeProvider.mediaURL(attachmentID: attachmentID) }

    func openNewChat(for providerID: MessagingProviderID) {
        guard providers[providerID]?.accountID != nil else { return }
        activeProviderID = providerID
        session.openNewChat()
    }
    func perform(_ action: SidebarAction, on item: WorkspaceConversation) {
        guard let provider = providers[item.id.account.provider], provider.accountID == item.id.account else { return }
        if provider.session.selectedFolder != .chats {
            provider.session.switchFolder(.chats)
        }
        provider.session.performSidebarAction(action, threadID: item.id.value)
    }

    func isKnownDirectThread(_ item: WorkspaceConversation) -> Bool {
        guard let provider = providers[item.id.account.provider], provider.accountID == item.id.account else { return false }
        return provider.session.isKnownDirectThread(item.id.value)
    }

    func isThreadBlockedLocally(_ item: WorkspaceConversation) -> Bool {
        guard let provider = providers[item.id.account.provider], provider.accountID == item.id.account else { return false }
        return provider.session.isThreadBlockedLocally(item.id.value)
    }

    func isPinned(_ item: WorkspaceConversation) -> Bool {
        guard let provider = providers[item.id.account.provider], provider.accountID == item.id.account else { return false }
        return unifiedPinnedStorageKeys.contains(item.id.storageKey)
    }

    func setPinned(_ pinned: Bool, on item: WorkspaceConversation) {
        guard let provider = providers[item.id.account.provider], provider.accountID == item.id.account else { return }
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

    var selectedConversationID: WorkspaceConversationID? {
        guard let account = activeProvider.accountID, let id = session.selectedThreadID else { return nil }
        return WorkspaceConversationID(account: account, value: id)
    }
    var allConversations: [WorkspaceConversation] {
        let conversations = connectedProviders.flatMap { id -> [WorkspaceConversation] in
            guard let provider = providers[id], let account = provider.accountID else { return [] }
            return provider.inboxConversations.map {
                WorkspaceConversation(id: WorkspaceConversationID(account: account, value: $0.id), conversation: $0)
            }
        }
        return WorkspaceInbox.sorted(conversations)
    }
    var unifiedConversations: [WorkspaceConversation] {
        WorkspaceInbox.sorted(allConversations, query: unifiedSearch, unreadOnly: unifiedUnreadOnly, pinnedStorageKeys: unifiedPinnedStorageKeys)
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
            guard providers[id]?.accountID != nil else { return }
            activeProviderID = id
        }
        self.route = route
        if route == .unified {
            for provider in providers.values where provider.accountID != nil {
                if provider.session.showUnreadOnly {
                    provider.session.setUnreadFilter(false)
                }
                if provider.session.selectedFolder != .chats {
                    provider.session.switchFolder(.chats)
                }
            }
        }
    }

    func selectConversation(_ item: WorkspaceConversation) {
        guard let provider = providers[item.id.account.provider],
              provider.accountID == item.id.account else { return }
        activeProviderID = item.id.account.provider
        if case .provider(let id) = route, id != activeProviderID {
            route = .unified
        }
        if provider.session.selectedFolder != .chats {
            provider.session.switchFolder(.chats)
        }
        provider.session.selectThread(item.conversation)
    }

    private func openExternalConversation(provider id: MessagingProviderID, id conversationID: String, accountID: String?) {
        guard let provider = providers[id], let account = provider.accountID,
              accountID == nil || account.value == accountID else { return }
        activeProviderID = id
        route = .unified
        provider.openConversation(id: conversationID)
    }

    var quickSwitchConversations: [WorkspaceConversation] {
        guard case .provider(let id) = route,
              let provider = providers[id], let account = provider.accountID else { return allConversations }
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

    func selectThreadByIndex(_ index: Int) {
        if route == .unified {
            let items = unifiedConversations
            guard items.indices.contains(index) else { return }
            selectConversation(items[index])
        } else {
            let items = session.filteredThreads
            guard items.indices.contains(index) else { return }
            session.selectThread(items[index])
        }
    }

    var unifiedRecoveryState: SessionConnectionState {
        let states = providers.values.compactMap { $0.accountID != nil ? $0.session.recoveryState : nil }
        if states.contains(.expired) { return .expired }
        if states.contains(.failed) { return .failed }
        if states.contains(.offline) { return .offline }
        if states.contains(.reconnecting) { return .reconnecting }
        if states.contains(.syncing) { return .syncing }
        return .online
    }

    func syncConnectedProviders() {
        for provider in providers.values where provider.accountID != nil {
            provider.session.forceSync()
        }
    }

    func signOutExpiredProviders() {
        for provider in providers.values where provider.accountID != nil && provider.session.recoveryState == .expired {
            provider.session.signOut()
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
        if activeProvider.accountID == nil, let first = connectedProviders.first {
            activeProviderID = first
        }
        if case .provider(let id) = route, providers[id]?.accountID == nil {
            route = .unified
        }
    }

    func authenticationView(for id: MessagingProviderID) -> AnyView? {
        providers[id]?.authenticationView()
    }
    func authenticationView() -> AnyView { activeProvider.authenticationView() }
    func restoreView() -> AnyView { activeProvider.restoreView() }
}
