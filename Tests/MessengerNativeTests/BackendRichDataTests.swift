import AppKit
import XCTest
@testable import MessengerNative

final class BackendRichDataTests: XCTestCase {
    func testThreadPageMergerMapsAvatarE2EEAndTimestampText() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_765_700_000) // fixed reference timestamp
        let sameDayMs = Int64((now.timeIntervalSince1970 - 60) * 1000)

        let row = BackendThread(
            id: "1001",
            title: "Hoàng Dương",
            snippet: "Hello",
            avatarURL: "https://scontent.fbcdn.net/avatar.jpg",
            updatedAt: sameDayMs,
            unread: true,
            muted: false,
            isGroup: false,
            isE2EE: true
        )

        let mapped = ThreadPageMerger.mapThread(row, now: now, calendar: calendar)
        XCTAssertEqual(mapped.avatarURL, "https://scontent.fbcdn.net/avatar.jpg")
        XCTAssertTrue(mapped.isE2EE)
        XCTAssertEqual(mapped.lastActivityTimestampMs, sameDayMs)
        XCTAssertFalse(mapped.timestampText.isEmpty)
        XCTAssertTrue(mapped.timestampText.contains(":"))
    }

    func testBackendMessageDecodesRichFields() throws {
        let json = """
        {
          "id": "m1",
          "threadID": "t1",
          "senderID": "100026980988750",
          "senderName": "Hoàng Dương",
          "senderAvatarURL": "https://scontent.fbcdn.net/u.jpg",
          "body": "con Hoàng à",
          "timestamp": 1765700000000,
          "outgoing": false,
          "deliveryStatus": "delivered",
          "replyTo": {
            "senderName": "You",
            "snippet": "Quán khác",
            "targetID": "m0"
          },
          "readReceipts": [
            {
              "userID": "100026980988750",
              "name": "Hoàng Dương",
              "readTimestampMs": 1765700050000,
              "avatarURL": "https://scontent.fbcdn.net/u.jpg"
            }
          ],
          "reactions": [
            { "emoji": "❤️", "count": 1, "actorIDs": ["100026980988750"] }
          ],
          "reactionDetails": [
            {
              "id": "m1_100026980988750_❤️",
              "reactorName": "Hoàng Dương",
              "avatarURL": "https://scontent.fbcdn.net/u.jpg",
              "emoji": "❤️",
              "canRemove": false
            }
          ],
          "attachments": [
            {
              "id": "att1",
              "kind": "image",
              "url": "messengernative-media://media/att1",
              "aspectRatio": 1.5,
              "title": "photo.jpg",
              "mimeType": "image/jpeg"
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(BackendMessage.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.senderName, "Hoàng Dương")
        XCTAssertEqual(decoded.senderAvatarURL, "https://scontent.fbcdn.net/u.jpg")
        XCTAssertEqual(decoded.deliveryStatus, "delivered")
        XCTAssertEqual(decoded.replyTo?.senderName, "You")
        XCTAssertEqual(decoded.replyTo?.targetID, "m0")
        XCTAssertEqual(decoded.readReceipts?.count, 1)
        XCTAssertEqual(decoded.reactionDetails?.first?.reactorName, "Hoàng Dương")
        XCTAssertEqual(decoded.attachments.first?.aspectRatio, 1.5)
    }

    func testThreadParticipantListDecodesAdminStates() throws {
        // Mirrors GET /v1/threads/{id}/participants: isAdmin is null until
        // Messenger reports the role (never guessed as false).
        let json = """
        {
          "threadID": "101",
          "participants": [
            {"contactID": "7", "name": "Self", "nickname": "", "avatarURL": "", "isAdmin": true, "isSelf": true},
            {"contactID": "8", "name": "Betty", "nickname": "B", "avatarURL": "https://example.invalid/b.png", "isAdmin": false, "isSelf": false},
            {"contactID": "9", "name": "", "nickname": "", "avatarURL": "", "isAdmin": null, "isSelf": false}
          ]
        }
        """
        let decoded = try JSONDecoder().decode(ThreadParticipantList.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.threadID, "101")
        XCTAssertEqual(decoded.participants.count, 3)
        let selfRow = decoded.participants[0]
        XCTAssertTrue(selfRow.isSelf)
        XCTAssertEqual(selfRow.isAdmin, true)
        XCTAssertEqual(selfRow.displayName, "Self")
        let betty = decoded.participants[1]
        XCTAssertEqual(betty.displayName, "B") // nickname wins over contact name
        XCTAssertEqual(betty.isAdmin, false)
        let unknown = decoded.participants[2]
        XCTAssertNil(unknown.isAdmin)
        XCTAssertEqual(unknown.displayName, "9") // falls back to the ID, never a guessed role
    }

    func testBackendMessageDecodesPollPayload() throws {
        let json = """
        {
          "id": "m-poll",
          "threadID": "t1",
          "senderID": "100026980988750",
          "senderName": "Long",
          "body": "",
          "timestamp": 1765700000000,
          "outgoing": false,
          "reactions": [],
          "attachments": [],
          "poll": {
            "pollID": 500,
            "question": "Lunch?",
            "options": [
              {"optionID": 10, "text": "Pizza", "voteCount": 2, "voted": true},
              {"optionID": 20, "text": "Sushi", "voteCount": 1, "voted": false}
            ]
          }
        }
        """
        let decoded = try JSONDecoder().decode(BackendMessage.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.poll?.pollID, 500)
        XCTAssertEqual(decoded.poll?.question, "Lunch?")
        XCTAssertEqual(decoded.poll?.options.count, 2)
        XCTAssertEqual(decoded.poll?.options.first?.optionID, 10)
        XCTAssertEqual(decoded.poll?.options.first?.voteCount, 2)
        XCTAssertTrue(decoded.poll?.options.first?.voted == true)
        XCTAssertFalse(decoded.poll?.options.last?.voted == true)
    }

    func testBackendMessageDecodesWithoutPoll() throws {
        let json = """
        {
          "id": "m-plain",
          "threadID": "t1",
          "senderID": "100026980988750",
          "senderName": "Long",
          "body": "hello",
          "timestamp": 1765700000000,
          "outgoing": false,
          "reactions": [],
          "attachments": []
        }
        """
        let decoded = try JSONDecoder().decode(BackendMessage.self, from: Data(json.utf8))
        XCTAssertNil(decoded.poll)
    }

    func testMergeLatestPagePreservesOlderHistoryAndOptimisticMessages() {
        let older1 = ChatMessage(id: "m1", senderName: "A", isOutgoing: false, text: "old 1", timestampMs: 1000)
        let older2 = ChatMessage(id: "m2", senderName: "A", isOutgoing: false, text: "old 2", timestampMs: 2000)
        let recent = ChatMessage(id: "m3", senderName: "A", isOutgoing: false, text: "recent", timestampMs: 3000)
        let optimistic = ChatMessage(id: "opt_123", senderName: "You", isOutgoing: true, text: "sending...", timestampMs: 4000, isOptimistic: true)

        let existing = [older1, older2, recent, optimistic]
        let latestFromBackend = [
            ChatMessage(id: "m2", senderName: "A", isOutgoing: false, text: "old 2", timestampMs: 2000),
            ChatMessage(id: "m3", senderName: "A", isOutgoing: false, text: "recent", timestampMs: 3000),
            ChatMessage(id: "m4", senderName: "A", isOutgoing: false, text: "new 4", timestampMs: 3500)
        ]

        let merged = MessengerStore.mergeLatestPage(latestFromBackend, with: existing)
        XCTAssertEqual(merged.map(\.id), ["m1", "m2", "m3", "m4", "opt_123"])
    }

    @MainActor
    func testSignOutClearsLifecycleAndSessionStates() {
        let store = MessengerStore()
        store.selectedThreadID = "t1"
        store.incomingSendersByThread["t1"] = ["Alice"]
        store.isOtherTyping = true
        store.isLoadingThreads = true
        store.isSearchingRemote = true
        store.threadLoadState = .loading(threadID: "t1")
        store.openReactionDetails(for: ChatMessage(
            id: "m1",
            senderName: "Alice",
            isOutgoing: false,
            text: "hi",
            reactions: [MessageReaction(emoji: "👍", count: 1)]
        ))

        store.signOut()

        XCTAssertNil(store.selectedThreadID)
        XCTAssertTrue(store.incomingSendersByThread.isEmpty)
        XCTAssertFalse(store.isOtherTyping)
        XCTAssertFalse(store.isLoadingThreads)
        XCTAssertFalse(store.isSearchingRemote)
        XCTAssertEqual(store.threadLoadState, .idle)
        XCTAssertNil(store.inspectingReactionsForMessage)
    }

    func testNativeMediaCacheExtractsAttachmentIDWithSlashesAndSpecialChars() throws {
        let slashURL = try XCTUnwrap(URL(string: "messengernative-media://media/att%2F1"))
        XCTAssertEqual(NativeMediaCache.extractAttachmentID(from: slashURL), "att/1")

        let specialURL = try XCTUnwrap(URL(string: "messengernative-media://media/mid.%24cAAB%3A0"))
        XCTAssertEqual(NativeMediaCache.extractAttachmentID(from: specialURL), "mid.$cAAB:0")

        let httpURL = try XCTUnwrap(URL(string: "https://example.com/photo.png"))
        XCTAssertNil(NativeMediaCache.extractAttachmentID(from: httpURL))
    }

    @MainActor
    func testNativeMediaCacheSeedImageServesAnyMaxPixelSize() throws {
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 4,
            pixelsHigh: 4,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let mediaURL = "messengernative-media://media/seeded_test_att"
        NativeMediaCache.shared.clear()
        NativeMediaCache.shared.seedImage(data: pngData, for: mediaURL)

        XCTAssertNotNil(NativeMediaCache.shared.cachedImage(for: mediaURL, maxPixelSize: nil))
        XCTAssertNotNil(NativeMediaCache.shared.cachedImage(for: mediaURL, maxPixelSize: 560))
    }
}
