import Foundation
import Testing
@testable import MessengerNative

struct TelegramIntegrationTests {
    @Test func identityAndCapabilities() {
        #expect(MessagingProviderID.telegram.rawValue == "telegram")
        #expect(MessagingProviderID.telegram.title == "Telegram")
        #expect(MessagingProviderID.allCases.contains(.telegram))

        let caps = MessagingCapabilities.telegram
        #expect(caps.contains(.channels))
        #expect(caps.contains(.forumTopics))
        #expect(caps.contains(.chatFolders))
        #expect(caps.contains(.scheduledMessages))
        #expect(caps.contains(.silentMessages))
        #expect(caps.contains(.spoilers))
        #expect(caps.contains(.videoNotes))
        #expect(caps.contains(.savedMessages))
        #expect(caps.contains(.botCommands))
        #expect(caps.contains(.autoDeleteTimer))
        #expect(caps.contains(.quizPolls))
        #expect(caps.contains(.channelComments))
        #expect(caps.contains(.customEmoji))
        #expect(caps.contains(.forwardPrivacy))
    }

    @Test func cookieImportAndDraftRejectTelegram() {
        #expect(DefaultBrowserCookieImportService.siteName(for: .telegram) == nil)
        #expect(DefaultBrowserCookieImportService.siteURL(for: .telegram) == nil)
    }

    @Test func decodeTelegramStatus() throws {
        let json = """
        {
          "authenticated": true,
          "connected": true,
          "connectionState": "ready",
          "accountId": "12345",
          "username": "alice",
          "displayName": "Alice",
          "phone": "+1234567890",
          "isPremium": true,
          "hasApiCredentials": true,
          "authStep": "connected",
          "revision": 42
        }
        """
        let status = try JSONDecoder().decode(TelegramStatus.self, from: Data(json.utf8))
        #expect(status.authenticated)
        #expect(status.connected)
        #expect(status.accountId == "12345")
        #expect(status.isPremium == true)
        #expect(status.revision == 42)
        #expect(status.profile?.name == "Alice")
        #expect(status.profile?.username == "alice")
    }

    @Test func decodeInboxAndMessageMapping() throws {
        let inboxJSON = """
        {
          "threads": [{
            "id": "-1001",
            "title": "Swift News",
            "type": "channel",
            "username": "swiftnews",
            "isVerified": true,
            "isBroadcast": true,
            "isForum": false,
            "unreadCount": 3,
            "memberCount": 12000,
            "lastMessagePreview": "Swift 6.1 released",
            "lastMessageTimestamp": 1735380000
          }],
          "folders": [{
            "id": 2,
            "title": "Work",
            "emoji": "💼",
            "includeGroups": true,
            "excludeArchived": true
          }],
          "hasMore": false,
          "revision": 7
        }
        """
        let page = try JSONDecoder().decode(TelegramInboxPage.self, from: Data(inboxJSON.utf8))
        #expect(page.threads.count == 1)
        let thread = page.threads[0]
        #expect(thread.isChannel)
        #expect(thread.conversation.href == "https://t.me/swiftnews")
        #expect(thread.conversation.unreadCount == 3)
        #expect(page.folders?.first?.title == "Work")
        #expect(page.folders?.first?.emoji == "💼")
        #expect(page.folders?.first?.includeGroups == true)

        let msgJSON = """
        {
          "id": 99,
          "threadId": "-1001",
          "senderId": "42",
          "senderName": "Bob",
          "isOutgoing": false,
          "timestamp": 1735380100,
          "text": "Spoiler ahead",
          "replyToId": 98,
          "isSilent": true,
          "hasSpoiler": true,
          "viewCount": 540,
          "poll": {
            "id": "p1",
            "question": "Best language?",
            "isQuiz": true,
            "isAnonymous": true,
            "totalVoters": 10,
            "options": [
              { "text": "Swift", "voters": 7, "chosen": true, "correct": true },
              { "text": "Go", "voters": 3 }
            ]
          }
        }
        """
        let msg = try JSONDecoder().decode(TelegramMessage.self, from: Data(msgJSON.utf8))
        #expect(msg.id == "99")
        #expect(msg.replyToId == "98")
        #expect(msg.hasSpoiler == true)
        #expect(msg.isSilent == true)
        #expect(msg.viewCount == 540)
        #expect(msg.poll?.isQuiz == true)
        #expect(msg.poll?.totalVoters == 10)
        #expect(msg.message.poll?.options.count == 2)
        #expect(msg.message.poll?.options.first?.voteCount == 7)
        #expect(msg.message.poll?.options.first?.voted == true)
    }

    @Test func decodeWrapperResponsesAndInt64IDs() throws {
        let folders = try JSONDecoder().decode(TelegramFoldersResponse.self, from: Data(#"{"folders":[{"id":1,"title":"News","emoji":"📰"}]}"#.utf8))
        #expect(folders.folders.first?.emoji == "📰")

        let members = try JSONDecoder().decode(TelegramMembersResponse.self, from: Data(#"{"members":[{"id":"u1","name":"Alice","role":"admin"}]}"#.utf8))
        #expect(members.members.first?.participant.isAdmin == true)

        let stickers = try JSONDecoder().decode(TelegramStickersResponse.self, from: Data(#"{"packs":[{"id":"s1","title":"Cats","stickers":[{"id":"i1","emoji":"🐱"}]}]}"#.utf8))
        #expect(stickers.packs.first?.stickers.count == 1)

        let topics = try JSONDecoder().decode(TelegramTopicsResponse.self, from: Data(#"{"topics":[{"id":7,"title":"General"}]}"#.utf8))
        #expect(topics.topics.first?.id == 7)

        let scheduled = try JSONDecoder().decode(TelegramScheduledResponse.self, from: Data(#"{"messages":[{"id":555,"threadId":"-1001","text":"Later","scheduleDate":1735400000}]}"#.utf8))
        #expect(scheduled.messages.first?.id == "555")

        let commands = try JSONDecoder().decode(TelegramBotCommandsResponse.self, from: Data(#"{"commands":[{"command":"start","description":"Begin"}]}"#.utf8))
        #expect(commands.commands.first?.command == "start")

        let page = try JSONDecoder().decode(TelegramMessagePage.self, from: Data(#"{"messages":[],"hasMore":true,"nextBeforeId":42}"#.utf8))
        #expect(page.nextBeforeId == "42")
    }

    @Test func decodeVoiceWaveformBase64AndCallbackResponse() throws {
        let msgJSON = """
        {
          "id": 101,
          "threadId": "42",
          "senderId": "42",
          "senderName": "Voice User",
          "isOutgoing": false,
          "timestamp": 1735380200,
          "text": "",
          "media": {
            "kind": "voice",
            "mimeType": "audio/ogg",
            "duration": 4.2,
            "waveform": "AQIECBA="
          }
        }
        """
        let msg = try JSONDecoder().decode(TelegramMessage.self, from: Data(msgJSON.utf8))
        #expect(msg.media?.waveform == Data([1, 2, 4, 8, 16]))

        let cbJSON = #"{"message":"Done","alert":true,"url":"https://t.me/bot","cacheTime":30}"#
        let cb = try JSONDecoder().decode(TelegramCallbackResponse.self, from: Data(cbJSON.utf8))
        #expect(cb.message == "Done")
        #expect(cb.alert == true)
        #expect(cb.cacheTime == 30)
    }

    @Test func telegramAPIDoesNotInheritSharedAccountID() async {
        await MainActor.run {
            let previous = BackendProcess.shared.activeAccountID
            defer { BackendProcess.shared.setActiveAccountID(previous) }
            BackendProcess.shared.setActiveAccountID("messenger-secret-account")
            let api = TelegramAPI(path: "/tmp/nonexistent-tg.sock", account: nil)
            #expect(api.client.accountID == nil)
        }
    }

    @Test func telegramStoreResetAndTopicCacheIsolation() async {
        await MainActor.run {
            let store = TelegramStore()
            let keyGeneral = TelegramTopicKey(threadId: "-1001", topicId: nil)
            let keyTopic = TelegramTopicKey(threadId: "-1001", topicId: 7)
            store.messageCache[keyGeneral] = [Message(id: "1", senderName: "A", isOutgoing: false, text: "general")]
            store.messageCache[keyTopic] = [Message(id: "2", senderName: "B", isOutgoing: false, text: "topic")]
            store.selectedThreadID = "-1001"
            store.selectedTopicID = nil
            #expect(store.renderedMessages.map(\.text) == ["general"])
            store.selectedTopicID = 7
            #expect(store.renderedMessages.map(\.text) == ["topic"])

            store.account = "12345"
            store.pinnedSet = ["-1001"]
            store.currentDraft = "keep me"
            store.sendWithSpoiler = true
            store.sendSilent = true
            store.resetAccountState()

            #expect(store.account == nil)
            #expect(store.messageCache.isEmpty)
            #expect(store.pinnedSet.isEmpty)
            #expect(store.currentDraft.isEmpty)
            #expect(store.sendWithSpoiler == false)
            #expect(store.sendSilent == false)
            #expect(store.selectedTopicID == nil)
        }
    }

    @Test func telegramAPIEndpointsBuildCleanly() async {
        let api = await MainActor.run { TelegramAPI(path: "/tmp/nonexistent-tg.sock", account: "12345") }
        #expect(api.mediaURL(threadId: "-1001", messageId: "99") == "/v1/telegram/threads/-1001/media/99")
    }

    @Test func stablePollIDUniquenessAndTopicDraftIsolation() async {
        #expect(stablePollID(for: "10:Best?") != stablePollID(for: "11:Best?"))

        await MainActor.run {
            let store = TelegramStore()
            let generalKey = TelegramTopicKey(threadId: "-1001", topicId: nil)
            let topicKey = TelegramTopicKey(threadId: "-1001", topicId: 7)
            store.selectedThreadID = "-1001"
            store.selectedTopicID = nil
            store.currentDraft = "general draft"
            store.selectedTopicID = 7
            store.currentDraft = "topic 7 draft"
            #expect(store.drafts[generalKey] == "general draft")
            #expect(store.drafts[topicKey] == "topic 7 draft")
        }
    }

    @MainActor @Test func qrExpiresAtAndRateLimitErrorFormatting() throws {
        let json = """
        {
          "authenticated": false,
          "connected": false,
          "hasApiCredentials": true,
          "authStep": "awaiting_qr",
          "qrUrl": "tg://login?token=abc",
          "qrExpiresAt": 1735390000,
          "revision": 3
        }
        """
        let status = try JSONDecoder().decode(TelegramStatus.self, from: Data(json.utf8))
        #expect(status.qrExpiresAt == 1735390000)

        let rateMsg = TelegramStore.formattedError(BackendTransportError.httpFailure(429, "Retry after 12s"))
        #expect(rateMsg.contains("Rate limited"))
    }

    @Test func avatarURLNormalizationAndModelMappings() throws {
        let normalized = TelegramMediaLoader.normalizedURLString("/v1/telegram/avatars/-10012345?v=98765")
        #expect(normalized == "messengernative-telegram://avatar?peer=-10012345&v=98765")
        let target = normalized.flatMap(URL.init(string:)).flatMap(TelegramMediaLoader.extractAvatarTarget(from:))
        #expect(target?.peerID == "-10012345")
        #expect(target?.photoID == "98765")
        #expect(TelegramMediaLoader.normalizedURLString("") == nil)
        #expect(TelegramMediaLoader.normalizedURLString(nil) == nil)
        #expect(TelegramMediaLoader.normalizedURLString("/v1/telegram/avatars/42") == "messengernative-telegram://avatar?peer=42")

        let statusJSON = """
        {
          "authenticated": true,
          "connected": true,
          "accountId": "42",
          "displayName": "Long Nguyen",
          "avatarUrl": "/v1/telegram/avatars/42?v=111",
          "hasApiCredentials": true,
          "authStep": "connected",
          "revision": 5
        }
        """
        let status = try JSONDecoder().decode(TelegramStatus.self, from: Data(statusJSON.utf8))
        #expect(status.profile?.avatarURL == "messengernative-telegram://avatar?peer=42&v=111")

        let msgJSON = """
        {
          "id": 9,
          "threadId": "-1001",
          "senderId": "77",
          "senderName": "Get UI8 Files",
          "senderAvatarUrl": "/v1/telegram/avatars/77?v=222",
          "isOutgoing": false,
          "timestamp": 1735390000,
          "text": "Hi"
        }
        """
        let msg = try JSONDecoder().decode(TelegramMessage.self, from: Data(msgJSON.utf8))
        #expect(msg.message.senderAvatarURL == "messengernative-telegram://avatar?peer=77&v=222")
    }
}
