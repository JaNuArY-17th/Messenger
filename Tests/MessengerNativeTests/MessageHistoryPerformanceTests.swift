import XCTest
@testable import MessengerNative

final class MessageHistoryPerformanceTests: XCTestCase {
    private let existingMessages = (0..<100_000).map { index in
        ChatMessage(
            id: "message-\(index)",
            senderName: "Contact",
            isOutgoing: false,
            text: "Cached message \(index)"
        )
    }

    func testPrependingFiftyOlderMessagesToHundredThousandPreservesOrder() {
        let olderPage = (0..<50).map { index in
            ChatMessage(
                id: "older-\(index)",
                senderName: "Contact",
                isOutgoing: false,
                text: "Older message \(index)"
            )
        }

        measure {
            let merged = MessageReconciler.prependOlderPage(olderPage, to: existingMessages)
            XCTAssertEqual(merged.count, 100_050)
            XCTAssertEqual(merged.first?.id, "older-0")
            XCTAssertEqual(merged.last?.id, "message-99999")
        }
    }

    func testGroupingIndexForHundredThousandMessages() {
        measure {
            let groups = MessageGrouping.indexByMessageID(for: existingMessages)
            XCTAssertEqual(groups.count, existingMessages.count)
            XCTAssertEqual(groups["message-0"]?.position, .top)
            XCTAssertEqual(groups["message-99999"]?.position, .bottom)
        }
    }

    func testGroupingUpdatesForFiftyMessagePrependAvoidFullHistoryRebuild() throws {
        let olderPage = (0..<50).map { index in
            ChatMessage(
                id: "older-\(index)",
                senderName: "Contact",
                isOutgoing: false,
                text: "Older message \(index)"
            )
        }
        let fullIndex = MessageGrouping.indexByMessageID(for: existingMessages)
        let firstID = try XCTUnwrap(existingMessages.first?.id)
        let firstGrouping = try XCTUnwrap(fullIndex[firstID])

        measure {
            let updates = MessageGrouping.prependedPageUpdates(
                olderPage,
                existing: existingMessages,
                existingFirstGrouping: firstGrouping
            )
            XCTAssertEqual(updates?.count, 51)
        }
    }
}
