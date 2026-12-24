import AppKit
import SwiftUI
import XCTest
@testable import MessengerNative

final class NativeInboxTableViewTests: XCTestCase {
    func testAccountBadgeIsLargerAndAtLowerLeft() {
        let avatar = CGRect(x: 20, y: 10, width: 44, height: 44)
        let badge = InboxAvatarBadgeLayout.accountFrame(in: avatar)
        XCTAssertEqual(badge.width, 44 * InboxAvatarBadgeLayout.platformScale * 1.2, accuracy: 0.001)
        XCTAssertEqual(badge.midX, avatar.minX + 44 * 0.20, accuracy: 0.001)
        XCTAssertEqual(badge.midY, avatar.minY + 44 * 0.80, accuracy: 0.001)
    }

    @MainActor
    func testFastInboxRowCellViewConfiguresAndLayoutsWithoutHosting() {
        let cell = FastInboxRowCellView(identifier: NSUserInterfaceItemIdentifier("inbox"))
        XCTAssertTrue(cell.isFlipped)

        let thread = Conversation(
            id: "t1",
            href: "/t/t1/",
            title: "Alice",
            snippet: "Hello there",
            timestampText: "10:00",
            isUnread: true,
            isMuted: true
        )
        let model = InboxRowModel(
            stableID: "t1",
            thread: thread,
            isSelected: true,
            accentColor: .blue,
            selectionColor: .blue,
            isCompact: false,
            tapToOpenText: "Tap to open",
            hasUncertainSend: true,
            uncertainSendHelp: "Check status",
            isPinned: true,
            isSelecting: false,
            isChecked: false,
            isMenuOpen: false,
            provider: .messenger
        )
        let config = InboxTableRenderConfig(
            routeKey: "unified",
            isCompact: false,
            colorScheme: .dark,
            liquidGlassEnabled: true,
            accentColor: .blue
        )
        let actions = InboxTableActions(
            onSelectRow: { _ in },
            onSelectRemoteResult: { _ in },
            onOpenMenu: { _, _ in },
            onContextMenu: { _ in nil },
            onLoadMore: {},
            onScrollOffsetChanged: { _ in }
        )

        cell.frame = NSRect(x: 0, y: 0, width: 300, height: 64)
        cell.configure(model: model, config: config, isHovered: true, actions: actions)
        cell.layoutSubtreeIfNeeded()
        XCTAssertEqual(cell.frame.height, 64)
    }

    @MainActor
    func testNativeInboxTableViewTriggersEarlyPaginationBeforeBottom() async throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("A macOS display is required") }
        _ = NSApplication.shared

        var loadMoreCalled = false
        let metrics = ScrollMetricsModel()
        let rows: [InboxTableRow] = (0..<50).map { idx in
            .thread(InboxRowModel(
                stableID: "t-\(idx)",
                thread: Conversation(id: "t-\(idx)", href: "", title: "User \(idx)", snippet: "Msg \(idx)", timestampText: "10:00"),
                isSelected: false,
                accentColor: .blue,
                selectionColor: .blue,
                isCompact: false,
                tapToOpenText: "Tap to open",
                hasUncertainSend: false,
                uncertainSendHelp: "",
                isPinned: false,
                isSelecting: false,
                isChecked: false,
                isMenuOpen: false,
                provider: nil
            ))
        }
        let config = InboxTableRenderConfig(
            routeKey: "messenger:chats",
            isCompact: false,
            colorScheme: .dark,
            liquidGlassEnabled: false,
            accentColor: .blue
        )
        let actions = InboxTableActions(
            onSelectRow: { _ in },
            onSelectRemoteResult: { _ in },
            onOpenMenu: { _, _ in },
            onContextMenu: { _ in nil },
            onLoadMore: { loadMoreCalled = true },
            onScrollOffsetChanged: { _ in }
        )

        let view = NativeInboxTableView(
            rows: rows,
            config: config,
            scrollMetrics: metrics,
            restoredOffset: nil,
            actions: actions
        )
        .frame(width: 300, height: 400)

        let window = NSWindow(contentRect: NSRect(x: -2000, y: 0, width: 300, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        try await Task.sleep(for: .milliseconds(200))
        metrics.scrollTo(offset: max(0, metrics.maxOffset - 200), userInitiated: true)
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertTrue(loadMoreCalled)
    }
}
