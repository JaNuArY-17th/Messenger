import XCTest
@testable import MessengerNative

final class ThreadPageMergerTests: XCTestCase {
    func testAppendsOnlyNewIDsAndPreservesPageOrder() {
        let existing = [thread("thread-2", title: "Existing")]
        let page = [
            backendThread("thread-1", title: "First"),
            backendThread("thread-2", title: "Updated duplicate"),
            backendThread("thread-3", title: "Last"),
            backendThread("thread-3", title: "Duplicate within page")
        ]

        let appended = ThreadPageMerger.appending(page, to: existing)

        XCTAssertEqual(appended.map(\.id), ["thread-1", "thread-3"])
        XCTAssertEqual(appended.map(\.title), ["First", "Last"])
    }

    func testEmptyPageDoesNotChangeLoadedThreads() {
        let existing = [thread("thread-1", title: "Existing")]
        XCTAssertEqual(ThreadPageMerger.appending([], to: existing), [])
    }

    func testFirstPageRefreshRetainsLoadedPagesAndFindsNewUnreadNotifications() {
        let existing = [
            thread("thread-1", title: "First", isUnread: false),
            thread("thread-older", title: "Older", isUnread: true)
        ]
        let page = [
            backendThread("thread-1", title: "First", snippet: "new message", unread: true),
            backendThread("thread-new", title: "New", snippet: "hello", unread: true),
            backendThread("thread-muted", title: "Muted", snippet: "hidden", unread: true, muted: true)
        ]

        let result = ThreadPageMerger.replacingFirstPage(page, in: existing, retainExistingPages: true)

        XCTAssertEqual(result.threads.map(\.id), ["thread-1", "thread-new", "thread-muted", "thread-older"])
        XCTAssertEqual(result.unreadNotificationCandidates.map(\.id), ["thread-1", "thread-new"])
    }

    func testFirstPageRefreshWithoutRetainedPagesDropsOldFolderAndSuppressesDuplicateNotification() {
        let existing = [thread("thread-1", title: "First", snippet: "same", isUnread: true), thread("other-folder", title: "Other")]
        let page = [backendThread("thread-1", title: "First", snippet: "same", unread: true)]

        let result = ThreadPageMerger.replacingFirstPage(page, in: existing, retainExistingPages: false)

        XCTAssertEqual(result.threads.map(\.id), ["thread-1"])
        XCTAssertTrue(result.unreadNotificationCandidates.isEmpty)
    }

    private func thread(_ id: String, title: String, snippet: String = "", isUnread: Bool = false) -> ThreadItem {
        ThreadItem(id: id, href: "/t/\(id)/", title: title, snippet: snippet, timestampText: "", isUnread: isUnread)
    }

    private func backendThread(_ id: String, title: String, snippet: String = "", unread: Bool = false, muted: Bool = false) -> BackendThread {
        BackendThread(id: id, title: title, snippet: snippet, updatedAt: 0, unread: unread, muted: muted)
    }
}
