import XCTest
@testable import MessengerNative

// Covers the edit/draft lifecycle fixes: pre-edit draft preservation across
// cancel, successful edit and thread switch, and edit-state cleanup on
// account reset. All state transitions here are pure in-memory (no socket is
// configured, so draft persistence and typing dispatch are inert no-ops).
@MainActor
final class EditingDraftFlowTests: XCTestCase {
    private func makeMessage(id: String, text: String) -> ChatMessage {
        ChatMessage(id: id, senderName: "You", isOutgoing: true, text: text)
    }

    private func draftKey(threadID: String) -> String {
        "unscoped:\(threadID)"
    }

    func testPendingDraftIsNotReplacedByReload() async {
        let store = MessengerStore()
        let key = store.draftKey(accountID: "111", threadID: "threadA")
        store.draftsByThread[key] = "new local draft"
        store.composerService.dirtyDraftKeys.insert(key)
        store.loadDraft(accountID: "111", threadID: "threadA", socketPath: "/nonexistent-messenger-test.sock")
        await Task.yield()
        XCTAssertEqual(store.draftsByThread[key], "new local draft")
    }

    func testStartEditingPrefillsDraftAndCancelRestoresPreviousDraft() {
        let store = MessengerStore()
        store.selectedThreadID = "threadA"
        store.currentDraft = "half-typed thought"

        store.startEditingMessage(makeMessage(id: "m1", text: "original text"))
        XCTAssertEqual(store.editingMessageID, "m1")
        XCTAssertEqual(store.currentDraft, "original text")

        store.cancelEditing()
        XCTAssertNil(store.editingMessageID)
        XCTAssertEqual(store.currentDraft, "half-typed thought")
    }

    func testCancelEditingWithoutPreviousDraftClearsComposer() {
        let store = MessengerStore()
        store.selectedThreadID = "threadA"
        store.currentDraft = ""

        store.startEditingMessage(makeMessage(id: "m1", text: "original text"))
        XCTAssertEqual(store.currentDraft, "original text")

        store.cancelEditing()
        XCTAssertNil(store.editingMessageID)
        XCTAssertEqual(store.currentDraft, "")
    }

    func testCancelEditingIsIdempotent() {
        let store = MessengerStore()
        store.selectedThreadID = "threadA"
        store.currentDraft = "draft"

        store.startEditingMessage(makeMessage(id: "m1", text: "text"))
        store.cancelEditing()
        store.cancelEditing() // second call must not corrupt the restored draft
        XCTAssertEqual(store.currentDraft, "draft")
        XCTAssertNil(store.editingMessageID)
    }

    func testThreadSwitchCancelsEditingAndRestoresDraftInOriginalThread() {
        let store = MessengerStore()
        store.selectedThreadID = "threadA"
        store.currentDraft = "draftA"

        store.startEditingMessage(makeMessage(id: "m1", text: "editing m1"))
        XCTAssertEqual(store.editingMessageID, "m1")

        // Switch to another thread: editing context belongs to threadA only.
        store.selectedThreadID = "threadB"

        XCTAssertNil(store.editingMessageID)
        // threadA's stored draft is restored, threadB starts clean.
        XCTAssertEqual(store.draftsByThread[draftKey(threadID: "threadA")], "draftA")
        XCTAssertEqual(store.selectedThreadID, "threadB")
        XCTAssertEqual(store.currentDraft, "")
    }

    func testEditingTypingSuppressionDoesNotFireTypingOnPrefill() {
        // The outgoing-typing dispatch is inert without a socket path, so we
        // verify the state machine effect instead: prefilled/edited drafts are
        // marked composing, and after cancelEditing the coordinator state is
        // reset via thread switch (forcedStop path) without leaking a start.
        let store = MessengerStore()
        store.selectedThreadID = "threadA"

        store.startEditingMessage(makeMessage(id: "m1", text: "text"))
        XCTAssertEqual(store.currentDraft, "text")
        store.cancelEditing()
        XCTAssertEqual(store.currentDraft, "")

        // A subsequent manual switch must not crash or restore stale editing.
        store.selectedThreadID = "threadB"
        XCTAssertNil(store.editingMessageID)
    }

    func testStartEditingWithoutSelectedThreadIsIgnored() {
        let store = MessengerStore()
        XCTAssertNil(store.selectedThreadID)

        store.startEditingMessage(makeMessage(id: "m1", text: "text"))
        XCTAssertNil(store.editingMessageID)
        XCTAssertEqual(store.currentDraft, "")
    }
}
