import XCTest
@testable import MessengerNative

final class MessageHistoryScrollTests: XCTestCase {
    func testPrefetchTriggersAheadOfTopAndRespectsHysteresis() {
        var prefetch = HistoryPrefetchController()
        let viewport: CGFloat = 500
        let threshold = HistoryPrefetchController.threshold(visibleHeight: viewport)
        XCTAssertEqual(threshold, 625)

        // Above threshold: does not trigger.
        XCTAssertFalse(prefetch.observe(offset: 700, visibleHeight: viewport, upward: true, canLoad: true))

        // Crossing into prefetch zone while scrolling upward triggers once.
        XCTAssertTrue(prefetch.observe(offset: 600, visibleHeight: viewport, upward: true, canLoad: true))

        // Tiny jitter near same offset does not spam.
        XCTAssertFalse(prefetch.observe(offset: 590, visibleHeight: viewport, upward: true, canLoad: true))

        // Continuing upward by >= 48pt triggers next page smoothly.
        XCTAssertTrue(prefetch.observe(offset: 540, visibleHeight: viewport, upward: true, canLoad: true))

        // Downward scroll does not trigger.
        XCTAssertFalse(prefetch.observe(offset: 500, visibleHeight: viewport, upward: false, canLoad: true))

        // Returning below threshold rearms the gate.
        XCTAssertFalse(prefetch.observe(offset: 800, visibleHeight: viewport, upward: false, canLoad: true))
        XCTAssertTrue(prefetch.observe(offset: 610, visibleHeight: viewport, upward: true, canLoad: true))
    }

    func testUnavailablePageDoesNotConsumePrefetch() {
        var prefetch = HistoryPrefetchController()
        XCTAssertFalse(prefetch.observe(offset: 200, visibleHeight: 400, upward: true, canLoad: false))
        XCTAssertTrue(prefetch.observe(offset: 200, visibleHeight: 400, upward: true, canLoad: true))
    }

    func testSectionSeamStripsDuplicateHeaderWithinTwentyMinutes() {
        let baseTs: Int64 = 1_700_000_000_000
        let older = [
            Message(id: "m1", senderName: "Alice", isOutgoing: false, text: "hi", timestampText: "10:00", timestampMs: baseTs, sectionTimestamp: "10:00")
        ]
        let existing = [
            Message(id: "m2", senderName: "Alice", isOutgoing: false, text: "there", timestampText: "10:05", timestampMs: baseTs + 5 * 60 * 1000, sectionTimestamp: "10:05")
        ]
        let merged = MessageSectionSeam.prepend(older, to: existing)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].sectionTimestamp, "10:00")
        XCTAssertNil(merged[1].sectionTimestamp)
    }

    func testSectionSeamPreservesHeaderBeyondTwentyMinutes() {
        let baseTs: Int64 = 1_700_000_000_000
        let older = [
            Message(id: "m1", senderName: "Alice", isOutgoing: false, text: "hi", timestampText: "10:00", timestampMs: baseTs, sectionTimestamp: "10:00")
        ]
        let existing = [
            Message(id: "m2", senderName: "Alice", isOutgoing: false, text: "later", timestampText: "10:30", timestampMs: baseTs + 30 * 60 * 1000, sectionTimestamp: "10:30")
        ]
        let merged = MessageSectionSeam.prepend(older, to: existing)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[1].sectionTimestamp, "10:30")
    }

    @MainActor
    func testInstagramAndZaloGroupingCacheIsO1() {
        let messages = (0..<500).map { i in
            Message(id: "msg-\(i)", senderName: "Contact", isOutgoing: i % 3 == 0, text: "Hello \(i)")
        }

        let ig = InstagramStore()
        ig.selectedThreadID = "ig-thread"
        ig.setInstagramMessages(messages, for: "ig-thread")
        XCTAssertNotNil(ig.groupingByThread["ig-thread"])
        XCTAssertEqual(ig.messageGroupingInfo(for: "msg-499").isThreadFinal, true)
        XCTAssertEqual(ig.messageGroupingInfo(for: "msg-0").isThreadFinal, false)

        let zalo = ZaloStore()
        zalo.selectedThreadID = "u-1"
        zalo.setZaloMessages(messages, for: "u-1")
        XCTAssertNotNil(zalo.groupingByThread["u-1"])
        XCTAssertEqual(zalo.messageGroupingInfo(for: "msg-499").isThreadFinal, true)
        XCTAssertEqual(zalo.messageGroupingInfo(for: "msg-0").isThreadFinal, false)
    }

    @MainActor
    func testChatClipViewBlocksUpwardScrollWhenLockedButAllowsDownward() {
        let clipView = ChatClipView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 1200))
        clipView.documentView = doc
        clipView.lockedMinY = 0

        // Upward overscroll attempt below lockedMinY is clamped at 0.
        let clampedUp = clipView.constrainBoundsRect(NSRect(x: 0, y: -45, width: 300, height: 400))
        XCTAssertEqual(clampedUp.origin.y, 0)

        // Downward scroll remains completely free.
        let downward = clipView.constrainBoundsRect(NSRect(x: 0, y: 120, width: 300, height: 400))
        XCTAssertEqual(downward.origin.y, 120)
    }

    @MainActor
    func testCoordinatorPrependSettlementUnlocksUpwardGate() {
        let coordinator = ChatScrollCoordinator()
        coordinator.isSettlingPrepend = true
        coordinator.isUpwardScrollLocked = true
        XCTAssertTrue(coordinator.shouldGateUpwardScroll)

        coordinator.finishPrependSettlement()
        XCTAssertFalse(coordinator.isSettlingPrepend)
        XCTAssertFalse(coordinator.isUpwardScrollLocked)
        XCTAssertFalse(coordinator.shouldGateUpwardScroll)
    }

    @MainActor
    func testScrollToLatestAppearsAfterUserScrollsUpAndHidesOnJump() {
        let coordinator = ChatScrollCoordinator()
        let store = WorkspaceStore()
        coordinator.phase = .followingLatest
        XCTAssertTrue(coordinator.following)

        coordinator.handleScroll(
            offset: 200,
            maximum: 600,
            visibleHeight: 400,
            userInitiated: true,
            store: store
        )
        XCTAssertEqual(coordinator.phase, .readingHistory)
        XCTAssertFalse(coordinator.following)

        coordinator.jump(store, animated: false)
        XCTAssertEqual(coordinator.phase, .followingLatest)
        XCTAssertTrue(coordinator.following)
    }

    @MainActor
    func testComposerClipViewLocksVerticalOriginWhenSingleLine() {
        let clipView = ComposerClipView(frame: NSRect(x: 0, y: 0, width: 300, height: 30))
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 140))
        clipView.documentView = doc

        clipView.isVerticalScrollLocked = true
        XCTAssertEqual(clipView.constrainBoundsRect(NSRect(x: 0, y: 6, width: 300, height: 30)).origin.y, 0)
        XCTAssertEqual(clipView.constrainBoundsRect(NSRect(x: 0, y: -8, width: 300, height: 30)).origin.y, 0)

        clipView.isVerticalScrollLocked = false
        XCTAssertEqual(clipView.constrainBoundsRect(NSRect(x: 0, y: 24, width: 300, height: 30)).origin.y, 24)
    }

    @MainActor
    func testFailedMediaPreservesAttachmentAndRetries() {
        let store = MessengerStore()
        store.selectedThreadID = "t-1"
        let sticker = StickerItem(stickerID: "s-1", attachmentID: "a-1", mimeType: "image/webp", width: 120, height: 120, updatedAt: 1000)
        let attachment = MessageAttachment(
            id: sticker.attachmentID,
            kind: "sticker",
            url: "messengernative-media://media/\(sticker.attachmentID)",
            aspectRatio: 1.0,
            title: "Sticker",
            mimeType: "image/webp"
        )
        let optID = "opt_picker_test"
        let optimistic = Message(
            id: optID,
            senderName: "You",
            isOutgoing: true,
            text: "",
            timestampMs: 1000,
            attachments: [attachment],
            deliveryStatus: "sending",
            isOptimistic: true
        )
        store.setMessages([optimistic], for: "t-1")
        store.markMessageAsFailed(id: optID, in: "t-1")
        store.failedMediaPayloadsByMessageID["failed_\(optID)"] = .sticker(item: sticker, threadID: "t-1")

        let failed = store.messagesByThread["t-1"]?.first
        XCTAssertEqual(failed?.id, "failed_\(optID)")
        XCTAssertEqual(failed?.attachments.count, 1)
        XCTAssertEqual(failed?.deliveryStatus, "Failed")

        if let failed {
            store.retryFailedMessage(failed)
        }
        XCTAssertNil(store.failedMediaPayloadsByMessageID["failed_\(optID)"])
        XCTAssertTrue(store.messagesByThread["t-1"]?.isEmpty ?? false)
    }

    @MainActor
    func testOptimisticStickerRemainsVisibleUntilServerSyncsNewSticker() {
        let oldSticker = Message(
            id: "srv-old",
            senderName: "You",
            isOutgoing: true,
            text: "",
            timestampMs: 900,
            attachments: [MessageAttachment(id: "a-old", kind: "sticker", url: "messengernative-media://media/a-old")]
        )
        let newOpt = Message(
            id: "opt_picker_123",
            senderName: "You",
            isOutgoing: true,
            text: "",
            timestampMs: 1000,
            attachments: [MessageAttachment(id: "a-new", kind: "sticker", url: "messengernative-media://media/a-new")],
            deliveryStatus: "sent",
            isOptimistic: true,
            optimisticCreatedAt: Date(),
            optimisticBaselineCount: 1
        )
        // Backend has not persisted the new sticker yet: fetched only contains oldSticker.
        let beforeSync = MessengerStore.mergeLatestPage([oldSticker], with: [oldSticker, newOpt])
        XCTAssertEqual(beforeSync.map(\.id), ["srv-old", "opt_picker_123"])

        // Backend sync arrives with the new sticker: optimistic copy is cleanly replaced.
        let syncedNew = Message(
            id: "srv-new",
            senderName: "You",
            isOutgoing: true,
            text: "",
            timestampMs: 1001,
            attachments: [MessageAttachment(id: "a-new", kind: "sticker", url: "messengernative-media://media/a-new")]
        )
        let afterSync = MessengerStore.mergeLatestPage([oldSticker, syncedNew], with: beforeSync)
        XCTAssertEqual(afterSync.map(\.id), ["srv-old", "srv-new"])
    }
}
