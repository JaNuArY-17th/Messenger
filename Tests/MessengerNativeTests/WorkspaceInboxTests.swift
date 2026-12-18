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
