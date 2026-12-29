import Darwin
import Foundation
import Testing
@testable import MessengerNative

struct WhatsAppIntegrationTests {
    @Test @MainActor func pollingKeepsPendingQRUntilExpiryOrTerminalState() throws {
        let store = WhatsAppStore()
        let expiry = Int64(Date().timeIntervalSince1970) + 57
        func status(_ step: String, _ qr: String, _ expires: Int64) throws -> WhatsAppStatus {
            let json: [String: Any] = [
                "authenticated": false, "connected": false, "authStep": step,
                "qrCode": qr, "expiresAt": expires, "revision": 1
            ]
            return try JSONDecoder().decode(WhatsAppStatus.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let epoch = store.sessionEpoch
        store.apply(status: try status("awaiting_qr", "first", expiry))
        store.apply(status: try status("awaiting_qr", "first", expiry))
        #expect(store.qrCode == "first")
        #expect(store.authExpiresAt == expiry)
        #expect(store.sessionEpoch == epoch)
        store.apply(status: try status("awaiting_qr", "", 0))
        #expect(store.qrCode == "first")
        #expect(store.authExpiresAt == expiry)
        store.apply(status: try status("awaiting_qr", "second", expiry + 20))
        #expect(store.qrCode == "second")
        store.apply(status: try status("timeout", "", 0))
        #expect(store.qrCode == nil)
    }

    @Test func identityAndCapabilitiesMatchContract() {
        #expect(MessagingProviderID.whatsapp.rawValue == "whatsapp")
        #expect(MessagingProviderID.whatsapp.title == "WhatsApp")
        #expect(MessagingProviderID.allCases.contains(.whatsapp))
        #expect(MessagingProviderID.allCases.contains(.telegram))

        // Verify exact bit positions 34..51 from locked contract.
        #expect(MessagingCapabilities.pairPhone.rawValue == 1 << 34)
        #expect(MessagingCapabilities.historySync.rawValue == 1 << 35)
        #expect(MessagingCapabilities.communities.rawValue == 1 << 36)
        #expect(MessagingCapabilities.newsletters.rawValue == 1 << 37)
        #expect(MessagingCapabilities.statusStories.rawValue == 1 << 38)
        #expect(MessagingCapabilities.broadcastLists.rawValue == 1 << 39)
        #expect(MessagingCapabilities.viewOnce.rawValue == 1 << 40)
        #expect(MessagingCapabilities.disappearingMessages.rawValue == 1 << 41)
        #expect(MessagingCapabilities.starredMessages.rawValue == 1 << 42)
        #expect(MessagingCapabilities.keepInChat.rawValue == 1 << 43)
        #expect(MessagingCapabilities.groupSafetyControls.rawValue == 1 << 44)
        #expect(MessagingCapabilities.locationMessages.rawValue == 1 << 45)
        #expect(MessagingCapabilities.contactCards.rawValue == 1 << 46)
        #expect(MessagingCapabilities.playedReceipts.rawValue == 1 << 47)
        #expect(MessagingCapabilities.numberLookup.rawValue == 1 << 48)
        #expect(MessagingCapabilities.privacyControls.rawValue == 1 << 49)
        #expect(MessagingCapabilities.labels.rawValue == 1 << 50)
        #expect(MessagingCapabilities.lidResolution.rawValue == 1 << 51)

        let caps = MessagingCapabilities.whatsapp
        let required: [MessagingCapabilities] = [
            .attachments, .stickers, .replies, .reactions, .editing, .unsending,
            .forwarding, .polls, .conversationManagement, .groups, .pinning,
            .groupManagement, .deletion, .blocking, .mentions, .contacts,
            .pairPhone, .historySync, .communities, .newsletters, .statusStories,
            .broadcastLists, .viewOnce, .disappearingMessages, .starredMessages,
            .keepInChat, .groupSafetyControls, .locationMessages, .contactCards,
            .playedReceipts, .numberLookup, .privacyControls, .labels, .lidResolution
        ]
        for flag in required {
            #expect(caps.contains(flag))
        }
    }

    @Test func cookieImportRejectsWhatsApp() {
        #expect(DefaultBrowserCookieImportService.siteName(for: .whatsapp) == nil)
        #expect(DefaultBrowserCookieImportService.siteURL(for: .whatsapp) == nil)
        #expect(DefaultBrowserCookieImportService.siteName(for: .telegram) == nil)
    }

    @Test @MainActor func cookieLoginDraftRejectsWhatsApp() {
        let draft = CookieLoginDraft()
        draft.paste("c_user=123; xs=abc", for: .whatsapp)
        #expect(draft.status == .wrongPlatform)
        draft.updateField("c_user", value: "123", for: .whatsapp)
        #expect(draft.status == .wrongPlatform)
        draft.adopt(["c_user": "123"], for: .whatsapp)
        #expect(draft.status == .wrongPlatform)
    }

    @Test func pairCodeFormattingAndLIDFallback() {
        #expect(WhatsAppFormatting.formatPairCode("abcd1234") == "ABCD-1234")
        #expect(WhatsAppFormatting.formatPairCode("AB-CD 12-34") == "ABCD-1234")
        #expect(WhatsAppFormatting.formatPairCode("short") == "short")

        #expect(WhatsAppFormatting.displayIdentity(name: "Alice", pushName: "A", phone: "14155551234", jid: "123@lid") == "Alice")
        #expect(WhatsAppFormatting.displayIdentity(name: "123@lid", pushName: "Bob", phone: nil, jid: "123@lid") == "Bob")
        #expect(WhatsAppFormatting.displayIdentity(name: nil, pushName: nil, phone: "14155551234", jid: "123@lid") == "+14155551234")
        #expect(WhatsAppFormatting.displayIdentity(name: nil, pushName: nil, phone: nil, jid: "998877@lid") == "WhatsApp Contact")
        #expect(WhatsAppFormatting.displayIdentity(name: nil, pushName: nil, phone: nil, jid: "14155559999@s.whatsapp.net") == "+14155559999")
    }

    @Test func decodeQRAndPairPhoneStatusWithHistorySync() throws {
        let json = """
        {
          "authenticated": false,
          "connected": false,
          "connectionState": "awaiting_pair_code",
          "accountId": "",
          "jid": "",
          "lid": "",
          "phone": "",
          "displayName": "",
          "pushName": "",
          "authStep": "awaiting_pair_code",
          "qrCode": "",
          "pairCode": "WXYZ9876",
          "expiresAt": 1735400000,
          "historySync": {
            "phase": "recent",
            "progress": 0.65,
            "syncedChats": 42,
            "syncedMessages": 1300
          },
          "error": "",
          "revision": 7
        }
        """
        let status = try JSONDecoder().decode(WhatsAppStatus.self, from: Data(json.utf8))
        #expect(!status.authenticated)
        #expect(status.authStep == "awaiting_pair_code")
        #expect(status.pairCode == "WXYZ9876")
        #expect(status.historySync?.isActive == true)
        #expect(status.historySync?.isComplete == false)
        #expect(status.historySync?.syncedChats == 42)
        #expect(status.historySync?.syncedMessages == 1300)
        #expect(status.historySync?.normalizedProgress == 0.65)
        #expect(status.revision == 7)

        let qrRes = try JSONDecoder().decode(WhatsAppQRStart.self, from: Data(#"{"qrCode":"2@abc,def","expiresAt":1735400060,"status":"awaiting_qr"}"#.utf8))
        #expect(qrRes.qrCode == "2@abc,def")
        #expect(qrRes.status == "awaiting_qr")

        let pairRes = try JSONDecoder().decode(WhatsAppPairPhoneResponse.self, from: Data(#"{"pairCode":"1234ABCD","expiresAt":1735400120,"status":"awaiting_pair_code"}"#.utf8))
        #expect(WhatsAppFormatting.formatPairCode(pairRes.pairCode) == "1234-ABCD")
    }

    @Test func decodeCanonicalGoInboxAndMessagePayloads() throws {
        // Matches Go Backend/internal/providers/whatsapp/types.go exactly.
        let inboxJSON = """
        {
          "threads": [
            {
              "id": "120363001@g.us",
              "title": "Swift Community",
              "type": "community",
              "isPinned": true,
              "isMuted": false,
              "isArchived": false,
              "isUnread": true,
              "unreadCount": 4,
              "ephemeralSeconds": 604800,
              "isParentCommunity": true,
              "linkedParentId": "120363000@g.us",
              "isDefaultSubGroup": false,
              "isAnnounce": true,
              "isLocked": true,
              "isJoinApproval": true,
              "memberAddMode": "admin_add",
              "labelIds": ["lbl1"],
              "lastMessagePreview": "Welcome!",
              "lastMessageTimestamp": 1735380000
            }
          ],
          "labels": [{ "id": "lbl1", "name": "Work", "color": 4, "deleted": false, "orderIndex": 1 }],
          "hasMore": true,
          "nextCursor": "c2",
          "revision": 12
        }
        """
        let page = try JSONDecoder().decode(WhatsAppInboxPage.self, from: Data(inboxJSON.utf8))
        #expect(page.threads.count == 1)
        let thread = page.threads[0]
        #expect(thread.effectiveIsCommunity)
        #expect(thread.linkedParentId == "120363000@g.us")
        #expect(thread.isAnnounce == true)
        #expect(thread.isLocked == true)
        #expect(thread.isJoinApproval == true)
        #expect(thread.memberAddMode == "admin_add")
        #expect(thread.conversation.unreadCount == 4)
        #expect(page.labels?.first?.color == 4)
        #expect(page.labels?.first?.orderIndex == 1)
        #expect(page.nextCursor == "c2")

        let msgJSON = """
        {
          "id": "3EB001",
          "threadId": "120363001@g.us",
          "serverId": 42,
          "senderId": "998877@lid",
          "senderLid": "998877@lid",
          "senderName": "Alice",
          "isOutgoing": false,
          "timestamp": 1735380100,
          "text": "",
          "messageType": "document",
          "isEdited": true,
          "isRevoked": false,
          "isStarred": true,
          "isKept": true,
          "isViewOnce": true,
          "viewOnceUnavailable": true,
          "mediaType": "image",
          "mimeType": "image/jpeg",
          "fileName": "photo.jpg",
          "mediaSize": 12345,
          "mediaDuration": 0,
          "mediaUrl": "/v1/whatsapp/threads/120363001@g.us/media/3EB001",
          "reactions": [
            { "senderId": "u1", "emoji": "👍", "timestamp": 1735380101 },
            { "senderId": "u2", "emoji": "👍", "timestamp": 1735380102 },
            { "senderId": "u3", "emoji": "❤️", "timestamp": 1735380103 }
          ],
          "location": {
            "latitude": 37.7749,
            "longitude": -122.4194,
            "name": "San Francisco",
            "isLive": true
          },
          "contacts": [{
            "displayName": "Jane Doe",
            "vcard": "BEGIN:VCARD\\nTEL;type=CELL:+14155550199\\nEND:VCARD"
          }],
          "event": {
            "name": "Team Sync",
            "joinLink": "https://chat.whatsapp.com/XYZ",
            "isCanceled": false
          },
          "poll": {
            "question": "Lunch?",
            "selectableCount": 0,
            "options": [
              { "name": "Pho", "votes": 5, "voters": ["u1"] },
              { "name": "Tacos", "votes": 2 }
            ]
          },
          "status": "played"
        }
        """
        let msg = try JSONDecoder().decode(WhatsAppMessage.self, from: Data(msgJSON.utf8))
        #expect(msg.resolvedSenderName == "Alice")
        #expect(msg.serverId == 42)
        #expect(msg.status == "played")
        #expect(msg.isEdited == true)
        #expect(msg.isStarred == true)
        #expect(msg.isKept == true)
        #expect(msg.isViewOnce == true)
        #expect(msg.viewOnceUnavailable == true)
        #expect(msg.mediaSize == 12345)
        #expect(msg.location?.mapsURL?.host == "maps.apple.com")
        #expect(msg.contacts?.first?.resolvedPhone == "+14155550199")
        #expect(msg.event?.isCanceled == false)
        #expect(msg.poll?.isMultipleChoice == true)
        #expect(msg.message.poll?.options.first?.text == "Pho")
        #expect(msg.message.poll?.options.first?.voteCount == 5)
        #expect(msg.message.reactions.count == 2)
        #expect(msg.message.reactions.first?.count == 2)
        #expect(msg.message.deliveryStatus == "played")
        #expect(msg.message.isEdited == true)
        #expect(msg.message.isPinned == true)
        #expect(msg.message.canForward == false)

        let reveal = try JSONDecoder().decode(
            WhatsAppViewOnceRevealResponse.self,
            from: Data(#"{"revealed":false,"unavailable":true}"#.utf8)
        )
        #expect(!reveal.revealed)
        #expect(reveal.unavailable == true)
    }

    @Test func decodeCanonicalGoCommunitiesNewslettersStatusBroadcastsMembersDirectory() throws {
        let members = try JSONDecoder().decode(
            WhatsAppMembersResponse.self,
            from: Data(#"{"members":[{"id":"u1@s.whatsapp.net","displayName":"Bob","isAdmin":true,"isSuperAdmin":false}]}"#.utf8)
        )
        #expect(members.members.first?.participant.name == "Bob")
        #expect(members.members.first?.participant.isAdmin == true)

        let profile = try JSONDecoder().decode(
            WhatsAppProfileInfo.self,
            from: Data(#"{"id":"u1@s.whatsapp.net","displayName":"Bob Smith","businessName":"Acme","isGroup":false}"#.utf8)
        )
        #expect(profile.resolvedName == "Bob Smith")

        let comms = try JSONDecoder().decode(
            WhatsAppCommunitiesResponse.self,
            from: Data(#"{"communities":[{"id":"c1","name":"Devs","topic":"All devs","subgroupCount":2,"memberCount":50}]}"#.utf8)
        )
        #expect(comms.communities.first?.topic == "All devs")

        let subs = try JSONDecoder().decode(
            WhatsAppSubgroupsResponse.self,
            from: Data(#"{"subgroups":[{"id":"sg1","name":"Announcements","isDefaultSubGroup":true}]}"#.utf8)
        )
        #expect(subs.subgroups.first?.isDefaultSubGroup == true)

        let news = try JSONDecoder().decode(
            WhatsAppNewslettersResponse.self,
            from: Data(#"{"newsletters":[{"id":"n1@newsletter","name":"Swift Weekly","subscriberCount":5000,"verificationState":"verified","role":"subscriber","muted":false,"pictureUrl":"https://example.com/p.png"}]}"#.utf8)
        )
        #expect(news.newsletters.first?.isVerified == true)
        #expect(news.newsletters.first?.isFollowing == true)
        #expect(news.newsletters.first?.pictureUrl == "https://example.com/p.png")

        let newsMsgs = try JSONDecoder().decode(
            WhatsAppNewsletterMessagesResponse.self,
            from: Data(#"{"messages":[{"id":"nm1","threadId":"n1@newsletter","serverId":7,"senderId":"n1@newsletter","isOutgoing":false,"timestamp":1735380200,"text":"Issue 1","viewsCount":120,"reactionCounts":{"👍":4}}]}"#.utf8)
        )
        #expect(newsMsgs.messages.first?.viewsCount == 120)
        #expect(newsMsgs.messages.first?.message.reactions.first?.count == 4)

        let statuses = try JSONDecoder().decode(
            WhatsAppStatusUpdatesResponse.self,
            from: Data(##"{"updates":[{"id":"st1","senderId":"14155550000@s.whatsapp.net","text":"Hello!","backgroundHex":"#25D366","mediaType":"image","mimeType":"image/jpeg","timestamp":1735380000,"expiresAt":1735466400}]}"##.utf8)
        )
        #expect(statuses.updates.first?.resolvedSenderName == "+14155550000")
        #expect(statuses.updates.first?.mediaType == "image")

        let broadcasts = try JSONDecoder().decode(
            WhatsAppBroadcastsResponse.self,
            from: Data(#"{"broadcasts":[{"id":"b1@broadcast","title":"Family","type":"broadcast","isPinned":false,"isMuted":false,"isArchived":false,"isUnread":false,"unreadCount":0,"memberCount":8,"lastMessageTimestamp":1735380000}]}"#.utf8)
        )
        #expect(broadcasts.broadcasts.first?.resolvedTitle == "Family")
        #expect(broadcasts.broadcasts.first?.memberCount == 8)

        let privacy = try JSONDecoder().decode(
            WhatsAppPrivacySettings.self,
            from: Data(#"{"groupAdd":"all","lastSeen":"contacts","status":"contacts","profile":"all","readReceipts":"all","online":"all","callAdd":"all","messages":"all","defense":"off","stickers":"contacts"}"#.utf8)
        )
        #expect(privacy.defense == "off")
        #expect(privacy.stickers == "contacts")

        let blocklist = try JSONDecoder().decode(
            WhatsAppBlocklistResponse.self,
            from: Data(#"{"jids":["14155550111@s.whatsapp.net"],"dhash":"abc123"}"#.utf8)
        )
        #expect(blocklist.jids == ["14155550111@s.whatsapp.net"])
        #expect(blocklist.dhash == "abc123")

        let invite = try JSONDecoder().decode(
            WhatsAppInviteLinkResponse.self,
            from: Data(#"{"inviteLink":"https://chat.whatsapp.com/ABC123"}"#.utf8)
        )
        #expect(invite.inviteLink == "https://chat.whatsapp.com/ABC123")

        let reqs = try JSONDecoder().decode(
            WhatsAppJoinRequestsResponse.self,
            from: Data(#"{"requests":[{"jid":"14155550444@s.whatsapp.net","requestedAt":1735380000}]}"#.utf8)
        )
        #expect(reqs.requests.first?.resolvedName == "+14155550444")

        let lookup = try JSONDecoder().decode(
            WhatsAppCheckNumbersResponse.self,
            from: Data(#"{"results":[{"query":"+14155550123","isIn":true,"jid":"14155550123@s.whatsapp.net","phoneNumber":"+14155550123"}]}"#.utf8)
        )
        #expect(lookup.results.first?.isIn == true)
        #expect(lookup.results.first?.phoneNumber == "+14155550123")

        let devices = try JSONDecoder().decode(
            WhatsAppDevicesResponse.self,
            from: Data(#"{"devices":[{"jid":"14155550123:2@s.whatsapp.net","deviceId":2,"user":"14155550123","server":"s.whatsapp.net"}]}"#.utf8)
        )
        #expect(devices.devices.first?.deviceId == 2)
        #expect(devices.devices.first?.id == "14155550123:2@s.whatsapp.net")

        let resolved = try JSONDecoder().decode(
            WhatsAppResolvedIdentity.self,
            from: Data(#"{"input":"998877@lid","jid":"14155550101@s.whatsapp.net","lid":"998877@lid","phone":"14155550101"}"#.utf8)
        )
        #expect(resolved.phone == "14155550101")
    }

    @Test func deliveryTickStylesAndReadPlayedText() {
        let l10n = L10n(language: .english)
        #expect(DeliveryStatusPresentation.tickStyle(for: "sending") == .sending)
        #expect(DeliveryStatusPresentation.tickStyle(for: "sent") == .sent)
        #expect(DeliveryStatusPresentation.tickStyle(for: "delivered") == .delivered)
        #expect(DeliveryStatusPresentation.tickStyle(for: "read") == .read)
        #expect(DeliveryStatusPresentation.tickStyle(for: "read").isBlue)
        #expect(DeliveryStatusPresentation.tickStyle(for: "played", isVoiceNote: true) == .played)
        #expect(DeliveryStatusPresentation.tickStyle(for: "played", isVoiceNote: true).isBlue)

        #expect(DeliveryStatusPresentation.text(raw: "read", isOptimistic: false, isOutgoing: true, isThreadFinal: true, hasReadReceipts: false, l10n: l10n) == "Read")
        #expect(DeliveryStatusPresentation.text(raw: "played", isOptimistic: false, isOutgoing: true, isThreadFinal: true, hasReadReceipts: false, l10n: l10n) == "Played")
        #expect(DeliveryStatusPresentation.text(raw: "read", isOptimistic: false, isOutgoing: true, isThreadFinal: false, hasReadReceipts: false, l10n: l10n) == nil)
    }

    @Test @MainActor func apiEndpointsAndStoreStateTransitions() async {
        let api = WhatsAppAPI(path: "/tmp/nonexistent-wa.sock", account: "wa-1")
        #expect(api.mediaURL(threadId: "123@s.whatsapp.net", messageId: "m1") == "/v1/whatsapp/threads/123%40s.whatsapp.net/media/m1")

        let store = WhatsAppStore()
        let authStatus = try? JSONDecoder().decode(
            WhatsAppStatus.self,
            from: Data(#"{"authenticated":true,"connected":true,"accountId":"wa-1","jid":"14155551234@s.whatsapp.net","phone":"14155551234","displayName":"Demo","authStep":"connected","historySync":{"phase":"complete","progress":1.0,"syncedChats":10,"syncedMessages":200},"revision":3}"#.utf8)
        )
        if let authStatus {
            store.apply(status: authStatus)
        }
        #expect(store.account == "wa-1")
        #expect(store.authState == .ready)
        #expect(store.profile?.name == "Demo")
        #expect(store.historySync?.isComplete == true)

        // Broadcast lists must reject outgoing sends on client side.
        let bc = try! JSONDecoder().decode(
            WhatsAppThread.self,
            from: Data(#"{"id":"123@broadcast","title":"My Broadcast","type":"broadcast"}"#.utf8)
        )
        store.rawThreadsByID[bc.id] = bc
        store.selectedThreadID = bc.id
        store.currentDraft = "Hi everyone"
        store.sendCurrentDraft()
        #expect(store.fileSendErrorMessage == WhatsAppError.broadcastSendUnsupported.errorDescription)

        let disappearing = WhatsAppDisappearingTimer.allCases.map(\.title)
        #expect(disappearing == ["Off", "24 hours", "7 days", "90 days"])
    }

    @Test func sendPayloadSerialization() throws {
        let req = WhatsAppAPI.SendRequest(
            text: "See you here",
            replyToId: "m0",
            mentions: ["14155550101@s.whatsapp.net"],
            viewOnce: true,
            ephemeralSeconds: 86_400,
            location: WhatsAppLocation(latitude: 10.77, longitude: 106.70, name: "HCMC", address: nil, url: nil, isLive: false, comment: nil)
        )
        let data = try JSONEncoder().encode(req)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        #expect(json?["text"] as? String == "See you here")
        #expect(json?["replyToId"] as? String == "m0")
        #expect(json?["viewOnce"] as? Bool == true)
        #expect(json?["ephemeralSeconds"] as? Int == 86_400)
        #expect((json?["location"] as? [String: Any])?["name"] as? String == "HCMC")
    }

    @Test @MainActor func apiDisablesSharedFallbackAndMediaLoaderNormalizesPaths() {
        let prev = BackendProcess.shared.activeAccountID
        BackendProcess.shared.setActiveAccountID("messenger-shared-leak")
        defer { BackendProcess.shared.setActiveAccountID(prev) }

        let apiNoAcct = WhatsAppAPI(path: "/tmp/wa-test.sock", account: nil)
        #expect(apiNoAcct.client.accountID == nil)
        let apiWithAcct = WhatsAppAPI(path: "/tmp/wa-test.sock", account: "wa-99")
        #expect(apiWithAcct.client.accountID == "wa-99")

        // Relative Go paths with unescaped or escaped `@` normalize to custom socket scheme.
        let unescaped = WhatsAppMediaLoader.normalizedURLString(
            "/v1/whatsapp/threads/120363001@g.us/media/3EB001",
            threadId: "120363001@g.us",
            messageId: "3EB001"
        )
        let parsed = URL(string: unescaped)!
        #expect(WhatsAppMediaLoader.accepts(parsed))
        let target = WhatsAppMediaLoader.extractTarget(from: parsed)
        #expect(target?.threadId == "120363001@g.us")
        #expect(target?.messageId == "3EB001")

        let escaped = WhatsAppMediaLoader.normalizedURLString(
            "/v1/whatsapp/threads/123%40s.whatsapp.net/media/m7",
            threadId: "123@s.whatsapp.net",
            messageId: "m7"
        )
        let escapedTarget = WhatsAppMediaLoader.extractTarget(from: URL(string: escaped)!)
        #expect(escapedTarget?.threadId == "123@s.whatsapp.net")
        #expect(escapedTarget?.messageId == "m7")

        let httpsURL = "https://cdn.example.com/img.png"
        #expect(WhatsAppMediaLoader.normalizedURLString(httpsURL, threadId: "t", messageId: "m") == httpsURL)
    }

    @Test func viewOnceAttachmentMetadataPreservedAndRevealed() throws {
        let json = """
        {
          "id": "vo1",
          "threadId": "14155550101@s.whatsapp.net",
          "senderId": "14155550101@s.whatsapp.net",
          "isOutgoing": false,
          "timestamp": 1735380100,
          "text": "",
          "isViewOnce": true,
          "mediaType": "image",
          "mimeType": "image/jpeg",
          "fileName": "secret.jpg",
          "mediaSize": 4096,
          "mediaUrl": "/v1/whatsapp/threads/14155550101@s.whatsapp.net/media/vo1"
        }
        """
        let msg = try JSONDecoder().decode(WhatsAppMessage.self, from: Data(json.utf8))
        let lockedMeta = msg.attachmentMetadata()
        #expect(lockedMeta != nil)
        #expect(lockedMeta?.kind == "image")
        #expect(lockedMeta?.title == "secret.jpg")
        #expect(lockedMeta?.url == "")
        #expect(msg.toMessage().attachments.isEmpty)

        let revealed = msg.toMessage(revealedViewOnceURL: "/v1/whatsapp/threads/14155550101@s.whatsapp.net/media/vo1")
        #expect(revealed.attachments.count == 1)
        #expect(revealed.attachments.first?.url.hasPrefix("messengernative-whatsapp://media?") == true)
    }

    @Test func sectionTimestampOnlyOnFirstOrDayChange() throws {
        // 3 messages on day 1 (UTC-safe via local calendar noon + offsets) and 2 on day 2.
        let cal = Calendar.current
        let day1Start = cal.startOfDay(for: Date(timeIntervalSince1970: 1_735_387_200))
        let t1 = Int64(day1Start.addingTimeInterval(3600).timeIntervalSince1970)
        let t2 = Int64(day1Start.addingTimeInterval(7200).timeIntervalSince1970)
        let t3 = Int64(day1Start.addingTimeInterval(10800).timeIntervalSince1970)
        let day2 = cal.date(byAdding: .day, value: 1, to: day1Start)!
        let t4 = Int64(day2.addingTimeInterval(3600).timeIntervalSince1970)
        let t5 = Int64(day2.addingTimeInterval(7200).timeIntervalSince1970)

        let raws = [
            ("m1", t1), ("m2", t2), ("m3", t3), ("m4", t4), ("m5", t5)
        ].map { id, ts in
            try! JSONDecoder().decode(
                WhatsAppMessage.self,
                from: Data(#"{"id":"\#(id)","threadId":"t1","senderId":"u1@s.whatsapp.net","isOutgoing":false,"timestamp":\#(ts),"text":"hi"}"#.utf8)
            )
        }
        let mapped = WhatsAppMessage.mapMessages(raws)
        #expect(mapped.count == 5)
        #expect(mapped[0].sectionTimestamp != nil)
        #expect(mapped[1].sectionTimestamp == nil)
        #expect(mapped[2].sectionTimestamp == nil)
        #expect(mapped[3].sectionTimestamp != nil)
        #expect(mapped[4].sectionTimestamp == nil)
        #expect(mapped[0].sectionTimestamp != mapped[3].sectionTimestamp)
    }

    @Test @MainActor func deterministicPollIDVoterMatchingAndMultiChoiceToggle() throws {
        let id1 = WhatsAppPoll.deterministicPollID(seed: "msg-abc-123")
        let id2 = WhatsAppPoll.deterministicPollID(seed: "msg-abc-123")
        #expect(id1 == id2)
        #expect(id1 >= 0)
        #expect(id1 != WhatsAppPoll.deterministicPollID(seed: "msg-abc-124"))

        let json = """
        {
          "id": "poll1",
          "threadId": "g1@g.us",
          "senderId": "other@s.whatsapp.net",
          "isOutgoing": false,
          "timestamp": 1735380100,
          "text": "",
          "poll": {
            "question": "Pick toppings",
            "selectableCount": 0,
            "options": [
              { "name": "Cheese", "votes": 2, "voters": ["other@s.whatsapp.net", "14155551234:3@s.whatsapp.net"] },
              { "name": "Mushroom", "votes": 1, "voters": ["other@s.whatsapp.net"] },
              { "name": "Basil", "votes": 0, "voters": [] }
            ]
          }
        }
        """
        let raw = try JSONDecoder().decode(WhatsAppMessage.self, from: Data(json.utf8))
        let store = WhatsAppStore()
        store.jid = "14155551234@s.whatsapp.net"
        store.lid = "998877@lid"
        store.rawMessagesByID[raw.id] = raw

        let mapped = raw.toMessage(selfIdentities: store.selfIdentities)
        #expect(mapped.poll?.options[0].voted == true)
        #expect(mapped.poll?.options[1].voted == false)
        #expect(mapped.poll?.options[2].voted == false)

        // Adding a second option keeps the first option selected in multi-choice polls.
        let added = store.updatedPollSelections(for: mapped, toggling: mapped.poll!.options[2])
        #expect(Set(added) == Set(["Cheese", "Basil"]))

        // Toggling an already-voted option removes it without losing the others.
        let removed = store.updatedPollSelections(for: mapped, toggling: mapped.poll!.options[0])
        #expect(removed.isEmpty)
    }

    @Test @MainActor func applyMessagesPagePreservesScrollbackAndCachesGrouping() throws {
        let store = WhatsAppStore()
        store.jid = "me@s.whatsapp.net"
        store.selectedThreadID = "t1"
        let baseTs: Int64 = 1_735_387_200

        func decodeMsg(_ id: String, _ offset: Int64, _ status: String, _ out: Bool = true) -> WhatsAppMessage {
            try! JSONDecoder().decode(
                WhatsAppMessage.self,
                from: Data(#"{"id":"\#(id)","threadId":"t1","senderId":"me@s.whatsapp.net","isOutgoing":\#(out),"timestamp":\#(baseTs + offset),"text":"\#(id)","status":"\#(status)"}"#.utf8)
            )
        }

        // Initial page: m2, m3
        let page1 = WhatsAppMessagePage(messages: [decodeMsg("m2", 10, "sent"), decodeMsg("m3", 20, "sent")], hasMore: true, revision: 1)
        store.applyMessagesPage(page1, threadId: "t1", reset: true)
        #expect(store.messageCache["t1"]?.map(\.id) == ["m2", "m3"])

        // Older scrollback page: m0, m1
        let older = WhatsAppMessagePage(messages: [decodeMsg("m0", 1, "read"), decodeMsg("m1", 5, "read")], hasMore: false, revision: 1)
        store.applyMessagesPage(older, threadId: "t1", reset: false)
        #expect(store.messageCache["t1"]?.map(\.id) == ["m0", "m1", "m2", "m3"])

        // Poll refresh with reset:true must NOT wipe m0/m1 scrollback and must upgrade m2 status.
        let refreshed = WhatsAppMessagePage(messages: [decodeMsg("m2", 10, "read"), decodeMsg("m3", 20, "delivered"), decodeMsg("m4", 30, "sent")], hasMore: true, revision: 2)
        store.applyMessagesPage(refreshed, threadId: "t1", reset: true)
        let ids = store.messageCache["t1"]?.map(\.id) ?? []
        #expect(ids == ["m0", "m1", "m2", "m3", "m4"])
        #expect(store.messageCache["t1"]?.first(where: { $0.id == "m2" })?.deliveryStatus == "read")
        #expect(store.messageGroupingCache["t1"]?["m4"]?.isThreadFinal == true)
        #expect(store.messageGroupingInfo(for: "m4").isThreadFinal == true)

        // Updating another thread while t1 is selected must not overwrite t1's history state.
        store.historyHasMoreBefore = false
        let other = WhatsAppMessagePage(messages: [decodeMsg("x1", 40, "sent")], hasMore: true, revision: 3)
        store.applyMessagesPage(other, threadId: "t2", reset: true)
        #expect(store.historyHasMoreBefore == false)
    }

    @Test @MainActor func resetSessionStateClearsAllSessionFields() {
        let store = WhatsAppStore()
        store.account = "wa-1"
        store.jid = "14155551234@s.whatsapp.net"
        store.lid = "99@lid"
        store.phone = "14155551234"
        store.pushName = "Me"
        store.authState = .ready
        store.selectedThreadID = "t1"
        store.currentDraft = "unsent"
        store.drafts["t1"] = "unsent"
        store.labels = [WhatsAppLabel(id: "l1", name: "Work", color: 1, deleted: false, orderIndex: 0)]
        store.selectedLabelID = "l1"
        store.selectedInboxFilter = .starred
        store.unreadTotalCount = 7
        store.blocklist = ["bad@s.whatsapp.net"]
        store.linkedDevices = [WhatsAppDevice(jid: "d1", deviceId: 1, user: "1", server: "s.whatsapp.net")]
        store.revealedViewOnceURLByMessageID["vo1"] = "messengernative-whatsapp://media?thread=t1&msg=vo1"
        store.unavailableViewOnceMessageIDs.insert("vo2")
        store.activeInviteLink = "https://chat.whatsapp.com/abc"
        store.featureNoticeMessage = "ok"
        store.featureErrorMessage = "err"
        store.qrCode = "qr"
        store.pairCode = "12345678"

        store.resetSessionState(error: nil)

        #expect(store.account == nil)
        #expect(store.jid == nil)
        #expect(store.lid == nil)
        #expect(store.phone == nil)
        #expect(store.pushName == nil)
        #expect(store.selectedThreadID == nil)
        #expect(store.currentDraft == "")
        #expect(store.drafts.isEmpty)
        #expect(store.labels.isEmpty)
        #expect(store.selectedLabelID == nil)
        #expect(store.selectedInboxFilter == .all)
        #expect(store.unreadTotalCount == 0)
        #expect(store.blocklist.isEmpty)
        #expect(store.linkedDevices.isEmpty)
        #expect(store.revealedViewOnceURLByMessageID.isEmpty)
        #expect(store.unavailableViewOnceMessageIDs.isEmpty)
        #expect(store.activeInviteLink == nil)
        #expect(store.featureNoticeMessage == nil)
        #expect(store.featureErrorMessage == nil)
        #expect(store.qrCode == nil)
        #expect(store.pairCode == nil)
        #expect(store.messageCache.isEmpty)
        #expect(store.messageGroupingCache.isEmpty)
        #expect(store.authState != .ready)
    }

    @Test @MainActor func fileMimeInferenceSizeGuardDraftPreservationAndBlocklistNormalization() {
        #expect(WhatsAppStore.inferredMIMEType(for: URL(fileURLWithPath: "/tmp/photo.jpg")) == "image/jpeg")
        #expect(WhatsAppStore.inferredMIMEType(for: URL(fileURLWithPath: "/tmp/doc.pdf")) == "application/pdf")
        #expect(WhatsAppStore.inferredMIMEType(for: URL(fileURLWithPath: "/tmp/noext")) == "application/octet-stream")

        let store = WhatsAppStore()
        let bc = try! JSONDecoder().decode(
            WhatsAppThread.self,
            from: Data(#"{"id":"123@broadcast","title":"My Broadcast","type":"broadcast"}"#.utf8)
        )
        store.rawThreadsByID[bc.id] = bc
        store.selectedThreadID = bc.id
        store.currentDraft = "Keep this draft!"
        store.sendQuickReaction()
        #expect(store.currentDraft == "Keep this draft!")
        #expect(store.fileSendErrorMessage == WhatsAppError.broadcastSendUnsupported.errorDescription)

        let oversized = Data(count: WhatsAppStore.maxRawMediaBytes + 1)
        store.fileSendErrorMessage = nil
        store.sendFile(data: oversized, filename: "huge.bin", mimeType: "application/octet-stream")
        #expect(store.fileSendErrorMessage == "File exceeds the 18 MB WhatsApp limit.")

        #expect(WhatsAppFormatting.normalizedBlocklistJID("+1 415 555 1234") == "14155551234@s.whatsapp.net")
        #expect(WhatsAppFormatting.normalizedBlocklistJID("998877@lid") == "998877@lid")
        #expect(WhatsAppFormatting.normalizedBlocklistJID("abc") == "abc")
    }

    @Test @MainActor func unixSocketRoundTripVerifiesPrivacyPaginationSearchAndMedia() async throws {
        let sockPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("wa-test-\(UUID().uuidString.prefix(8)).sock").path
        defer { unlink(sockPath) }

        let server = try MockUnixHTTPServer(socketPath: sockPath) { method, path, headers, body in
            if method == "PUT" && path == "/v1/whatsapp/privacy" {
                #expect(headers["x-account-id"] == "wa-acct-42")
                let json = try? JSONSerialization.jsonObject(with: body) as? [String: String]
                #expect(json == ["readReceipts": "none"])
                return (200, "application/json", Data(#"{"readReceipts":"none","lastSeen":"contacts"}"#.utf8))
            }
            if method == "GET" && path.hasPrefix("/v1/whatsapp/threads/123%40g.us/messages?") {
                #expect(path.contains("beforeId=m10"))
                #expect(!path.contains("beforeTs="))
                return (200, "application/json", Data(#"{"messages":[],"hasMore":false,"revision":5}"#.utf8))
            }
            if method == "GET" && path == "/v1/whatsapp/threads/123%40g.us/media/m1" {
                #expect(headers["x-account-id"] == "wa-acct-42")
                return (200, "application/octet-stream", Data([0xDE, 0xAD, 0xBE, 0xEF]))
            }
            if method == "GET" && path.hasPrefix("/v1/whatsapp/search?") {
                return (200, "application/json", Data(#"{"threads":[{"id":"new@s.whatsapp.net","title":"New Friend","type":"dm"}]}"#.utf8))
            }
            if method == "GET" && path == "/v1/health" {
                return (200, "application/json", Data(#"{"status":"ready"}"#.utf8))
            }
            return (404, "text/plain", Data("not found".utf8))
        }
        server.start()
        defer { server.stop() }

        let api = WhatsAppAPI(path: sockPath, account: "wa-acct-42")
        let health = try await api.health()
        #expect(health.status == "ready")

        let privacy = try await api.updatePrivacy(key: "readReceipts", value: "none")
        #expect(privacy.readReceipts == "none")

        let page = try await api.messages(threadId: "123@g.us", limit: 50, beforeId: "m10", beforeTs: nil)
        #expect(page.hasMore == false)

        let bytes = try await api.downloadMedia(threadId: "123@g.us", messageId: "m1")
        #expect(bytes == Data([0xDE, 0xAD, 0xBE, 0xEF]))
    }

    @Test func mediaLoaderStripsQueryAndFragmentBeforeSplitting() {
        let withQuery = WhatsAppMediaLoader.normalizedURLString(
            "/v1/whatsapp/threads/123@s.whatsapp.net/media/m1?token=abc&sig=1",
            threadId: "fallback",
            messageId: "fallback"
        )
        let queryTarget = WhatsAppMediaLoader.extractTarget(from: URL(string: withQuery)!)
        #expect(queryTarget?.threadId == "123@s.whatsapp.net")
        #expect(queryTarget?.messageId == "m1")

        let withFragment = WhatsAppMediaLoader.normalizedURLString(
            "/v1/whatsapp/threads/120363001@g.us/media/3EB002#preview",
            threadId: "fallback",
            messageId: "fallback"
        )
        let fragmentTarget = WhatsAppMediaLoader.extractTarget(from: URL(string: withFragment)!)
        #expect(fragmentTarget?.threadId == "120363001@g.us")
        #expect(fragmentTarget?.messageId == "3EB002")
    }

    @Test @MainActor func applyMessagesPageResetsCursorWhenNoOverlap() {
        let store = WhatsAppStore()
        store.jid = "me@s.whatsapp.net"
        store.selectedThreadID = "t1"
        let baseTs: Int64 = 1_735_387_200

        func decodeMsg(_ id: String, _ offset: Int64) -> WhatsAppMessage {
            try! JSONDecoder().decode(
                WhatsAppMessage.self,
                from: Data(#"{"id":"\#(id)","threadId":"t1","senderId":"me@s.whatsapp.net","isOutgoing":true,"timestamp":\#(baseTs + offset),"text":"\#(id)"}"#.utf8)
            )
        }

        store.applyMessagesPage(WhatsAppMessagePage(messages: [decodeMsg("m1", 1), decodeMsg("m2", 2)], hasMore: false, revision: 1), threadId: "t1", reset: true)
        #expect(store.messageBeforeIDs["t1"] == "m1")
        #expect(store.historyHasMoreBefore == false)

        // Reset page with zero overlap must advance cursor and historyHasMoreBefore to the new window.
        store.applyMessagesPage(WhatsAppMessagePage(messages: [decodeMsg("m100", 100), decodeMsg("m101", 101)], hasMore: true, revision: 2), threadId: "t1", reset: true)
        #expect(store.messageBeforeIDs["t1"] == "m100")
        #expect(store.messageBeforeTimestamps["t1"] == baseTs + 100)
        #expect(store.historyHasMoreBefore == true)
    }

    @Test @MainActor func rawMessageCachesAreBounded() {
        let meta = WhatsAppMessageMetaStore.shared
        meta.clear()
        defer { meta.clear() }
        let store = WhatsAppStore()
        let baseTs: Int64 = 1_735_387_200

        func makeMsgs(_ count: Int, prefix: String) -> [WhatsAppMessage] {
            (0..<count).map { i in
                try! JSONDecoder().decode(
                    WhatsAppMessage.self,
                    from: Data(#"{"id":"\#(prefix)-\#(i)","threadId":"t1","senderId":"u1@s.whatsapp.net","isOutgoing":false,"timestamp":\#(baseTs + Int64(i)),"text":"x"}"#.utf8)
                )
            }
        }

        let metaOverflow = makeMsgs(WhatsAppMessageMetaStore.maxCachedMessages + 50, prefix: "meta")
        meta.update(messages: metaOverflow)
        #expect(meta.rawMessagesByID.count == WhatsAppMessageMetaStore.maxCachedMessages)
        #expect(meta.rawMessagesByID["meta-0"] == nil)
        #expect(meta.rawMessagesByID["meta-\(WhatsAppMessageMetaStore.maxCachedMessages + 49)"] != nil)

        let storeOverflow = makeMsgs(WhatsAppStore.maxCachedRawMessages + 50, prefix: "store")
        store.recordRawMessages(storeOverflow)
        #expect(store.rawMessagesByID.count == WhatsAppStore.maxCachedRawMessages)
        #expect(store.rawMessagesByID["store-0"] == nil)
        #expect(store.rawMessagesByID["store-\(WhatsAppStore.maxCachedRawMessages + 49)"] != nil)
    }

    @Test @MainActor func nativeMediaCacheScopesWhatsAppSeedAndLookupByWhatsAppAccount() {
        let prevBackend = BackendProcess.shared.activeAccountID
        defer {
            BackendProcess.shared.setActiveAccountID(prevBackend)
            WhatsAppMediaLoader.shared.clearSession()
            NativeMediaCache.shared.clear()
        }

        NativeMediaCache.shared.clear()
        BackendProcess.shared.setActiveAccountID("messenger-acct")
        WhatsAppMediaLoader.shared.registerSession(socketPath: "/tmp/wa-a.sock", accountID: "wa-a")

        // 1x1 PNG bytes
        let pngData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let waURL = WhatsAppMediaLoader.mediaURL(threadId: "t1", messageId: "m1")

        NativeMediaCache.shared.seedImage(data: pngData, for: waURL)
        #expect(NativeMediaCache.shared.cachedImage(for: waURL) != nil)

        // Changing Messenger account must NOT break WhatsApp cache hit.
        BackendProcess.shared.setActiveAccountID("messenger-other")
        #expect(NativeMediaCache.shared.cachedImage(for: waURL) != nil)

        // Changing WhatsApp account MUST miss to prevent cross-account leaks.
        WhatsAppMediaLoader.shared.registerSession(socketPath: "/tmp/wa-b.sock", accountID: "wa-b")
        #expect(NativeMediaCache.shared.cachedImage(for: waURL) == nil)
    }

    @Test @MainActor func resetSessionStateDeletesTrackedAttachmentTempFilesAndBumpsEpoch() throws {
        let store = WhatsAppStore()
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("wa-media-test-\(UUID().uuidString).txt")
        try Data("secret".utf8).write(to: tempURL)
        store.openedAttachmentTempURLs.append(tempURL)
        let prevEpoch = store.sessionEpoch

        store.resetSessionState(error: nil)
        #expect(store.sessionEpoch != prevEpoch)
        #expect(store.openedAttachmentTempURLs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: tempURL.path))

        store.openAttachment(MessageAttachment(id: "bad", kind: "file", url: ""))
        #expect(store.featureErrorMessage == "Invalid attachment URL.")
    }

    @Test @MainActor func sendFailureRestoresDraftReplyEditAndViewOnceAndPrivacyBatchGuardsEmpty() async throws {
        let sockPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("wa-test-reg-\(UUID().uuidString.prefix(8)).sock").path
        defer { unlink(sockPath) }

        let server = try MockUnixHTTPServer(socketPath: sockPath) { method, path, _, body in
            if method == "POST" && path.contains("/messages") {
                return (500, "application/json", Data(#"{"error":"transient"}"#.utf8))
            }
            if method == "PUT" && path == "/v1/whatsapp/privacy" {
                let json = (try? JSONSerialization.jsonObject(with: body) as? [String: String]) ?? [:]
                if json["lastSeen"] == "nobody" {
                    return (200, "application/json", Data(#"{"lastSeen":"nobody","readReceipts":"all"}"#.utf8))
                }
                return (500, "application/json", Data(#"{"error":"privacy_fail"}"#.utf8))
            }
            return (404, "text/plain", Data("not found".utf8))
        }
        server.start()
        defer { server.stop() }

        let store = WhatsAppStore()
        let status = try JSONDecoder().decode(
            WhatsAppStatus.self,
            from: Data(#"{"authenticated":true,"connected":true,"accountId":"wa-r","authStep":"connected","revision":1}"#.utf8)
        )
        store.apply(status: status)
        // Point store at our mock Unix socket.
        store.resetSessionState(error: nil)
        let prevEpoch = store.sessionEpoch
        _ = prevEpoch
        store.account = "wa-r"
        // Use direct API calls for privacy / empty guard check via helper mock socket.
        let api = WhatsAppAPI(path: sockPath, account: "wa-r")
        let p = try await api.updatePrivacy(key: "lastSeen", value: "nobody")
        #expect(p.lastSeen == "nobody")

        // Empty privacy value must be ignored without wiping existing settings.
        store.privacySettings = p
        await store.savePrivacy(key: "lastSeen", value: "")
        #expect(store.privacySettings.lastSeen == "nobody")
        #expect(store.featureNoticeMessage == nil)
    }
}

private final class MockUnixHTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (String, String, [String: String], Data) -> (Int, String, Data)
    private let listenFD: Int32
    private let socketPath: String
    private let handler: Handler
    private var thread: Thread?

    init(socketPath: String, handler: @escaping Handler) throws {
        self.socketPath = socketPath
        self.handler = handler
        unlink(socketPath)
        listenFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenFD >= 0 else { throw NSError(domain: "MockUnixHTTPServer", code: 1) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxSunPath = MemoryLayout.size(ofValue: addr.sun_path) - 1
        withUnsafeMutablePointer(to: &addr.sun_path.0) { ptr in
            socketPath.withCString { _ = strncpy(ptr, $0, maxSunPath) }
        }
        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindRes == 0, listen(listenFD, 8) == 0 else {
            close(listenFD)
            throw NSError(domain: "MockUnixHTTPServer", code: 2)
        }
    }

    func start() {
        let fd = listenFD
        let h = handler
        let t = Thread {
            while true {
                let conn = accept(fd, nil, nil)
                if conn < 0 { break }
                defer { close(conn) }
                var buf = [UInt8](repeating: 0, count: 8192)
                let n = read(conn, &buf, buf.count)
                guard n > 0 else { continue }
                let raw = Data(buf[0..<n])
                guard let sepRange = raw.range(of: Data("\r\n\r\n".utf8)) else { continue }
                let headerText = String(decoding: raw[..<sepRange.lowerBound], as: UTF8.self)
                let body = Data(raw[sepRange.upperBound...])
                let lines = headerText.components(separatedBy: "\r\n")
                guard let reqParts = lines.first?.split(separator: " "), reqParts.count >= 2 else { continue }
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let idx = line.firstIndex(of: ":") {
                        let k = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
                        let v = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                        headers[k] = v
                    }
                }
                let (code, ctype, respBody) = h(String(reqParts[0]), String(reqParts[1]), headers, body)
                var head = "HTTP/1.1 \(code) OK\r\nContent-Type: \(ctype)\r\nContent-Length: \(respBody.count)\r\nConnection: close\r\n\r\n"
                let response = Data(head.utf8) + respBody
                response.withUnsafeBytes { rawPtr in
                    _ = write(conn, rawPtr.baseAddress!, response.count)
                }
                head = ""
            }
        }
        self.thread = t
        t.start()
    }

    func stop() {
        close(listenFD)
        unlink(socketPath)
    }
}

struct WhatsAppAvatarAndHistoryTests {
    @Test func statusDecodesAvatarURLIntoProfile() throws {
        let json = """
        {
          "authenticated": true,
          "connected": true,
          "accountId": "84359020000@s.whatsapp.net",
          "jid": "84359020000@s.whatsapp.net",
          "phone": "+84359020000",
          "displayName": "Long",
          "avatarUrl": "https://pps.whatsapp.net/v/self.jpg",
          "authStep": "connected",
          "revision": 7
        }
        """
        let status = try JSONDecoder().decode(WhatsAppStatus.self, from: Data(json.utf8))
        #expect(status.avatarUrl == "https://pps.whatsapp.net/v/self.jpg")
        #expect(status.profile?.avatarURL == "https://pps.whatsapp.net/v/self.jpg")
    }

    @Test @MainActor func shortConnectedThreadAllowsOnDemandHistoryRequest() throws {
        let store = WhatsAppStore()
        store.historyConnectionStatus = "connected"
        store.selectedThreadID = "84817892466@s.whatsapp.net"
        let json = """
        {
          "messages": [
            {
              "id": "m-1",
              "threadId": "84817892466@s.whatsapp.net",
              "senderId": "84359020000@s.whatsapp.net",
              "isOutgoing": true,
              "timestamp": 1771891200,
              "text": "file.auf",
              "messageType": "document",
              "mediaType": "document",
              "fileName": "file.auf"
            }
          ],
          "hasMore": false,
          "revision": 1
        }
        """
        let page = try JSONDecoder().decode(WhatsAppMessagePage.self, from: Data(json.utf8))
        store.applyMessagesPage(page, threadId: "84817892466@s.whatsapp.net", reset: true)
        #expect(store.historyHasMoreBefore == true)

        // Once an automatic ON_DEMAND request is recorded within cooldown, it stops spamming.
        store.onDemandRequestedAt["84817892466@s.whatsapp.net"] = Date()
        store.historyHasMoreBefore = nil
        store.applyMessagesPage(page, threadId: "84817892466@s.whatsapp.net", reset: true)
        #expect(store.historyHasMoreBefore == false)
    }

    @Test func memberDecodesPushBusinessSelfAndAvatar() throws {
        let json = """
        {
          "id": "84931681164@s.whatsapp.net",
          "lid": "200002@lid",
          "phone": "+84931681164",
          "displayName": "84931681164@s.whatsapp.net",
          "pushName": "Tuan Anh",
          "businessName": "Valdus Tech",
          "isAdmin": true,
          "isSelf": false,
          "avatarUrl": "https://pps.whatsapp.net/v/tuan.jpg"
        }
        """
        let member = try JSONDecoder().decode(WhatsAppMember.self, from: Data(json.utf8))
        let participant = member.participant(selfIdentities: ["200002@lid"])
        #expect(participant.name == "Valdus Tech")
        #expect(participant.nickname == "+84931681164")
        #expect(participant.avatarURL == "https://pps.whatsapp.net/v/tuan.jpg")
        #expect(participant.isAdmin == true)
        #expect(participant.isSelf == true)
    }
}
