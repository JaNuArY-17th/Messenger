import XCTest
@testable import MessengerNative

@MainActor
final class StoreAndLocalizationTests: XCTestCase {
    func testLocalizationSwitchesBetweenVietnameseAndEnglish() {
        let vi = L10n(language: .vietnamese)
        let en = L10n(language: .english)

        XCTAssertEqual(vi.common.settings, "Cài đặt")
        XCTAssertEqual(en.common.settings, "Settings")
        XCTAssertEqual(vi.muteButton, "Tắt thông báo")
        XCTAssertEqual(en.muteButton, "Mute")
        XCTAssertEqual(vi.loadingMessages, "Đang tải tin nhắn...")
        XCTAssertEqual(en.loadingMessages, "Loading messages...")
        XCTAssertEqual(vi.syncingEncryptedMessages, "Đang đồng bộ tin nhắn mã hóa...")
        XCTAssertEqual(en.syncingEncryptedMessages, "Syncing encrypted messages...")
        XCTAssertEqual(vi.reloadChat, "Tải lại đoạn chat")
        XCTAssertEqual(en.reloadChat, "Reload Chat")
        XCTAssertEqual(vi.generalTitle, "Cài đặt chung")
        XCTAssertEqual(en.generalTitle, "General")
        XCTAssertEqual(vi.startAtLoginLabel, "Khởi động cùng macOS")
        XCTAssertEqual(en.startAtLoginLabel, "Start at login")
        XCTAssertEqual(vi.platformLabel, "Nền tảng")
        XCTAssertEqual(en.platformLabel, "Platform")
    }

    func testMessagePageDecodesOptionalConversationTheme() throws {
        let json = """
        {"messages":[],"hasMoreCached":false,"historyState":"unknown","connectionStatus":"connected",
         "theme":{"wallpaper":"https://scontent.fbcdn.net/chat.png","outgoing":"#abcdef","gradient":["#123456","#abcdef"]}}
        """
        let page = try JSONDecoder().decode(BackendMessagesPage.self, from: Data(json.utf8))
        XCTAssertEqual(page.theme?.wallpaperURL, "https://scontent.fbcdn.net/chat.png")
        XCTAssertEqual(page.theme?.outgoing, "#abcdef")
        XCTAssertEqual(page.theme?.gradient?.count, 2)
        XCTAssertEqual(page.theme?.gradientColors.count, 2)
        XCTAssertNil(page.theme?.color("invalid"))
        XCTAssertNil(page.theme?.contrastingText(on: ["bad"]))
        let other = json.replacingOccurrences(of: "scontent.fbcdn.net", with: "fbcdn.net.example.com")
        let untrusted = try JSONDecoder().decode(BackendMessagesPage.self, from: Data(other.utf8))
        XCTAssertNil(untrusted.theme?.wallpaperURL)

        let extendedJSON = """
        {"messages":[],"hasMoreCached":false,"historyState":"unknown","connectionStatus":"connected",
         "theme":{"themeId":77,"name":"Ocean","appColorMode":"2","outgoing":"#0088ff","hotLike":"#ff3366","deliveryReceipt":"#00aa44","quotedIncoming":"#222222","primaryButton":"#112233","tertiaryText":"#777777","composerSecondaryButton":"#888888","placeholder":"#999999"}}
        """
        let extended = try JSONDecoder().decode(BackendMessagesPage.self, from: Data(extendedJSON.utf8))
        XCTAssertEqual(extended.theme?.themeId, 77)
        XCTAssertEqual(extended.theme?.name, "Ocean")
        XCTAssertEqual(extended.theme?.appColorMode, "2")
        XCTAssertEqual(extended.theme?.hotLike, "#ff3366")
        XCTAssertEqual(extended.theme?.deliveryReceipt, "#00aa44")
        XCTAssertEqual(extended.theme?.quotedIncoming, "#222222")
        XCTAssertEqual(extended.theme?.primaryButton, "#112233")
        XCTAssertEqual(extended.theme?.tertiaryText, "#777777")
        XCTAssertEqual(extended.theme?.composerSecondaryButton, "#888888")
        XCTAssertEqual(extended.theme?.placeholder, "#999999")
    }

    func testRestorePINAcceptsOnlySixASCIIDigits() {
        XCTAssertTrue(MessengerStore.isSixDigitRestorePIN("012345"))
        XCTAssertFalse(MessengerStore.isSixDigitRestorePIN("１２３４５６"))
        XCTAssertFalse(MessengerStore.isSixDigitRestorePIN("١٢٣٤٥٦"))
        XCTAssertFalse(MessengerStore.isSixDigitRestorePIN("12345a"))
        XCTAssertFalse(MessengerStore.isSixDigitRestorePIN("12345"))
    }

    @MainActor
    func testE2EEPinInputNormalizedPINFiltersAndTruncates() {
        XCTAssertEqual(E2EEPinInputView.normalizedPIN("1"), "1")
        XCTAssertEqual(E2EEPinInputView.normalizedPIN("1a2b3c"), "123")
        XCTAssertEqual(E2EEPinInputView.normalizedPIN("１２３456"), "456")
        XCTAssertEqual(E2EEPinInputView.normalizedPIN("123456789"), "123456")
        XCTAssertEqual(E2EEPinInputView.normalizedPIN(""), "")
    }

    func testE2EEOverlayActivatesFromBackendPinRequiredState() {
        let store = MessengerStore()
        XCTAssertFalse(store.isE2EEPinChallengeActive)

        store.encryptedHistoryStatus = BackendHistoryStatus(
            available: true,
            enrolled: false,
            backfillState: "",
            state: "pin_required"
        )
        XCTAssertTrue(store.isE2EEPinChallengeActive)

        store.dismissE2EEPinChallenge()
        XCTAssertFalse(store.isE2EEPinChallengeActive)
        XCTAssertTrue(store.e2eeRestoreAvailable)

        store.isE2EEPinChallengeDismissed = false
        store.encryptedHistoryStatus = BackendHistoryStatus(
            available: true,
            enrolled: true,
            backfillState: "pending",
            state: "enrolled"
        )
        XCTAssertFalse(store.isE2EEPinChallengeActive)
    }

    func testRestoreFailuresNeverDisappearWhenBackendErrorIsEmpty() {
        let enrollmentFailure = MessengerStore.historyRestoreFailureMessage(
            state: "enrollment_failed",
            error: "  "
        )
        XCTAssertTrue(enrollmentFailure.contains("accepted the PIN"))
        XCTAssertTrue(enrollmentFailure.contains("register this device"))

        let deviceRegistrationFailure = MessengerStore.historyRestoreFailureMessage(
            state: "device_registration_failed",
            error: "timed_out"
        )
        XCTAssertTrue(deviceRegistrationFailure.contains("accepted the PIN"))
        XCTAssertTrue(deviceRegistrationFailure.contains("timed out"))

        let backupLoadFailure = MessengerStore.historyRestoreFailureMessage(
            state: "backup_load_failed",
            error: ""
        )
        XCTAssertTrue(backupLoadFailure.contains("encrypted backup"))

        let genericFailure = MessengerStore.historyRestoreFailureMessage(
            state: "restore_failed",
            error: ""
        )
        XCTAssertTrue(genericFailure.contains("did not complete encrypted history restore"))
    }

    func testQueuedFileSendKeepsConversationSelectedAtEnqueueTime() {
        var selectedThreadID = "thread-a"
        let queued = PendingFileSend(
            source: .data(Data([1, 2, 3]), filename: "image.png", mimeType: "image/png"),
            threadID: selectedThreadID
        )

        selectedThreadID = "thread-b"

        XCTAssertEqual(queued.threadID, "thread-a")
        XCTAssertNotEqual(queued.threadID, selectedThreadID)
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

        let store1 = MessengerStore()
        store1.appLanguage = .english
        store1.notificationsEnabled = false
        store1.accentTheme = .emerald

        let store2 = MessengerStore()
        XCTAssertEqual(store2.appLanguage, .english)
        XCTAssertFalse(store2.notificationsEnabled)
        XCTAssertEqual(store2.accentTheme, .emerald)
    }

    func testCustomAccentColorPersistsAndConvertsFormats() {
        let defaults = UserDefaults.standard
        let keys = [
            "messenger.pref.accentTheme",
            "messenger.pref.customAccentHex",
            "messenger.pref.recentAccentColors"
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

        // AccentColorValue parsing and round-trip conversions
        XCTAssertNil(AccentColorValue(hex: "not-a-color"))
        XCTAssertNil(AccentColorValue(hex: "#12345"))
        XCTAssertEqual(AccentColorValue(hex: "#f0a")?.hexString, "#FF00AA")
        XCTAssertEqual(AccentColorValue(hex: "3b82f6")?.hexString, "#3B82F6")

        let sample = AccentColorValue(redInt: 59, greenInt: 130, blueInt: 246)
        XCTAssertEqual(sample.rgb.r, 59)
        XCTAssertEqual(sample.rgb.g, 130)
        XCTAssertEqual(sample.rgb.b, 246)

        let hsv = sample.hsv
        let fromHSV = AccentColorValue(hue: hsv.h, saturation: hsv.s, brightness: hsv.v)
        XCTAssertEqual(fromHSV.hexString, sample.hexString)

        let hsl = sample.hsl
        XCTAssertEqual(hsl.h, 217)
        let fromHSL = AccentColorValue(hslHue: hsl.h, saturation: hsl.s, lightness: hsl.l)
        XCTAssertEqual(fromHSL.rgb.r, 59, accuracy: 2)
        XCTAssertEqual(fromHSL.rgb.g, 130, accuracy: 2)
        XCTAssertEqual(fromHSL.rgb.b, 246, accuracy: 2)

        // Persistence across SettingsService instances
        let service1 = SettingsService()
        service1.accentTheme = .custom(hex: "#8b5cf6")
        XCTAssertEqual(service1.lastCustomAccentHex, "#8B5CF6")
        service1.accentTheme = .emerald
        XCTAssertEqual(service1.lastCustomAccentHex, "#8B5CF6")

        service1.accentTheme = .custom(hex: "#8B5CF6")
        let service2 = SettingsService()
        XCTAssertEqual(service2.accentTheme, .custom(hex: "#8B5CF6"))
        XCTAssertEqual(service2.lastCustomAccentHex, "#8B5CF6")

        // Recent colors deduplication and 8-item cap
        for i in 0..<10 {
            let hex = String(format: "#%02X0000", i * 20)
            service2.recordRecentAccentColor(hex)
        }
        service2.recordRecentAccentColor("#000000")
        XCTAssertEqual(service2.recentAccentColors.count, 8)
        XCTAssertEqual(service2.recentAccentColors.first, "#000000")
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

    func testMessageBubbleViewEquatableIgnoresClosures() {
        let msg1 = ChatMessage(id: "m1", senderName: "A", isOutgoing: false, text: "hello")
        let msg2 = ChatMessage(id: "m1", senderName: "A", isOutgoing: false, text: "hello", reactions: [MessageReaction(emoji: "❤️", count: 1)])
        let l10n = L10n(language: .vietnamese)

        let view1 = MessageBubbleView(
            message: msg1, groupPosition: .single, showSenderLabel: true, maxBubbleWidth: 400,
            incomingAvatarURL: nil, incomingTitle: "A", accentColor: .blue, fontSize: 14, cornerRadius: 18,
            isCompact: false, l10n: l10n, onReply: {}, onReact: { _ in }, onPreviewImage: { _ in }, onOpenAttachment: { _ in }
        )
        let view1Copy = MessageBubbleView(
            message: msg1, groupPosition: .single, showSenderLabel: true, maxBubbleWidth: 400,
            incomingAvatarURL: nil, incomingTitle: "A", accentColor: .blue, fontSize: 14, cornerRadius: 18,
            isCompact: false, l10n: l10n, onReply: {}, onReact: { _ in }, onPreviewImage: { _ in }, onOpenAttachment: { _ in }
        )
        let view2 = MessageBubbleView(
            message: msg2, groupPosition: .single, showSenderLabel: true, maxBubbleWidth: 400,
            incomingAvatarURL: nil, incomingTitle: "A", accentColor: .blue, fontSize: 14, cornerRadius: 18,
            isCompact: false, l10n: l10n, onReply: {}, onReact: { _ in }, onPreviewImage: { _ in }, onOpenAttachment: { _ in }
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

        let store = MessengerStore()
        store.selectedThreadID = "t1"
        let msg = ChatMessage(
            id: "m1", senderName: "A", isOutgoing: false, text: "hi",
            reactions: [MessageReaction(emoji: "😆", count: 2)]
        )
        store.openReactionDetails(for: msg)
        XCTAssertEqual(store.inspectingReactionsForMessage?.id, "m1")

        store.closeReactionDetails()
        XCTAssertNil(store.inspectingReactionsForMessage)
        XCTAssertFalse(store.isLoadingReactionDetails)
        XCTAssertTrue(store.reactionDetails.isEmpty)
    }

    func testChatScrollCoordinatorDurationsAndReset() {
        XCTAssertEqual([0.5, 2, 4, 10].map { ChatScrollCoordinator.seconds(pages: CGFloat($0)) }, [0.18, 0.24, 0.3, 0.36])
        let scroll = ChatScrollCoordinator()
        scroll.phase = .jumpingToLatest
        scroll.userScroll(500, 1300, store: WorkspaceStore())
        XCTAssertFalse(scroll.following)
        scroll.reset()
        XCTAssertTrue(scroll.following)
    }

    func testPerPlatformNotificationPreferencesFilterCorrectly() {
        let service = SettingsService()
        let originalGlobal = service.notificationsEnabled
        let originalDisabled = service.disabledNotificationProviders
        defer {
            service.notificationsEnabled = originalGlobal
            service.disabledNotificationProviders = originalDisabled
        }

        service.notificationsEnabled = true
        service.disabledNotificationProviders = []
        XCTAssertTrue(service.isNotificationsEnabled(for: .messenger))
        XCTAssertTrue(service.isNotificationsEnabled(for: .zalo))
        XCTAssertTrue(NotificationManager.shared.isEnabled(for: .zalo))

        service.setNotificationsEnabled(false, for: .zalo)
        XCTAssertTrue(service.isNotificationsEnabled(for: .messenger))
        XCTAssertFalse(service.isNotificationsEnabled(for: .zalo))
        XCTAssertTrue(NotificationManager.shared.isEnabled(for: .messenger))
        XCTAssertFalse(NotificationManager.shared.isEnabled(for: .zalo))

        service.notificationsEnabled = false
        XCTAssertFalse(service.isNotificationsEnabled(for: .messenger))
        XCTAssertFalse(NotificationManager.shared.isEnabled(for: .messenger))
    }

    func testOverlayOcclusionRegistryBlocksInsideAndAllowsOutside() {
        let registry = OverlayOcclusionRegistry()
        XCTAssertFalse(registry.hasBlockingModal)

        let panelRect = CGRect(x: 100, y: 100, width: 200, height: 120)
        XCTAssertTrue(OverlayOcclusionRegistry.isPoint(CGPoint(x: 150, y: 150), occludedBy: [panelRect], hasModal: false))
        XCTAssertFalse(OverlayOcclusionRegistry.isPoint(CGPoint(x: 50, y: 50), occludedBy: [panelRect], hasModal: false))
        XCTAssertTrue(OverlayOcclusionRegistry.isPoint(CGPoint(x: 50, y: 50), occludedBy: [panelRect], hasModal: true))

        registry.setModalBlocked(true, id: "settings")
        XCTAssertTrue(registry.hasBlockingModal)
        registry.setModalBlocked(false, id: "settings")
        XCTAssertFalse(registry.hasBlockingModal)

        registry.setPanelFrame(panelRect, id: "appActionMenu.root")
        registry.setPanelFrame(CGRect(x: 310, y: 100, width: 150, height: 80), id: "appActionMenu.child")
        XCTAssertEqual(registry.floatingPanelFrames.count, 2)
        registry.removeAllPanels(withPrefix: "appActionMenu.")
        XCTAssertTrue(registry.floatingPanelFrames.isEmpty)
    }
}
