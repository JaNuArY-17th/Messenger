import AppKit
import SwiftUI
import XCTest
@testable import MessengerNative

@MainActor @Observable private final class NativeTableLayoutFixture {
    let store = WorkspaceStore()
    let scroll = ChatScrollCoordinator()
    let actionMenu = AppActionMenuController()
    let reactionPicker = ReactionPickerController()
    var messages: [Message] = (40..<140).map { idx in
        Message(id: "\(idx)", senderName: "Alice", isOutgoing: idx % 2 == 0, text: "Message \(idx)")
    }
}

private struct NativeTableLayoutFixtureView: View {
    let fixture: NativeTableLayoutFixture

    var body: some View {
        let groups = MessageGrouping.indexByMessageID(for: fixture.messages)
        let rows: [ChatTableRow] = [.historyHeader(.spacer)] + fixture.messages.enumerated().map { idx, msg in
            .message(
                id: msg.id,
                message: msg,
                grouping: groups[msg.id] ?? MessageGroupInfo(position: .single, samePrev: false, sameNext: false, isThreadFinal: idx == fixture.messages.count - 1),
                isFirstMessage: idx == 0,
                isHighlighted: false
            )
        }
        let config = ChatTableRenderConfig(
            threadID: "123",
            isGroup: false,
            headerTitle: "Alice",
            headerAvatarURL: nil,
            maxBubbleWidth: 260,
            accentColor: .blue,
            themeGradient: [],
            themeIncoming: nil,
            themeOutgoingText: nil,
            themeIncomingText: nil,
            fontSize: 14,
            fontID: AppFontManager.defaultFontID,
            cornerRadius: 16,
            isCompact: false,
            isVietnamese: false,
            capabilities: .messenger,
            colorScheme: .light,
            liquidGlassEnabled: false
        )
        let actions = ChatTableActions(
            l10n: L10n(language: .english),
            onRetryLoadOlder: {},
            onNavigateToReply: { _, _ in },
            onReply: { _ in },
            onReact: { _, _ in },
            onPreviewImage: { _ in },
            onOpenAttachment: { _ in },
            onRetrySend: { _ in },
            onDeleteFailed: { _ in },
            onShowReactionDetails: { _ in },
            onEdit: { _ in },
            onUnsend: { _ in },
            onForward: { _ in },
            onVotePoll: { _, _ in },
            onUserScrolled: {},
            onVisibleTopIndexChanged: { _ in }
        )
        NativeMessageTableView(
            store: fixture.store,
            scroll: fixture.scroll,
            rows: rows,
            config: config,
            isPanelAnimating: false,
            actions: actions
        )
        .environment(fixture.actionMenu)
        .environment(fixture.reactionPicker)
        .frame(width: 400, height: 400)
    }
}

final class HistoryScrollLayoutTests: XCTestCase {
    @MainActor func testPrependAndIncomingMessageKeepVisibleRowInPlace() async throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("A macOS display is required") }
        _ = NSApplication.shared
        let fixture = NativeTableLayoutFixture()
        let window = NSWindow(contentRect: NSRect(x: -2000, y: 0, width: 400, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: NativeTableLayoutFixtureView(fixture: fixture))
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil; fixture.scroll.reset() }

        try await Task.sleep(for: .milliseconds(300))
        let scrollView = try XCTUnwrap(fixture.scroll.metrics.scrollView)
        let tableView = try XCTUnwrap(scrollView.documentView as? NSTableView)

        fixture.scroll.phase = .readingHistory
        fixture.scroll.metrics.scrollTo(offset: 160)
        try await Task.sleep(for: .milliseconds(100))

        let visibleBefore = tableView.rows(in: scrollView.contentView.bounds)
        let anchorRowIndex = max(1, visibleBefore.location)
        let anchorMessageID = fixture.messages[anchorRowIndex - 1].id
        let beforeViewportY = tableView.rect(ofRow: anchorRowIndex).minY - scrollView.contentView.bounds.minY

        let older = (0..<40).map { idx in
            Message(id: "\(idx)", senderName: "Alice", isOutgoing: idx % 2 == 0, text: "Older \(idx)")
        }
        let incoming = Message(id: "new", senderName: "Alice", isOutgoing: false, text: "New incoming")
        fixture.messages = older + fixture.messages + [incoming]
        try await Task.sleep(for: .milliseconds(200))

        let newMessageIdx = try XCTUnwrap(fixture.messages.firstIndex(where: { $0.id == anchorMessageID }))
        let afterViewportY = tableView.rect(ofRow: newMessageIdx + 1).minY - scrollView.contentView.bounds.minY
        XCTAssertEqual(afterViewportY, beforeViewportY, accuracy: 2)
    }
}
