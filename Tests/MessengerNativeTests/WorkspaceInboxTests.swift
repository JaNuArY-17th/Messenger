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
