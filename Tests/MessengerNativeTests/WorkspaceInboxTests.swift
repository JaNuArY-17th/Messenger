import Observation
import SwiftUI
import XCTest
@testable import MessengerNative

final class WorkspaceInboxTests: XCTestCase {
    private func item(_ provider: MessagingProviderID, account: String = "account", id: String = "same",
                      title: String, timestamp: Int64, unread: Bool = false) -> WorkspaceConversation {
        let conversation = Conversation(id: id, href: "/thread", title: title, snippet: "Hello",
                                        timestampText: "", isUnread: unread, lastActivityTimestampMs: timestamp)
        return WorkspaceConversation(
            id: WorkspaceConversationID(account: MessagingAccountID(provider: provider, value: account), value: id),
            conversation: conversation
        )
    }

    func testIDsIncludeProviderAndAccount() {
        let messenger = item(.messenger, title: "A", timestamp: 1)
        let instagram = item(.instagram, title: "A", timestamp: 1)
        let otherAccount = item(.messenger, account: "other", title: "A", timestamp: 1)
        XCTAssertEqual(Set([messenger.id, instagram.id, otherAccount.id]).count, 3)
    }

    func testSortSearchAndUnreadAcrossProviders() {
        let a = item(.messenger, title: "Alice", timestamp: 10, unread: true)
        let b = item(.instagram, title: "Bob", timestamp: 20)
        let c = item(.zalo, title: "Carol", timestamp: 20, unread: true)
        XCTAssertEqual(WorkspaceInbox.sorted([a, c, b]).map(\.id), [b.id, c.id, a.id])
        XCTAssertEqual(WorkspaceInbox.sorted([a, b, c], query: "  ALICE ").map(\.id), [a.id])
        XCTAssertEqual(WorkspaceInbox.sorted([a, b, c], query: "hello", unreadOnly: true).map(\.id), [c.id, a.id])
        XCTAssertTrue(WorkspaceInbox.sorted([a], query: "missing").isEmpty)
    }

    func testZaloAccountFilterLeavesOtherProvidersVisible() {
        let messenger = item(.messenger, account: "m", title: "Messenger", timestamp: 1)
        let instagram = item(.instagram, account: "i", title: "Instagram", timestamp: 2)
        let zaloA = item(.zalo, account: "a", title: "Zalo A", timestamp: 3)
        let zaloB = item(.zalo, account: "b", title: "Zalo B", timestamp: 4)
        let filtered = WorkspaceInbox.sorted([messenger, instagram, zaloA, zaloB], zaloAccountID: "b")
        XCTAssertEqual(Set(filtered.map(\.id)), Set([messenger.id, instagram.id, zaloB.id]))
    }

    func testMultipleZaloAccountsFilterWithoutHidingOtherProviders() {
        let messenger = item(.messenger, title: "Messenger", timestamp: 1)
        let a = item(.zalo, account: "a", title: "A", timestamp: 2)
        let b = item(.zalo, account: "b", title: "B", timestamp: 3)
        let c = item(.zalo, account: "c", title: "C", timestamp: 4)
        let all = [messenger, a, b, c]
        XCTAssertEqual(Set(WorkspaceInbox.sorted(all, zaloAccountIDs: ["a", "c"]).map(\.id)),
                       Set([messenger.id, a.id, c.id]))
        XCTAssertEqual(WorkspaceInbox.sorted(all, zaloAccountIDs: []).count, 4)
    }

    @MainActor
    func testUnifiedInboxAppliesZaloCategorySelection() {
        let suite = "WorkspaceInboxTests.Categories.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let adapter = ZaloAdapter(userDefaults: defaults)
        let zalo = adapter.store
        zalo.account = "a"
        zalo.threads = [
            Conversation(id: "one", href: "", title: "One", snippet: "", timestampText: ""),
            Conversation(id: "two", href: "", title: "Two", snippet: "", timestampText: "")
        ]
        zalo.threadCategories["one"] = [ZaloCategory(id: "work", name: "Work", color: "#1677FF", position: 0)]
        let workspace = WorkspaceStore(providers: [adapter], userDefaults: defaults)
        XCTAssertEqual(workspace.unifiedConversations.count, 2)
        zalo.selectedZaloCategoryIDs = ["work"]
        XCTAssertEqual(workspace.unifiedConversations.map(\.id.value), ["one"])
    }

    @MainActor
    func testZaloInboxFiltersAcrossAccountsAndKeepsConnectedProvider() {
        let suite = "WorkspaceInboxTests.Filters.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let slot = "00000000-0000-0000-0000-000000000002"
        let slots = [ZaloAccountSlot(id: "default", name: "A", accountID: "a"),
                     ZaloAccountSlot(id: slot, name: "B", accountID: "b")]
        defaults.set(try? JSONEncoder().encode(slots), forKey: "zalo.accountSlots.v1")
        let adapter = ZaloAdapter(userDefaults: defaults)
        let a = adapter.storesBySlot["default"]!
        let b = adapter.storesBySlot[slot]!
        b.account = "b"
        b.threads = [Conversation(id: "same", href: "/b", title: "An", snippet: "", timestampText: "", isUnread: true)]
        let workspace = WorkspaceStore(providers: [adapter], userDefaults: defaults)
        XCTAssertEqual(workspace.connectedProviders, [.zalo])
        XCTAssertEqual(workspace.allConversations.count, 1)
        adapter.selectConnectedAccountIfNeeded()
        XCTAssertTrue(adapter.store === b)
        a.account = "a"
        a.threads = [Conversation(id: "same", href: "/a", title: "Binh", snippet: "", timestampText: "", isUnread: false)]
        workspace.searchQuery = "An"
        workspace.setUnreadFilter(true)
        XCTAssertEqual(workspace.zaloInboxConversations.map(\.id.account.value), ["b"])
        workspace.zaloInboxAccountFilter = "a"
        XCTAssertTrue(workspace.zaloInboxConversations.isEmpty)
        XCTAssertEqual(defaults.stringArray(forKey: "zalo.inbox.accountFilter"), ["a"])
    }

    @MainActor
    func testZaloAdapterAggregatesAndSelectsIndependentAccountStores() {
        let suite = "WorkspaceInboxTests.ZaloAdapter.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let slots = [
            ZaloAccountSlot(id: "default", name: "Personal", accountID: "uid-a"),
            ZaloAccountSlot(id: "00000000-0000-0000-0000-000000000002", name: "Work", accountID: "uid-b")
        ]
        defaults.set(try? JSONEncoder().encode(slots), forKey: "zalo.accountSlots.v1")
        defaults.set("default", forKey: "zalo.selectedAccountSlot.v1")
        let adapter = ZaloAdapter(userDefaults: defaults)
        let a = adapter.storesBySlot["default"]!
        let b = adapter.storesBySlot["00000000-0000-0000-0000-000000000002"]!
        a.account = "uid-a"
        b.account = "uid-b"
        let threadA = Conversation(id: "u-same", href: "/a", title: "A", snippet: "A", timestampText: "", isUnread: false)
        let threadB = Conversation(id: "u-same", href: "/b", title: "B", snippet: "B", timestampText: "", isUnread: false)
        a.threads = [threadA]
        b.threads = [threadB]
        a.unreadTotalCount = 2
        b.unreadTotalCount = 3

        let workspace = WorkspaceStore(providers: [adapter], userDefaults: defaults)
        XCTAssertEqual(Set(workspace.allConversations.map(\.id.account.value)), Set(["uid-a", "uid-b"]))
        XCTAssertEqual(workspace.allConversations.count, 2)
        XCTAssertEqual(workspace.totalUnreadCount, 5)
        XCTAssertEqual(workspace.unreadBadgeCount(for: .zalo), 5)
        let itemB = workspace.allConversations.first { $0.id.account.value == "uid-b" }!
        workspace.selectConversation(itemB)
        XCTAssertTrue(adapter.store === b)
        XCTAssertEqual(workspace.selectedConversationID, itemB.id)
        b.currentDraft = "draft B"
        workspace.unifiedZaloAccountFilter = "uid-a"
        XCTAssertNil(b.selectedThreadID)
        XCTAssertEqual(b.drafts["u-same"], "draft B")
        NotificationManager.shared.onOpenProviderThread?(.zalo, "u-same", "uid-missing")
        XCTAssertTrue(adapter.store === b)
        XCTAssertNotNil(workspace.externalConversationError)
        NotificationManager.shared.onOpenProviderThread?(.zalo, "u-same", "uid-b")
        XCTAssertNil(workspace.unifiedZaloAccountFilter)
        XCTAssertNil(workspace.externalConversationError)
        XCTAssertEqual(workspace.selectedConversationID, itemB.id)
        NotificationManager.shared.onOpenProviderThread?(.zalo, "u-same", "uid-a")
        XCTAssertTrue(adapter.store === a)
        XCTAssertEqual(workspace.selectedConversationID?.account.value, "uid-a")
    }

    @MainActor
    func testSelectionRoutesByAccountAndRejectsStaleItems() {
        let a = item(.messenger, title: "A", timestamp: 1)
        let b = item(.instagram, title: "B", timestamp: 2)
        let messenger = TestMessagingProvider(account: a.id.account, conversations: [a.conversation])
        let instagram = TestMessagingProvider(account: b.id.account, conversations: [b.conversation])
        let workspace = WorkspaceStore(providers: [messenger, instagram])
        XCTAssertEqual(workspace.allConversations.map(\.id), [b.id, a.id])
        workspace.selectConversation(b)
        XCTAssertEqual(workspace.activeProviderID, .instagram)
        XCTAssertEqual(workspace.selectedConversationID, b.id)
        workspace.selectConversation(a)
        XCTAssertEqual(workspace.selectedConversationID, a.id)
        instagram.accountID = MessagingAccountID(provider: .instagram, value: "new")
        workspace.selectConversation(b)
        XCTAssertEqual(workspace.selectedConversationID, a.id)
    }

    @MainActor
    func testAllInboxBadgeAggregatesConnectedProviders() {
        let messenger = TestMessagingProvider(account: .init(provider: .messenger, value: "m"), conversations: [])
        let instagram = TestMessagingProvider(account: .init(provider: .instagram, value: "i"), conversations: [])
        let workspace = WorkspaceStore(providers: [messenger, instagram])
        messenger.store.unreadMessageCount = 7
        messenger.store.unreadTotalCount = 1
        instagram.store.unreadTotalCount = 1
        XCTAssertEqual(workspace.unreadBadgeCount(for: .messenger), 1)
        XCTAssertEqual(workspace.allInboxUnreadBadgeCount, 2)
        instagram.accountID = nil
        XCTAssertEqual(workspace.allInboxUnreadBadgeCount, 1)
        messenger.store.unreadMessageCount = nil
        XCTAssertEqual(workspace.unreadBadgeCount(for: .messenger), 1)
    }

    @MainActor
    func testDockBadgeLabelFormatting() {
        XCTAssertNil(NotificationManager.badgeLabel(for: 0))
        XCTAssertNil(NotificationManager.badgeLabel(for: -3))
        XCTAssertEqual(NotificationManager.badgeLabel(for: 1), "1")
        XCTAssertEqual(NotificationManager.badgeLabel(for: 42), "42")
    }

    @MainActor
    func testProviderNavigationAndUnifiedFiltering() {
        let a = item(.messenger, title: "Alice", timestamp: 1, unread: true)
        let b = item(.zalo, title: "Bob", timestamp: 2)
        let messenger = TestMessagingProvider(account: a.id.account, conversations: [a.conversation])
        let zalo = TestMessagingProvider(account: b.id.account, conversations: [b.conversation])
        let workspace = WorkspaceStore(providers: [messenger, zalo])
        workspace.navigate(to: .provider(.zalo))
        XCTAssertEqual(workspace.activeProviderID, .zalo)
        XCTAssertEqual(workspace.route, .provider(.zalo))
        workspace.unifiedUnreadOnly = true
        XCTAssertEqual(workspace.unifiedConversations.map(\.id), [a.id])
        workspace.navigate(to: .unified)
        XCTAssertEqual(workspace.route, .unified)
        workspace.navigate(to: .provider(.instagram))
        XCTAssertEqual(workspace.route, .unified)
    }

    func testSortedPlacesPinnedStorageKeysFirstInPinOrder() {
        let a = item(.messenger, id: "1", title: "Alice", timestamp: 10)
        let b = item(.instagram, id: "2", title: "Bob", timestamp: 30)
        let c = item(.zalo, id: "3", title: "Carol", timestamp: 20)
        let sorted = WorkspaceInbox.sorted([a, b, c], pinnedStorageKeys: [c.id.storageKey, a.id.storageKey])
        XCTAssertEqual(sorted.map(\.id), [c.id, a.id, b.id])
    }

    @MainActor
    func testAllInboxPinStateIsSeparateFromProviderPinState() {
        let suiteName = "WorkspaceInboxTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let a = item(.messenger, id: "t1", title: "Alice", timestamp: 10)
        let b = item(.instagram, id: "t2", title: "Bob", timestamp: 30)
        let messenger = TestMessagingProvider(account: a.id.account, conversations: [a.conversation])
        let instagram = TestMessagingProvider(account: b.id.account, conversations: [b.conversation])
        let workspace = WorkspaceStore(providers: [messenger, instagram], userDefaults: defaults)

        XCTAssertFalse(workspace.isPinned(a))
        XCTAssertEqual(workspace.unifiedConversations.map(\.id), [b.id, a.id])

        // Pinning in All Inbox does not mutate the provider's pin state, and reorders All Inbox.
        workspace.setPinned(true, on: a)
        XCTAssertTrue(workspace.isPinned(a))
        XCTAssertFalse(messenger.session.pinnedThreadIDs.contains("t1"))
        XCTAssertEqual(workspace.unifiedConversations.map(\.id), [a.id, b.id])

        // Pinning in a provider does not affect All Inbox pin state.
        instagram.session.setThreadsPinned(["t2"], pinned: true)
        XCTAssertFalse(workspace.isPinned(b))

        // Persistence across WorkspaceStore instances using the same UserDefaults.
        let reloaded = WorkspaceStore(providers: [messenger, instagram], userDefaults: defaults)
        XCTAssertTrue(reloaded.isPinned(a))
        XCTAssertFalse(reloaded.isPinned(b))
        XCTAssertEqual(reloaded.unifiedConversations.map(\.id), [a.id, b.id])

        reloaded.setPinned(false, on: a)
        XCTAssertFalse(reloaded.isPinned(a))
        XCTAssertEqual(reloaded.unifiedConversations.map(\.id), [b.id, a.id])
    }

    @MainActor
    func testConnectedProviderReorderingPersistsAndUpdatesNavigationDirection() {
        let suiteName = "WorkspaceInboxTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let messenger = TestMessagingProvider(account: .init(provider: .messenger, value: "m"), conversations: [])
        let instagram = TestMessagingProvider(account: .init(provider: .instagram, value: "i"), conversations: [])
        let zalo = TestMessagingProvider(account: .init(provider: .zalo, value: "z"), conversations: [])

        let workspace = WorkspaceStore(providers: [messenger, instagram, zalo], userDefaults: defaults)
        XCTAssertEqual(workspace.connectedProviders, [.messenger, .instagram, .zalo])

        // Reorder Zalo to the top of connected providers
        workspace.moveConnectedProvider(.zalo, to: 0)
        XCTAssertEqual(workspace.connectedProviders, [.zalo, .messenger, .instagram])

        // Out-of-bounds or no-op moves are ignored
        workspace.moveConnectedProvider(.zalo, to: -1)
        workspace.moveConnectedProvider(.zalo, to: 5)
        workspace.moveConnectedProvider(.zalo, to: 0)
        XCTAssertEqual(workspace.connectedProviders, [.zalo, .messenger, .instagram])

        // Navigation direction follows custom provider order
        workspace.navigate(to: .provider(.zalo))
        workspace.navigate(to: .provider(.messenger))
        XCTAssertTrue(workspace.headerMovingForward)
        XCTAssertTrue(workspace.providerMovingForward)

        workspace.navigate(to: .provider(.zalo))
        XCTAssertFalse(workspace.headerMovingForward)
        XCTAssertFalse(workspace.providerMovingForward)

        // Order persists across WorkspaceStore instances
        let reloaded = WorkspaceStore(providers: [messenger, instagram, zalo], userDefaults: defaults)
        XCTAssertEqual(reloaded.connectedProviders, [.zalo, .messenger, .instagram])
    }

    @MainActor
    func testSavedProviderOrderNormalizesInvalidDuplicatesAndMissingCases() {
        let suiteName = "WorkspaceInboxTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(["zalo", "unknown", "zalo", "instagram"], forKey: "workspace.provider.order")

        let messenger = TestMessagingProvider(account: .init(provider: .messenger, value: "m"), conversations: [])
        let instagram = TestMessagingProvider(account: .init(provider: .instagram, value: "i"), conversations: [])
        let zalo = TestMessagingProvider(account: .init(provider: .zalo, value: "z"), conversations: [])

        let workspace = WorkspaceStore(providers: [messenger, instagram, zalo], userDefaults: defaults)
        XCTAssertEqual(workspace.connectedProviders, [.zalo, .instagram, .messenger])
    }

    @MainActor
    func testMessengerMuteSyncsToUnifiedInbox() {
        let store = MessengerStore()
        let original = Conversation(id: "t1", href: "/t/t1", title: "Dung", snippet: "Hi", timestampText: "1m", isMuted: false)
        let muted = Conversation(id: "t1", href: "/t/t1", title: "Dung", snippet: "Hi", timestampText: "1m", isMuted: true)

        store.selectedFolder = .chats
        store.threads = [original]
        store.inboxService.unifiedInboxAccountID = "acc1"
        store.inboxService.unifiedInboxThreads = [original]

        store.syncUnifiedInboxThread(muted, in: .chats)
        XCTAssertEqual(store.threads.first?.isMuted, true)
        XCTAssertEqual(store.inboxService.unifiedInboxThreads.first?.isMuted, true)

        store.syncUnifiedInboxThread(original, in: .chats)
        XCTAssertEqual(store.threads.first?.isMuted, false)
        XCTAssertEqual(store.inboxService.unifiedInboxThreads.first?.isMuted, false)

        store.removeUnifiedInboxThread(id: "t1", in: .chats)
        XCTAssertTrue(store.threads.isEmpty)
        XCTAssertTrue(store.inboxService.unifiedInboxThreads.isEmpty)
    }
}

@MainActor
private final class TestMessagingProvider: MessagingProvider {
    var accountID: MessagingAccountID?
    var id: MessagingProviderID { accountID!.provider }
    let store = MessengerStore()
    var session: any MessagingSession { store }
    let inboxConversations: [Conversation]

    init(account: MessagingAccountID, conversations: [Conversation]) {
        self.accountID = account
        self.inboxConversations = conversations
    }

    func start() async {}
    func authenticationView() -> AnyView { AnyView(EmptyView()) }
    func restoreView() -> AnyView { AnyView(EmptyView()) }
}
