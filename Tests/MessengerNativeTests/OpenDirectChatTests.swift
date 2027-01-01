import XCTest
@testable import MessengerNative

final class OpenDirectChatTests: XCTestCase {
    @MainActor
    func testZaloOpenDirectChatCreatesAndSelectsDraftThread() {
        let store = ZaloStore()
        store.openDirectChat(userID: " 987654321 ", name: "Alice", avatarURL: "https://example.com/a.jpg")
        XCTAssertEqual(store.selectedThreadID, "u-987654321")
        XCTAssertEqual(store.threads.first?.id, "u-987654321")
        XCTAssertEqual(store.threads.first?.title, "Alice")

        store.openDirectChat(userID: "invalid-id", name: "Bad", avatarURL: nil)
        XCTAssertEqual(store.selectedThreadID, "u-987654321")
    }

    @MainActor
    func testTelegramOpenDirectChatCreatesAndSelectsThread() {
        let store = TelegramStore()
        store.openDirectChat(userID: "555123", name: "Bob", avatarURL: nil)
        XCTAssertEqual(store.selectedThreadID, "555123")
        XCTAssertEqual(store.threads.first?.id, "555123")
        XCTAssertEqual(store.threads.first?.title, "Bob")
    }

    @MainActor
    func testWhatsAppOpenDirectChatCreatesAndSelectsThread() {
        let store = WhatsAppStore()
        store.openDirectChat(userID: "84901234567@s.whatsapp.net", name: "Carol", avatarURL: nil)
        XCTAssertEqual(store.selectedThreadID, "84901234567@s.whatsapp.net")
        XCTAssertEqual(store.threads.first?.id, "84901234567@s.whatsapp.net")
        XCTAssertEqual(store.threads.first?.title, "Carol")
    }

    @MainActor
    func testMessengerOpenDirectChatSelectsExistingDirectThread() {
        let store = MessengerStore()
        let direct = Conversation(id: "10001", href: "/t/10001", title: "Dave", snippet: "Hi", timestampText: "")
        store.threads = [direct]
        store.openDirectChat(userID: " 10001 ", name: "Dave", avatarURL: nil)
        XCTAssertEqual(store.selectedThreadID, "10001")
    }

    @MainActor
    func testMessengerSelectRemoteSearchResultOpensOffPageThread() {
        let store = MessengerStore()
        store.threads = []
        let remote = RemoteSearchResult(index: 0, title: "Old Friend", avatarURL: nil, nativeThreadID: "999001")
        store.selectRemoteSearchResult(remote)
        XCTAssertEqual(store.selectedThreadID, "999001")
        XCTAssertNotEqual(store.fileSendErrorMessage, "This search result cannot be opened because it has no native thread identifier.")
    }

    @MainActor
    func testTelegramAndWhatsAppSelectRemoteSearchResultOpenOffPageThread() {
        let tg = TelegramStore()
        tg.selectRemoteSearchResult(RemoteSearchResult(index: 0, title: "TG Offpage", nativeThreadID: "tg-42"))
        XCTAssertEqual(tg.selectedThreadID, "tg-42")

        let wa = WhatsAppStore()
        wa.selectRemoteSearchResult(RemoteSearchResult(index: 0, title: "WA Offpage", nativeThreadID: "84901234567@s.whatsapp.net"))
        XCTAssertEqual(wa.selectedThreadID, "84901234567@s.whatsapp.net")
    }

    @MainActor
    func testWorkspaceStoreIgnoresEmptyUserID() {
        let store = WorkspaceStore()
        let group = Conversation(id: "g-1", href: "/t/g-1", title: "Group", snippet: "", timestampText: "")
        store.session.selectThread(group)
        store.openDirectChat(userID: "   ", name: "Nobody", avatarURL: nil)
        XCTAssertEqual(store.selectedThreadID, "g-1")
    }
}
