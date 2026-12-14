import XCTest
@testable import MessengerNative

@MainActor
final class StoreAndLocalizationTests: XCTestCase {
    func testMemberAvatarFollowsRunAndStopsAtDifferentIdentity() {
        let store = MessengerStore(autoStart: false)
        store.selectedThreadID = "g"
        let header = ActiveThreadHeader(threadId: "g", href: "/t/g/", title: "Group", isGroup: true)
        let messages = [
            ChatMessage(id: "1", domIndex: 0, senderName: "A", senderID: "a", senderAvatarURL: "avatar-a", isOutgoing: false, text: "hello"),
            ChatMessage(id: "2", domIndex: 1, senderName: "", senderID: "a", isOutgoing: false, text: "again"),
            ChatMessage(id: "3", domIndex: 2, senderName: "A", senderID: "b", isOutgoing: false, text: "other")
        ]
        store.handleBridgePayload(BridgePayload(event: .messages, activeHeader: header, messages: messages))
        XCTAssertEqual(store.activeMessages.map(\.senderAvatarURL), ["avatar-a", "avatar-a", nil])
    }

    func testReplyPreparationBlocksSendAndCancelPreservesDraft() {
        let store = MessengerStore(autoStart: false)
        store.selectedThreadID = "g"
        store.currentDraft = "draft"
        store.startReply(to: ChatMessage(id: "1", domIndex: 0, senderName: "A", isOutgoing: false, text: "hello"))
        store.sendCurrentDraft()
        XCTAssertTrue(store.activeMessages.isEmpty)
        store.cancelReply()
        XCTAssertNil(store.replyingToMessage)
        XCTAssertEqual(store.currentDraft, "draft")
    }

    func testReplyPreparationSurfacesSpecificFailure() async throws {
        let store = MessengerStore(autoStart: false, replyPreparation: { _, _, _ in .targetNotFound })
        store.selectedThreadID = "g"
        let target = ChatMessage(id: "m1", domIndex: 0, senderName: "A", isOutgoing: false, text: "hello")

        store.startReply(to: target)
        for _ in 0..<30 where store.preparingReply {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertFalse(store.preparingReply)
        XCTAssertTrue(store.replyFailed)
        XCTAssertEqual(store.replyFailureStatus, .targetNotFound)
        XCTAssertEqual(store.replyFailureMessage, "Could not find the message to reply to.")
        store.cancelReply()
        XCTAssertNil(store.replyFailureStatus)
    }

    func testLateReplyPreparationDoesNotRestoreStateAfterCancel() async throws {
        let store = MessengerStore(autoStart: false, replyPreparation: { _, _, _ in
            try? await Task.sleep(for: .milliseconds(60))
            return .prepared
        })
        store.selectedThreadID = "g"

        store.startReply(to: ChatMessage(id: "m1", domIndex: 0, senderName: "A", isOutgoing: false, text: "hello"))
        store.cancelReply()
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertNil(store.replyingToMessage)
        XCTAssertFalse(store.preparingReply)
        XCTAssertFalse(store.replyFailed)
        XCTAssertNil(store.replyFailureStatus)
    }

    func testDuplicateThreadIDsDoNotCrashNotifyIfNewUnread() throws {
        let store = MessengerStore(autoStart: false)
        let t1 = ThreadItem(id: "100", href: "/t/100/", title: "Alice", snippet: "Hi", timestampText: "1m", isUnread: true)
        let t1Dup = ThreadItem(id: "100", href: "/t/100/", title: "Alice", snippet: "Hi 2", timestampText: "1m", isUnread: true)
        let t2 = ThreadItem(id: "200", href: "/t/200/", title: "Bob", snippet: "Yo", timestampText: "2m", isUnread: true)

        store.threads = [t1, t1Dup]
        let payloadJSON = """
        {
          "type": "threads",
          "threads": [
            { "id": "100", "href": "/t/100/", "title": "Alice", "snippet": "New", "timestampText": "now", "isUnread": true },
            { "id": "200", "href": "/t/200/", "title": "Bob", "snippet": "Yo", "timestampText": "2m", "isUnread": true }
          ]
        }
        """.data(using: .utf8)!
        let payload = try JSONDecoder().decode(BridgePayload.self, from: payloadJSON)
        store.handleBridgePayload(payload)

        XCTAssertEqual(store.threads.map(\.id), [t1.id, t2.id])
    }

    func testStaleMessagesCachedPerThreadWithoutOverwritingActiveHeader() throws {
        let store = MessengerStore(autoStart: false)
        let target = ThreadItem(id: "222", href: "/t/222/", title: "Target", snippet: "", timestampText: "")
        store.selectThread(target)

        let staleJSON = """
        {
          "type": "messages",
          "activeHeader": { "threadId": "111", "href": "/t/111/", "title": "Old", "subtitle": "", "isE2EE": false },
          "messages": [
            { "id": "m1", "domIndex": 0, "senderName": "Old", "isOutgoing": false, "text": "Stale" }
          ]
        }
        """.data(using: .utf8)!
        let stalePayload = try JSONDecoder().decode(BridgePayload.self, from: staleJSON)
        store.handleBridgePayload(stalePayload)

        XCTAssertEqual(store.messagesByThread["111"]?.map(\.text), ["Stale"])
        XCTAssertNil(store.activeHeader)
        XCTAssertEqual(store.selectedThreadID, "222")
    }

    func testHeaderlessMessageSnapshotsAreCachedByRouteThreadForPeopleAndGroups() throws {
        let store = MessengerStore(autoStart: false)
        for (threadID, messageID) in [("111", "person-message"), ("222", "group-message")] {
            store.selectedThreadID = threadID
            let json = """
            {
              "type": "messages",
              "protocolVersion": 1,
              "threadID": "\(threadID)",
              "messages": [
                { "id": "\(messageID)", "domIndex": 0, "senderName": "Member", "isOutgoing": false, "text": "synced" }
              ]
            }
            """.data(using: .utf8)!
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
            store.handleBridgePayload(try BridgeCodec.decodePayload(from: object))
            XCTAssertEqual(store.activeMessages.map(\.id), [messageID])
        }
    }

    func testIncomingURLRequiresConfirmationBeforeImport() {
        let store = MessengerStore(autoStart: false)
        let raw = "c_user=123456; xs=secret_token"
        let b64 = Data(raw.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = URL(string: "messengernative://import?data=\(b64)")!

        XCTAssertTrue(store.stageIncomingURLForConfirmation(url))
        XCTAssertEqual(store.pendingCookieImportRaw, raw)
        XCTAssertFalse(store.isSubmittingAuth)

        store.cancelPendingCookieImport()
        XCTAssertNil(store.pendingCookieImportRaw)
    }

    func testLocalizationSwitchesBetweenVietnameseAndEnglish() {
        let vi = L10n(language: .vietnamese)
        let en = L10n(language: .english)

        XCTAssertEqual(vi.settings, "Cài đặt")
        XCTAssertEqual(en.settings, "Settings")
        XCTAssertEqual(vi.muteButton, "Tắt thông báo")
        XCTAssertEqual(en.muteButton, "Mute")
        XCTAssertEqual(vi.loadingMessages, "Đang tải tin nhắn...")
        XCTAssertEqual(en.loadingMessages, "Loading messages...")
        XCTAssertEqual(vi.syncingEncryptedMessages, "Đang đồng bộ tin nhắn mã hóa...")
        XCTAssertEqual(en.syncingEncryptedMessages, "Syncing encrypted messages...")
        XCTAssertEqual(vi.reloadChat, "Tải lại đoạn chat")
        XCTAssertEqual(en.reloadChat, "Reload Chat")
    }

    func testUncachedE2EEThreadAutoRecoversAndResetsToIdleWhenMessagesArrive() async throws {
        let timings = ThreadLoadTimings(
            initialWait: .milliseconds(25),
            nudgeWait: .milliseconds(25),
            recoveryWait: .milliseconds(150),
            reloadCooldown: 30
        )
        let store = MessengerStore(autoStart: false, threadLoadTimings: timings)
        var reloadedHrefs: [String] = []
        store.onHardReloadThread = { href in reloadedHrefs.append(href) }
        store.onForceSync = {}

        let thread = ThreadItem(
            id: "6683743661722747",
            href: "/e2ee/t/6683743661722747/",
            title: "Hoàng Dương",
            snippet: "",
            timestampText: "",
            isUnread: true,
            isE2EE: true
        )
        store.threads = [thread]
        store.selectThread(thread)

        XCTAssertEqual(store.threadLoadState, .loading(threadID: thread.id))
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(reloadedHrefs, ["/e2ee/t/6683743661722747/"])
        XCTAssertEqual(store.threadLoadState, .recovering(threadID: thread.id))

        let header = ActiveThreadHeader(
            threadId: thread.id,
            href: thread.href,
            title: thread.title,
            subtitle: "End-to-end encrypted",
            isE2EE: true
        )
        let message = ChatMessage(
            id: "m-e2ee-1",
            domIndex: 0,
            senderName: "Hoàng Dương",
            isOutgoing: false,
            text: "Hello!"
        )
        store.handleBridgePayload(BridgePayload(event: .messages, activeHeader: header, threadID: thread.id, messages: [message]))
        XCTAssertEqual(store.threadLoadState, .idle)
        XCTAssertEqual(store.activeMessages.map(\.id), ["m-e2ee-1"])
    }

    func testEmptyThreadCooldownPreventsDuplicateReloadAndManualRetryBypassesCooldown() async throws {
        let timings = ThreadLoadTimings(
            initialWait: .milliseconds(20),
            nudgeWait: .milliseconds(20),
            recoveryWait: .milliseconds(60),
            reloadCooldown: 60
        )
        let store = MessengerStore(autoStart: false, threadLoadTimings: timings)
        var reloadedHrefs: [String] = []
        store.onHardReloadThread = { href in reloadedHrefs.append(href) }
        store.onForceSync = {}

        let thread = ThreadItem(
            id: "7679953272116220",
            href: "/e2ee/t/7679953272116220/",
            title: "Hưng",
            snippet: "",
            timestampText: "",
            isUnread: true,
            isE2EE: true
        )
        store.threads = [thread]
        store.selectThread(thread)

        try await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(reloadedHrefs, ["/e2ee/t/7679953272116220/"])
        XCTAssertEqual(store.threadLoadState, .emptyTimeout(threadID: thread.id))

        // Re-selecting within cooldown must not trigger another automatic hard reload
        store.selectThread(thread)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(reloadedHrefs.count, 1)
        XCTAssertEqual(store.threadLoadState, .emptyTimeout(threadID: thread.id))

        // Manual retry bypasses cooldown
        store.retryActiveThreadLoad()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(reloadedHrefs.count, 2)
    }

    func testSwitchingThreadsCancelsPreviousRecoveryTask() async throws {
        let timings = ThreadLoadTimings(
            initialWait: .milliseconds(40),
            nudgeWait: .milliseconds(40),
            recoveryWait: .milliseconds(100),
            reloadCooldown: 30
        )
        let store = MessengerStore(autoStart: false, threadLoadTimings: timings)
        var reloadedHrefs: [String] = []
        store.onHardReloadThread = { href in reloadedHrefs.append(href) }
        store.onForceSync = {}

        let threadA = ThreadItem(id: "aaa", href: "/e2ee/t/aaa/", title: "A", snippet: "", timestampText: "", isE2EE: true)
        let threadB = ThreadItem(id: "bbb", href: "/t/bbb/", title: "B", snippet: "Hi", timestampText: "1m", isE2EE: false)
        store.threads = [threadA, threadB]
        store.handleBridgePayload(BridgePayload(
            event: .messages,
            threadID: "bbb",
            messages: [ChatMessage(id: "m-b", domIndex: 0, senderName: "B", isOutgoing: false, text: "Hi")]
        ))

        store.selectThread(threadA)
        XCTAssertEqual(store.threadLoadState, .loading(threadID: "aaa"))
        store.selectThread(threadB)
        XCTAssertEqual(store.threadLoadState, .idle)

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertTrue(reloadedHrefs.isEmpty)
        XCTAssertEqual(store.threadLoadState, .idle)
    }

    func testPreferencesPersistAcrossStoreInstances() {
        let defaults = UserDefaults.standard
        let keys = [
            "messenger.pref.appLanguage",
            "messenger.pref.notificationsEnabled",
            "messenger.pref.accentTheme"
        ]
        let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (key, value) in saved {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        let store1 = MessengerStore(autoStart: false)
        store1.appLanguage = .english
        store1.notificationsEnabled = false
        store1.accentTheme = .emerald

        let store2 = MessengerStore(autoStart: false)
        XCTAssertEqual(store2.appLanguage, .english)
        XCTAssertFalse(store2.notificationsEnabled)
        XCTAssertEqual(store2.accentTheme, .emerald)
    }

    func testFolderSwitchSetsAndClearsThreadLoadingState() {
        let store = MessengerStore(autoStart: false)
        XCTAssertTrue(store.isLoadingThreads)

        let t1 = ThreadItem(id: "100", href: "/t/100/", title: "Alice", snippet: "Hi", timestampText: "1m")
        store.handleBridgePayload(BridgePayload(event: .threads, threads: [t1]))
        XCTAssertFalse(store.isLoadingThreads)
        XCTAssertEqual(store.threads.count, 1)

        store.switchFolder(.marketplace)
        XCTAssertTrue(store.isLoadingThreads)
        XCTAssertTrue(store.threads.isEmpty)

        store.handleBridgePayload(BridgePayload(event: .threads, threads: []))
        XCTAssertFalse(store.isLoadingThreads)
    }

    func testRemoteSearchSetsAndClearsSearchingState() {
        let store = MessengerStore(autoStart: false)
        XCTAssertFalse(store.isSearchingRemote)

        store.searchQuery = "a"
        store.triggerRemoteSearch()
        XCTAssertFalse(store.isSearchingRemote)

        store.searchQuery = "alice"
        store.triggerRemoteSearch()
        XCTAssertTrue(store.isSearchingRemote)

        store.handleBridgePayload(BridgePayload(event: .searchResults, searchResults: [
            RemoteSearchResult(index: 0, title: "Alice", avatarURL: nil)
        ]))
        XCTAssertFalse(store.isSearchingRemote)
        XCTAssertEqual(store.remoteSearchResults.count, 1)

        store.searchQuery = "bob"
        store.triggerRemoteSearch()
        XCTAssertTrue(store.isSearchingRemote)

        store.searchQuery = ""
        store.triggerRemoteSearch()
        XCTAssertFalse(store.isSearchingRemote)
    }

    func testReactionSummaryCapsTopThreeAndComputesTotalCount() {
        let single = ReactionSummary.summarize([
            MessageReaction(emoji: "👍", count: 1)
        ])
        XCTAssertEqual(single.displayedEmojis, ["👍"])
        XCTAssertEqual(single.totalCount, 1)

        let multiple = ReactionSummary.summarize([
            MessageReaction(emoji: "😢", count: 1),
            MessageReaction(emoji: "❤️", count: 4),
            MessageReaction(emoji: "👍", count: 2),
            MessageReaction(emoji: "😆", count: 3)
        ])
        XCTAssertEqual(multiple.displayedEmojis, ["❤️", "😆", "👍"])
        XCTAssertEqual(multiple.totalCount, 10)
    }

    func testReactionSummaryNormalizesVariationSelectors() {
        XCTAssertEqual(ReactionSummary.normalizeEmoji("❤️"), ReactionSummary.normalizeEmoji("❤"))
        let deduped = ReactionSummary.summarize([
            MessageReaction(emoji: "❤️", count: 2),
            MessageReaction(emoji: "❤", count: 1)
        ])
        XCTAssertEqual(deduped.displayedEmojis.count, 1)
        XCTAssertEqual(deduped.totalCount, 3)
    }

    func testSlidingRenderWindowExpandsFromRAMCacheBeforeEngine() {
        let store = MessengerStore(autoStart: false)
        store.selectedThreadID = "t1"
        let header = ActiveThreadHeader(threadId: "t1", href: "/t/t1/", title: "Alice", isGroup: false)
        let messages = (0..<150).map { idx in
            ChatMessage(id: "m_\(idx)", domIndex: idx, senderName: "Alice", isOutgoing: idx % 2 == 1, text: "msg \(idx)")
        }
        store.handleBridgePayload(BridgePayload(event: .messages, activeHeader: header, messages: messages))

        XCTAssertEqual(store.activeMessages.count, 150)
        XCTAssertEqual(store.renderedMessages.count, 80)
        XCTAssertEqual(store.renderedMessages.first?.id, "m_70")
        XCTAssertEqual(store.renderedMessageGrouping.count, 80)
        XCTAssertTrue(store.hasHiddenCachedOlderMessages)

        // Expanding from RAM cache should be synchronous without setting isLoadingOlderMessages
        store.loadOlderMessages()
        XCTAssertFalse(store.isLoadingOlderMessages)
        XCTAssertEqual(store.renderedMessages.count, 140)
        XCTAssertEqual(store.renderedMessages.first?.id, "m_10")

        store.loadOlderMessages()
        XCTAssertFalse(store.isLoadingOlderMessages)
        XCTAssertEqual(store.renderedMessages.count, 150)
        XCTAssertFalse(store.hasHiddenCachedOlderMessages)
    }

    func testMessageBubbleViewEquatableIgnoresClosures() {
        let msg1 = ChatMessage(id: "m1", domIndex: 0, senderName: "A", isOutgoing: false, text: "hello")
        let msg2 = ChatMessage(id: "m1", domIndex: 0, senderName: "A", isOutgoing: false, text: "hello", reactions: [MessageReaction(emoji: "❤️", count: 1)])
        let l10n = L10n(language: .vietnamese)

        let view1 = MessageBubbleView(
            message: msg1, groupPosition: .single, showSenderLabel: true, maxBubbleWidth: 400,
            incomingAvatarURL: nil, incomingTitle: "A", accentColor: .blue, fontSize: 14, cornerRadius: 18,
            isCompact: false, l10n: l10n, onReply: {}, onReact: { _ in }, onPreviewImage: { _ in }
        )
        let view1Copy = MessageBubbleView(
            message: msg1, groupPosition: .single, showSenderLabel: true, maxBubbleWidth: 400,
            incomingAvatarURL: nil, incomingTitle: "A", accentColor: .blue, fontSize: 14, cornerRadius: 18,
            isCompact: false, l10n: l10n, onReply: {}, onReact: { _ in }, onPreviewImage: { _ in }
        )
        let view2 = MessageBubbleView(
            message: msg2, groupPosition: .single, showSenderLabel: true, maxBubbleWidth: 400,
            incomingAvatarURL: nil, incomingTitle: "A", accentColor: .blue, fontSize: 14, cornerRadius: 18,
            isCompact: false, l10n: l10n, onReply: {}, onReact: { _ in }, onPreviewImage: { _ in }
        )

        XCTAssertEqual(view1, view1Copy)
        XCTAssertNotEqual(view1, view2)
    }

    func testThreadRowViewEquatableAndEmojiCatalogParsing() {
        let t1 = ThreadItem(id: "1", href: "/t/1/", title: "Alice", snippet: "Hi", timestampText: "1m")
        let rowA = ThreadRowView(thread: t1, isSelected: false, accentColor: .blue, isCompact: false)
        let rowB = ThreadRowView(thread: t1, isSelected: false, accentColor: .blue, isCompact: false)
        let rowSelected = ThreadRowView(thread: t1, isSelected: true, accentColor: .blue, isCompact: false)
        XCTAssertEqual(rowA, rowB)
        XCTAssertNotEqual(rowA, rowSelected)

        let sample = """
        # group: Smileys & Emotion
        1F600 ; fully-qualified # 😀 E1.0 grinning face
        1F603 ; minimally-qualified # 😃 E0.6 grinning face with big eyes
        # group: Unknown Group
        1F000 ; fully-qualified # 🀀 E1.0 mahjong
        """
        let parsed = EmojiCatalog.parseGroupedEntries(from: sample)
        XCTAssertEqual(parsed["Smileys & Emotion"]?.count, 1)
        XCTAssertEqual(parsed["Smileys & Emotion"]?.first?.emoji, "😀")
        XCTAssertEqual(parsed["Smileys & Emotion"]?.first?.name, "E1.0 grinning face")
        XCTAssertNil(parsed["Unknown Group"])
    }

    func testReactionDetailsModelDecodingAndStoreLifecycle() throws {
        let json = """
        [
          {
            "id": "0_Nguyen_😆",
            "reactorName": "Nguyễn Đắc Chung",
            "avatarURL": "https://example.com/a.jpg",
            "emoji": "😆",
            "subtitle": "Nhấp để xem trang cá nhân",
            "profileHref": "/profile.php?id=1",
            "canRemove": false
          }
        ]
        """
        let details = try JSONDecoder().decode([MessageReactionDetail].self, from: Data(json.utf8))
        XCTAssertEqual(details.count, 1)
        XCTAssertEqual(details[0].reactorName, "Nguyễn Đắc Chung")
        XCTAssertEqual(details[0].emoji, "😆")
        XCTAssertFalse(details[0].canRemove)

        let store = MessengerStore(autoStart: false)
        store.selectedThreadID = "t1"
        let msg = ChatMessage(
            id: "m1", domIndex: 0, senderName: "A", isOutgoing: false, text: "hi",
            reactions: [MessageReaction(emoji: "😆", count: 2)]
        )
        store.openReactionDetails(for: msg)
        XCTAssertEqual(store.inspectingReactionsForMessage?.id, "m1")
        XCTAssertTrue(store.isLoadingReactionDetails)

        store.closeReactionDetails()
        XCTAssertNil(store.inspectingReactionsForMessage)
        XCTAssertFalse(store.isLoadingReactionDetails)
        XCTAssertTrue(store.reactionDetails.isEmpty)
    }
}
