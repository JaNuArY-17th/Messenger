import XCTest
@testable import MessengerNative

final class MessageGroupingTests: XCTestCase {
    func testSameSenderFormsTopMiddleAndBottomRows() {
        let messages = [
            message("a", sender: "Ada"),
            message("b", sender: "Ada"),
            message("c", sender: "Ada")
        ]

        XCTAssertEqual(MessageGrouping.compute(for: messages).map(\.position), [.top, .middle, .bottom])
    }

    func testEmptyIncomingSenderInheritsCurrentIncomingRun() {
        let messages = [
            message("a", sender: "Ada"),
            message("b", sender: ""),
            message("c", sender: "")
        ]

        XCTAssertEqual(MessageGrouping.compute(for: messages).map(\.position), [.top, .middle, .bottom])
    }

    func testSectionSenderAndDirectionBoundariesBreakGroups() {
        let messages = [
            message("a", sender: "Ada"),
            message("b", sender: "Ada", sectionTimestamp: "Today"),
            message("c", sender: "Bea"),
            message("d", sender: "Bea", outgoing: true)
        ]

        XCTAssertEqual(MessageGrouping.compute(for: messages).map(\.position), [.single, .single, .single, .single])
    }

    func testReactionAndReadReceiptKeepMessagesStandalone() {
        let reactionMessages = [
            message("a", sender: "Ada", reactions: [MessageReaction(emoji: "👍")]),
            message("b", sender: "Ada")
        ]
        let readMessages = [
            message("c", sender: "Ada", seenByAvatars: ["avatar"]),
            message("d", sender: "Ada")
        ]

        XCTAssertEqual(MessageGrouping.compute(for: reactionMessages).map(\.position), [.single, .single])
        XCTAssertEqual(MessageGrouping.compute(for: readMessages).map(\.position), [.single, .single])
    }

    func testPrependedPageMatchesFullGroupingAcrossSharedSenderBoundary() throws {
        let existing = [
            message("c", sender: "Ada"),
            message("d", sender: "Ada")
        ]
        let older = [
            message("a", sender: "Ada"),
            message("b", sender: "Ada")
        ]
        let existingGrouping = try XCTUnwrap(MessageGrouping.indexByMessageID(for: existing)["c"])

        let updates = try XCTUnwrap(MessageGrouping.prependedPageUpdates(
            older,
            existing: existing,
            existingFirstGrouping: existingGrouping
        ))
        let full = MessageGrouping.indexByMessageID(for: older + existing)

        for message in older + [existing[0]] {
            XCTAssertEqual(updates[message.id], full[message.id], "Mismatch for message \(message.id)")
        }
        XCTAssertEqual(updates.count, older.count + 1)
    }

    func testPrependedPageFallsBackWhenLeadingSenderNeedsEarlierContext() throws {
        let existing = [message("c", sender: "Ada")]
        let older = [message("a", sender: ""), message("b", sender: "")]
        let existingGrouping = try XCTUnwrap(MessageGrouping.indexByMessageID(for: existing)["c"])

        XCTAssertNil(MessageGrouping.prependedPageUpdates(
            older,
            existing: existing,
            existingFirstGrouping: existingGrouping
        ))
    }

    func testPrependedPageFallsBackForDuplicateRowsInsidePage() throws {
        let older = [message("a", sender: "Ada"), message("b", sender: "Ada"), message("b", sender: "Ada")]
        let existing = [message("c", sender: "Ada")]
        let existingGrouping = try XCTUnwrap(MessageGrouping.indexByMessageID(for: existing)["c"])

        XCTAssertNil(MessageGrouping.prependedPageUpdates(
            older,
            existing: existing,
            existingFirstGrouping: existingGrouping
        ))
    }

    private func message(
        _ id: String,
        sender: String,
        outgoing: Bool = false,
        sectionTimestamp: String? = nil,
        reactions: [MessageReaction] = [],
        seenByAvatars: [String] = []
    ) -> ChatMessage {
        ChatMessage(
            id: id,
            senderName: sender,
            isOutgoing: outgoing,
            text: id,
            sectionTimestamp: sectionTimestamp,
            reactions: reactions,
            seenByAvatars: seenByAvatars
        )
    }
}
