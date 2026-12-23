import XCTest
@testable import MessengerNative

final class MessageGroupingTests: XCTestCase {
    func testSentRowsGroupUntilPendingOrFailedStatus() {
        let rows = ["sent", "Sent", "delivered", "sending", "failed", "delivered"].enumerated().map { index, status in
            ChatMessage(id: String(index), senderName: "Me", isOutgoing: true, text: "Hello", deliveryStatus: status)
        }
        XCTAssertEqual(MessageGrouping.compute(for: Array(rows.prefix(3))).map(\.position), [.top, .middle, .bottom])
        XCTAssertEqual(MessageGrouping.compute(for: rows).map(\.position), [.top, .middle, .middle, .bottom, .single, .single])
    }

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

    func testOnlyLastThreadRowIsThreadFinal() {
        let incomingLast = [
            message("a", sender: "Me", outgoing: true),
            message("b", sender: "Me", outgoing: true),
            message("c", sender: "Ada")
        ]
        XCTAssertEqual(MessageGrouping.compute(for: incomingLast).map(\.isThreadFinal), [false, false, true])

        let outgoingLast = [
            message("a", sender: "Ada"),
            message("b", sender: "Me", outgoing: true)
        ]
        XCTAssertEqual(MessageGrouping.compute(for: outgoingLast).map(\.isThreadFinal), [false, true])

        let singleRow = [message("a", sender: "Me", outgoing: true)]
        XCTAssertEqual(MessageGrouping.compute(for: singleRow).map(\.isThreadFinal), [true])

        XCTAssertEqual(MessageGrouping.compute(for: []).map(\.isThreadFinal), [])
    }

    func testPrependedPageKeepsThreadFinalFalseForUpdatedRows() throws {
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

        XCTAssertEqual(updates.count, older.count + 1)
        for (messageID, info) in updates {
            XCTAssertFalse(info.isThreadFinal, "Updated row \(messageID) must not claim thread-final status")
        }
    }

    func testSendingStatusShowsOnEveryOutgoingMessage() {
        let l10n = L10n(language: .english)
        XCTAssertEqual(
            DeliveryStatusPresentation.text(raw: "sending", isOptimistic: false, isOutgoing: true, isThreadFinal: false, hasReadReceipts: false, l10n: l10n),
            l10n.sendingStatus
        )
        XCTAssertEqual(
            DeliveryStatusPresentation.text(raw: nil, isOptimistic: true, isOutgoing: true, isThreadFinal: false, hasReadReceipts: false, l10n: l10n),
            l10n.sendingStatus
        )
    }

    func testSentAndDeliveredOnlyOnThreadFinalOutgoingWithoutReceipts() {
        let l10n = L10n(language: .english)
        func status(_ raw: String, outgoing: Bool, threadFinal: Bool, receipts: Bool) -> String? {
            DeliveryStatusPresentation.text(
                raw: raw,
                isOptimistic: false,
                isOutgoing: outgoing,
                isThreadFinal: threadFinal,
                hasReadReceipts: receipts,
                l10n: l10n
            )
        }

        XCTAssertEqual(status("sent", outgoing: true, threadFinal: true, receipts: false), l10n.sentStatus)
        XCTAssertEqual(status("Delivered", outgoing: true, threadFinal: true, receipts: false), l10n.deliveredStatus)

        XCTAssertNil(status("sent", outgoing: true, threadFinal: false, receipts: false))
        XCTAssertNil(status("sent", outgoing: true, threadFinal: true, receipts: true))
        XCTAssertNil(status("sent", outgoing: false, threadFinal: true, receipts: false))
        XCTAssertNil(status("delivered", outgoing: true, threadFinal: false, receipts: false))
        XCTAssertNil(status("delivered", outgoing: true, threadFinal: true, receipts: true))
        XCTAssertNil(status("delivered", outgoing: false, threadFinal: true, receipts: false))
    }

    func testUnknownAndEmptyStatusesKeepExistingBehavior() {
        let l10n = L10n(language: .english)
        XCTAssertEqual(
            DeliveryStatusPresentation.text(raw: "weird", isOptimistic: false, isOutgoing: true, isThreadFinal: false, hasReadReceipts: false, l10n: l10n),
            "weird"
        )
        XCTAssertNil(
            DeliveryStatusPresentation.text(raw: "", isOptimistic: false, isOutgoing: true, isThreadFinal: true, hasReadReceipts: false, l10n: l10n)
        )
        XCTAssertNil(
            DeliveryStatusPresentation.text(raw: nil, isOptimistic: false, isOutgoing: true, isThreadFinal: true, hasReadReceipts: false, l10n: l10n)
        )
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
