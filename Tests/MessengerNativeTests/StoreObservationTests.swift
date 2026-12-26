import Observation
import XCTest
@testable import MessengerNative

final class StoreObservationTests: XCTestCase {
    @MainActor
    func testFacadeObservesChangesInComposerService() async {
        let store = MessengerStore()
        let changed = expectation(description: "Draft change is observed through the store")

        withObservationTracking {
            _ = store.draftsByThread
        } onChange: {
            changed.fulfill()
        }

        store.draftsByThread["account:thread"] = "Hello"
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertEqual(store.draftsByThread["account:thread"], "Hello")
    }

    @MainActor
    func testSetMessagesSkipsRedundantGroupingRevisionWhenUnchanged() {
        let store = MessengerStore()
        let messages = [
            Message(id: "m1", senderName: "Alice", senderID: "u1", isOutgoing: false, text: "Hello", timestampText: "10:00", timestampMs: 1000),
            Message(id: "m2", senderName: "You", senderID: "u0", isOutgoing: true, text: "Hi", timestampText: "10:01", timestampMs: 2000)
        ]

        store.setMessages(messages, for: "t1")
        let firstRevision = store.groupingRevisionByThread["t1"]
        let firstGeneration = store.groupingGenerationByThread["t1"]
        XCTAssertNotNil(firstRevision)

        // Setting the exact same messages again must be a no-op so SwiftUI does not flicker.
        store.setMessages(messages, for: "t1")
        XCTAssertEqual(store.groupingRevisionByThread["t1"], firstRevision)
        XCTAssertEqual(store.groupingGenerationByThread["t1"], firstGeneration)

        // Adding a new message still advances grouping revision.
        let updated = messages + [
            Message(id: "m3", senderName: "Alice", senderID: "u1", isOutgoing: false, text: "New", timestampText: "10:02", timestampMs: 3000)
        ]
        store.setMessages(updated, for: "t1")
        XCTAssertNotEqual(store.groupingRevisionByThread["t1"], firstRevision)
    }

    @MainActor
    func testSelectThreadPreservesCachedThemeImmediately() {
        let store = MessengerStore()
        store.nativeBackendSocketPath = "/tmp/nonexistent-test.sock"
        let theme = ConversationTheme(
            themeId: 77,
            name: "Rose",
            wallpaper: "https://cdn.example/bg.jpg",
            outgoing: "#ff0000"
        )
        store.conversationService.themeByThread["g1"] = theme

        let group = Conversation(
            id: "g1",
            href: "/t/g1/",
            title: "Group One",
            snippet: "Hi",
            timestampText: "10:00",
            isUnread: false
        )
        store.selectThread(group)
        XCTAssertEqual(store.activeHeader?.theme, theme)

        // Re-selecting the same thread keeps the theme intact without flashing nil.
        store.selectThread(group)
        XCTAssertEqual(store.activeHeader?.theme, theme)
    }
}
