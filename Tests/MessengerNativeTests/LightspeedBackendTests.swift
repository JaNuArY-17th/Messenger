import Foundation
import XCTest
@testable import MessengerNative

final class LightspeedBackendTests: XCTestCase {
    func testDecodeRichLightspeedMessageAndThreadModels() throws {
        let messageJSON = """
        {
          "id": "mid.$cAABa123",
          "domIndex": 0,
          "senderName": "Alice",
          "senderID": "100001234567890",
          "senderAvatarURL": "https://example.com/alice.jpg",
          "isOutgoing": false,
          "text": "Hello E2EE",
          "timestampText": "14:20",
          "timestampMs": 1734160800123,
          "offlineThreadingID": "7263849123456",
          "attachments": [
            {
              "id": "att_1",
              "kind": "video",
              "url": "https://example.com/preview.jpg",
              "aspectRatio": 1.77,
              "title": "clip.mp4",
              "mimeType": "video/mp4",
              "fileSize": 2048576,
              "durationMs": 12500,
              "playableURL": "https://example.com/clip.mp4"
            }
          ],
          "reactions": [
            { "emoji": "🔥", "count": 2, "actorIDs": ["100001", "100002"] }
          ],
          "replyTo": {
            "senderName": "You",
            "targetID": "mid.$cAABa000",
            "snippet": "Original"
          },
          "deliveryStatus": "Seen",
          "seenByAvatars": ["https://example.com/seen.jpg"],
          "readReceipts": [
            { "userID": "100001", "readTimestampMs": 1734160805000, "avatarURL": "https://example.com/seen.jpg" }
          ],
          "dataSource": "lightspeed",
          "isOptimistic": false
        }
        """.data(using: .utf8)!

        let msg = try JSONDecoder().decode(ChatMessage.self, from: messageJSON)
        XCTAssertEqual(msg.timestampMs, 1734160800123)
        XCTAssertEqual(msg.offlineThreadingID, "7263849123456")
        XCTAssertEqual(msg.senderID, "100001234567890")
        XCTAssertEqual(msg.dataSource, "lightspeed")
        XCTAssertEqual(msg.replyTo?.targetID, "mid.$cAABa000")
        XCTAssertEqual(msg.reactions.first?.actorIDs, ["100001", "100002"])
        XCTAssertEqual(msg.attachments.first?.mimeType, "video/mp4")
        XCTAssertEqual(msg.attachments.first?.fileSize, 2048576)
        XCTAssertEqual(msg.attachments.first?.durationMs, 12500)
        XCTAssertEqual(msg.attachments.first?.playableURL, "https://example.com/clip.mp4")
        XCTAssertEqual(msg.readReceipts.first?.userID, "100001")
        XCTAssertEqual(msg.readReceipts.first?.readTimestampMs, 1734160805000)

        let threadJSON = """
        {
          "id": "7015886435199386",
          "href": "/e2ee/t/7015886435199386/",
          "title": "Alice",
          "snippet": "Hello E2EE",
          "timestampText": "now",
          "isUnread": true,
          "isActive": true,
          "isE2EE": true,
          "isMuted": false,
          "lastActivityTimestampMs": 1734160800123,
          "unreadCount": 4,
          "muteExpireTimeMs": 0,
          "participantIDs": ["100001", "100002"],
          "folder": "chats",
          "dataSource": "lightspeed"
        }
        """.data(using: .utf8)!

        let thread = try JSONDecoder().decode(ThreadItem.self, from: threadJSON)
        XCTAssertEqual(thread.lastActivityTimestampMs, 1734160800123)
        XCTAssertEqual(thread.unreadCount, 4)
        XCTAssertEqual(thread.participantIDs, ["100001", "100002"])
        XCTAssertEqual(thread.folder, "chats")
        XCTAssertEqual(thread.dataSource, "lightspeed")
    }

    @MainActor
    func testLightspeedStatusBridgeCodecAndStoreTransition() throws {
        let rawObject: [String: Any] = [
            "type": "lightspeedStatus",
            "protocolVersion": BridgePayload.currentProtocolVersion,
            "lightspeedStatus": [
                "isAvailable": true,
                "databaseName": "ReStore-100001",
                "storeNames": ["threads", "messages", "contacts", "reactions", "attachments"],
                "threadCount": 42,
                "messageCount": 1250,
                "contactCount": 88,
                "reactionCount": 140,
                "attachmentCount": 65,
                "schemaSample": ["messages": ["messageId", "threadKey", "senderId", "timestampMs", "text"]]
            ]
        ]

        let payload = try BridgeCodec.decodePayload(from: rawObject)
        XCTAssertEqual(payload.event, .lightspeedStatus)
        let status = try XCTUnwrap(payload.lightspeedStatus)
        XCTAssertTrue(status.isAvailable)
        XCTAssertEqual(status.databaseName, "ReStore-100001")
        XCTAssertEqual(status.messageCount, 1250)

        let store = MessengerStore(autoStart: false)
        XCTAssertFalse(store.lightspeedStatus.isAvailable)
        store.handleBridgePayload(payload)
        XCTAssertTrue(store.lightspeedStatus.isAvailable)
        XCTAssertEqual(store.lightspeedStatus.threadCount, 42)

        // Missing lightspeedStatus field must be rejected by BridgeCodec
        let missingField: [String: Any] = [
            "type": "lightspeedStatus",
            "protocolVersion": BridgePayload.currentProtocolVersion
        ]
        XCTAssertThrowsError(try BridgeCodec.decodePayload(from: missingField))
    }

    func testUltraLiteContentRulesIncludeImageBlockWhenLightspeedActive() throws {
        let json = MessengerWebEngine.ultraLiteContentRuleJSON(blockImages: true)
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(rules.count, 6)

        let imageRuleCount = rules.filter { rule in
            let trigger = rule["trigger"] as? [String: Any]
            return (trigger?["resource-type"] as? [String]) == ["image"]
        }.count
        XCTAssertEqual(imageRuleCount, 1)
    }

    func testBridgeScriptBundlesLightspeedAdapterBeforeDomSelectors() throws {
        let script = try XCTUnwrap(WebResourceLoader.loadMessengerBridgeScript())
        let lsRange = try XCTUnwrap(script.range(of: "const LIGHTSPEED_ADAPTER"))
        let selRange = try XCTUnwrap(script.range(of: "META_SELECTORS"))
        XCTAssertLessThan(lsRange.lowerBound, selRange.lowerBound)
    }

    func testReadReceiptNameDecodeAndGroupingAndReconcilerPreservation() throws {
        let withNameJSON = """
        { "userID": "100002", "name": "Bob", "readTimestampMs": 1734160900000, "avatarURL": null }
        """.data(using: .utf8)!
        let withName = try JSONDecoder().decode(MessageReadReceipt.self, from: withNameJSON)
        XCTAssertEqual(withName.userID, "100002")
        XCTAssertEqual(withName.name, "Bob")
        XCTAssertNil(withName.avatarURL)

        let withoutNameJSON = """
        { "userID": "100003", "readTimestampMs": 1734160901000, "avatarURL": "https://example.com/c.jpg" }
        """.data(using: .utf8)!
        let withoutName = try JSONDecoder().decode(MessageReadReceipt.self, from: withoutNameJSON)
        XCTAssertEqual(withoutName.userID, "100003")
        XCTAssertNil(withoutName.name)

        // Consecutive outgoing messages where only the last has deliveryStatus must group together,
        // while a message with readReceipts breaks the group cleanly.
        let m1 = ChatMessage(id: "m1", domIndex: 0, senderName: "You", isOutgoing: true, text: "a")
        let m2 = ChatMessage(id: "m2", domIndex: 1, senderName: "You", isOutgoing: true, text: "b", readReceipts: [withName])
        let m3 = ChatMessage(id: "m3", domIndex: 2, senderName: "You", isOutgoing: true, text: "c")
        let m4 = ChatMessage(id: "m4", domIndex: 3, senderName: "You", isOutgoing: true, text: "d", deliveryStatus: "Sent")

        let grouping = MessageGrouping.compute(for: [m1, m2, m3, m4])
        XCTAssertEqual(grouping.map(\.position), [.top, .bottom, .top, .bottom])

        // Reconciler must preserve readReceipts, timestampMs, and dataSource when annotating local echoes.
        let opt = ChatMessage(
            id: "opt_1",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "hello",
            isOptimistic: true,
            optimisticCreatedAt: Date(),
            optimisticBaselineCount: 0
        )
        let confirmed = ChatMessage(
            id: "mid_1",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "hello",
            timestampMs: 1734160900000,
            offlineThreadingID: "otid_1",
            readReceipts: [withName],
            dataSource: "lightspeed"
        )
        let reconciled = MessageReconciler.reconcileMessages(existing: [opt], incoming: [confirmed])
        XCTAssertEqual(reconciled.count, 1)
        XCTAssertEqual(reconciled[0].readReceipts, [withName])
        XCTAssertEqual(reconciled[0].timestampMs, 1734160900000)
        XCTAssertEqual(reconciled[0].offlineThreadingID, "otid_1")
        XCTAssertEqual(reconciled[0].dataSource, "lightspeed")
    }

    func testHoverTimestampFormatting() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 7 * 3600)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15, minute: 30))!

        // Same day -> HH:mm
        let sameDay = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9, minute: 5))!
        XCTAssertEqual(
            MessageBubbleView.formatHoverTimestamp(
                timestampMs: Int64(sameDay.timeIntervalSince1970 * 1000),
                fallbackText: "",
                isVietnamese: true,
                now: now,
                calendar: calendar
            ),
            "09:05"
        )

        // Older in same year -> dd/MM HH:mm
        let sameYear = calendar.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 20, minute: 15))!
        XCTAssertEqual(
            MessageBubbleView.formatHoverTimestamp(
                timestampMs: Int64(sameYear.timeIntervalSince1970 * 1000),
                fallbackText: "",
                isVietnamese: false,
                now: now,
                calendar: calendar
            ),
            "02/10 20:15"
        )

        // Previous year -> dd/MM/yyyy HH:mm
        let prevYear = calendar.date(from: DateComponents(year: 2025, month: 5, day: 1, hour: 8, minute: 0))!
        XCTAssertEqual(
            MessageBubbleView.formatHoverTimestamp(
                timestampMs: Int64(prevYear.timeIntervalSince1970 * 1000),
                fallbackText: "",
                isVietnamese: false,
                now: now,
                calendar: calendar
            ),
            "01/05/2025 08:00"
        )

        // Fallback to timestampText when timestampMs is nil
        XCTAssertEqual(
            MessageBubbleView.formatHoverTimestamp(
                timestampMs: nil,
                fallbackText: "14:22",
                isVietnamese: true,
                now: now,
                calendar: calendar
            ),
            "14:22"
        )
    }
}
