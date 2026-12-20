import AppKit
import SwiftUI
import XCTest

@testable import MessengerNative

final class SharedLibraryTests: XCTestCase {
    func testLinkPreviewWinsOnlyWithinSameMessage() {
        let link = "https://example.org/path"
        let preview = MessageAttachment(kind: "link", url: link, title: "Title")
        func links(_ id: String) -> [SharedItem] {
            SharedItem.items(
                Message(
                    id: id, senderName: "A", isOutgoing: false,
                    text: "See \(link) and https://example.net or mailto:test@example.org",
                    attachments: [preview, preview, .init(kind: "link", url: "file:///tmp")]))
        }
        let rows = links("1")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.first?.attachment.title, "Title")
        XCTAssertNotEqual(rows.first?.id, links("2").first?.id)
    }

    func testKindsAndPaging() {
        let attachments = ["image", "video", "file", "audio", "sticker"].map {
            MessageAttachment(kind: $0, url: "")
        }
        let row = Message(
            id: "a", senderName: "A", isOutgoing: false, text: "", timestampMs: 123,
            attachments: attachments)
        let items = SharedItem.items(row)
        XCTAssertEqual(items.filter { $0.matches(.media, filter: nil) }.count, 2)
        XCTAssertEqual(items.filter { $0.matches(.media, filter: "video") }.count, 1)
        XCTAssertEqual(items.filter { $0.matches(.file, filter: nil) }.count, 1)
        XCTAssertEqual(SharedPage([row], more: true).next, SharedCursor(timestamp: 123, id: "a"))
        XCTAssertNil(SharedPage([row], more: false).next)
        XCTAssertEqual(SharedPage([], more: true, token: "next").next?.token, "next")
    }

    func testProfileIsSeparateFromLegacyDisplayName() throws {
        let data = Data(
            #"{"contactID":"1","name":"B","profileName":"Betty","nickname":"B","avatarURL":"","isSelf":false,"isAdmin":true}"#
                .utf8)
        let p = try JSONDecoder().decode(ThreadParticipant.self, from: data)
        XCTAssertEqual(p.primaryName, "Betty")
        XCTAssertEqual(p.displayName, "B")
        XCTAssertNil(p.canEditNickname)
    }

    @MainActor func testSidebarLayout() async throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("Display required") }
        _ = NSApplication.shared
        let messenger = MessengerStore()
        let store = WorkspaceStore(providers: [MessengerAdapter(store: messenger)])
        messenger.activeHeader = ActiveThreadHeader(
            threadId: "123", href: "", title: "Studio", isGroup: true)
        messenger.historyConnectionStatus = "connected"
        let members = [
            ThreadParticipant(
                contactID: "1", name: "Minh Anh", nickname: "Mây", avatarURL: "", isAdmin: true,
                isSelf: true),
            ThreadParticipant(
                contactID: "2", name: "Nguyễn Khánh Linh", nickname: "Linh nhỏ", avatarURL: "",
                isAdmin: false, isSelf: false),
            ThreadParticipant(
                contactID: "3", name: "Quang Huy", nickname: "", avatarURL: "", isAdmin: false,
                isSelf: false),
        ]
        let window = NSWindow(
            contentRect: NSRect(x: -2400, y: 0, width: 296, height: 1120), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }
        let sidebar = ThreadInfoView(
            store: store, expandedSections: Set(ThreadInfoView.InfoSection.allCases))
        let host = NSHostingView(
            rootView: sidebar.frame(width: 296, height: 1120).background(Color(white: 0.12)).environment(
                \.colorScheme, .dark))
        window.contentView = host
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(150))
        messenger.threadParticipants = members
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(host.bounds.width, 296)
        try capture(host, "sidebar")
        let editor = ChatNicknameEditorOverlay(store: store, threadID: "123", target: members[1]) {}
        let dialog = NSHostingView(
            rootView: editor.frame(width: 430, height: 280).environment(\.colorScheme, .dark))
        window.contentView = dialog
        window.setContentSize(.init(width: 430, height: 280))
        try await Task.sleep(for: .milliseconds(200))
        try capture(dialog, "editor")
        let light = NSHostingView(
            rootView: editor.frame(width: 400, height: 280)
                .environment(\.colorScheme, .light).environment(\.liquidGlassEnabled, false))
        window.contentView = light
        window.setContentSize(.init(width: 400, height: 280))
        try await Task.sleep(for: .milliseconds(160))
        try capture(light, "editor-light")
        let attachments =
            (0..<8).map { i in
                MessageAttachment(id: String(i), kind: "video", url: "fixture://video")
            } + [
                MessageAttachment(kind: "file", url: "fixture://file", title: "Design.pdf", fileSize: 54000)
            ]
        let message = Message(
            id: "a", senderName: "A", isOutgoing: false, text: "https://example.com",
            timestampMs: 1_700_000_000_000, attachments: attachments)
        let history = SharedHistory()
        await history.load(tab: .media, filter: nil) { _ in SharedPage([message], more: false) }
        for tab in SharedTab.allCases {
            let library = SharedLibrary(store: store, tab: tab, back: {}, history: history)
            let view = NSHostingView(
                rootView: library.frame(width: 296, height: 470).background(Color(white: 0.12)).environment(
                    \.colorScheme, .dark))
            window.contentView = view
            window.setContentSize(.init(width: 296, height: 470))
            try await Task.sleep(for: .milliseconds(120))
            try capture(view, tab.rawValue)
        }
    }

    @MainActor func testSparsePagesAndOverlaps() async {
        let history = SharedHistory()
        var count = 0
        let file = Message(
            id: "attachment", senderName: "A", isOutgoing: false, text: "", timestampMs: 200,
            attachments: [MessageAttachment(kind: "file", url: "fixture://file")])
        await history.load(tab: .file, filter: nil) { before in
            count += 1
            if count == 3 { return SharedPage([file], more: true) }
            return SharedPage(
                [
                    Message(
                        id: String(count), senderName: "A", isOutgoing: false, text: "plain", timestampMs: 300)
                ], more: true)
        }
        XCTAssertEqual(count, 3)
        XCTAssertEqual(history.items.count, 1)
        await history.load(tab: .file, filter: nil) { before in
            XCTAssertEqual(before.id, "attachment")
            return SharedPage([file], more: false)
        }
        XCTAssertNil(history.cursor)
        XCTAssertEqual(history.items.count, 1)
    }

    @MainActor func testSearchBoundAndRepeatedCursor() async {
        let history = SharedHistory()
        var requests = 0
        await history.load(tab: .links, filter: nil) { _ in
            requests += 1
            return SharedPage([], more: true, token: String(requests))
        }
        XCTAssertEqual(requests, 5)
        XCTAssertTrue(history.paused)
        history.paused = false
        await history.load(tab: .links, filter: nil) { _ in
            SharedPage([], more: true, token: "5")
        }
        XCTAssertTrue(history.failed)
        XCTAssertEqual(history.cursor?.token, "5")
    }

    @MainActor func testEmptyRemotePageAndRetry() async {
        let history = SharedHistory()
        await history.load(tab: .file, filter: nil) { _ in SharedPage([], more: true) }
        XCTAssertTrue(history.paused)
        XCTAssertNotNil(history.cursor)
        history.paused = false
        await history.load(tab: .file, filter: nil) { _ in throw URLError(.timedOut) }
        XCTAssertTrue(history.failed)
        history.failed = false
        await history.load(tab: .file, filter: nil) { _ in SharedPage([], more: false, restore: true) }
        XCTAssertTrue(history.restore)
        XCTAssertNil(history.cursor)
    }

    @MainActor private func capture(_ view: NSView, _ name: String) throws {
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let dir = ProcessInfo.processInfo.environment["SIDEBAR_TEST_CAPTURE"] {
            let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }
    }
}
