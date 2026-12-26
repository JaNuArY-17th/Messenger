import AppKit
import XCTest
@testable import MessengerNative

final class SystemMessageTests: XCTestCase {
    func testBackendMessageDecodesIsAdminAndDefaultsFalse() throws {
        let adminJSON = """
        {"id":"m1","threadID":"t1","senderID":"u1","body":"Bạn đã đặt biệt danh cho A là B.","timestamp":1000,"outgoing":true,"reactions":[],"attachments":[],"isAdmin":true}
        """
        let regularJSON = """
        {"id":"m2","threadID":"t1","senderID":"u1","body":"Hello","timestamp":1001,"outgoing":true,"reactions":[],"attachments":[]}
        """
        let admin = try JSONDecoder().decode(BackendMessage.self, from: Data(adminJSON.utf8))
        let regular = try JSONDecoder().decode(BackendMessage.self, from: Data(regularJSON.utf8))
        XCTAssertEqual(admin.isAdmin, true)
        XCTAssertNil(regular.isAdmin)
    }

    func testIsSystemMessageExcludesPolls() {
        let adminNotice = Message(id: "m1", senderName: "You", isOutgoing: true, text: "Nickname set", isAdmin: true)
        let poll = PollContent(pollID: 1, question: "Eat?", options: [])
        let adminPoll = Message(id: "m2", senderName: "You", isOutgoing: true, text: "Created poll", isAdmin: true, poll: poll)

        XCTAssertTrue(adminNotice.isSystemMessage)
        XCTAssertFalse(adminPoll.isSystemMessage)
    }

    func testMessageGroupingBreaksAroundSystemMessage() {
        let m1 = Message(id: "m1", senderName: "You", senderID: "u1", isOutgoing: true, text: "one")
        let sys = Message(id: "sys", senderName: "You", senderID: "u1", isOutgoing: true, text: "Set nickname", isAdmin: true)
        let m2 = Message(id: "m2", senderName: "You", senderID: "u1", isOutgoing: true, text: "two")

        let groups = MessageGrouping.compute(for: [m1, sys, m2])
        XCTAssertEqual(groups.count, 3)
        XCTAssertEqual(groups[0].position, .single)
        XCTAssertEqual(groups[1].position, .single)
        XCTAssertEqual(groups[2].position, .single)
        XCTAssertFalse(groups[1].samePrev)
        XCTAssertFalse(groups[1].sameNext)
    }

    @MainActor
    func testFastTextCellSkipsSystemMessage() {
        let sys = Message(id: "sys", senderName: "You", isOutgoing: true, text: "Set nickname", isAdmin: true)
        let regular = Message(id: "m1", senderName: "You", isOutgoing: true, text: "Hello")
        XCTAssertFalse(FastTextMessageCellView.canRender(sys))
        XCTAssertTrue(FastTextMessageCellView.canRender(regular))
    }

    @MainActor
    func testChatRowHeightMeasuresSystemMessage() {
        let config = ChatTableRenderConfig(
            threadID: "t1",
            isGroup: true,
            headerTitle: "Group",
            headerAvatarURL: nil,
            maxBubbleWidth: 320,
            accentColor: .red,
            themeGradient: [],
            themeIncoming: nil,
            themeOutgoingText: nil,
            themeIncomingText: nil,
            fontSize: 14,
            fontID: AppFontManager.defaultFontID,
            cornerRadius: 18,
            isCompact: false,
            isVietnamese: true,
            capabilities: .messenger,
            colorScheme: .dark,
            liquidGlassEnabled: false
        )
        let sys = Message(
            id: "sys",
            senderName: "You",
            isOutgoing: true,
            text: "Bạn đã đặt biệt danh cho Meep Morp là gôi.",
            isAdmin: true
        )
        let height = ChatRowHeightCache.measureMessageHeight(
            sys,
            showSenderLabel: false,
            topSpacing: 10,
            hasDeliveryOrReceipts: false,
            config: config
        )
        XCTAssertGreaterThanOrEqual(height, 28)
        XCTAssertLessThan(height, 80)
    }
}
