import Foundation
import Testing
@testable import MessengerNative

struct InstagramIntegrationTests {
    @Test func cdnAllowsOnlyTrustedHTTPSHosts() {
        for value in ["https://scontent.cdninstagram.com/a", "https://video.fbcdn.net/a"] {
            #expect(InstagramCDNLoader.accepts(URL(string: value)!))
        }
        for value in ["http://cdninstagram.com/a", "https://cdninstagram.com.evil.test/a",
                      "https://evil.test/a", "https://user@fbcdn.net/a", "https://fbcdn.net:444/a"] {
            #expect(!InstagramCDNLoader.accepts(URL(string: value)!))
        }
    }
    @Test func cdnRequiresInstagramRegistration() {
        let url = URL(string: "https://test.cdninstagram.com/test-image")!
        #expect(!InstagramCDNLoader.isRegistered(url))
        InstagramCDNLoader.register(url.absoluteString)
        #expect(InstagramCDNLoader.isRegistered(url))
        InstagramCDNLoader.clearRegisteredURLs()
        #expect(!InstagramCDNLoader.isRegistered(url))
    }

    @Test func instagramCapabilitiesRemainSeparate() {
        #expect(MessagingCapabilities.instagram.contains([.attachments, .replies, .reactions, .groups]))
        #expect(!MessagingCapabilities.instagram.contains(.polls))
        #expect(MessagingCapabilities.instagram.contains(.forwarding))
        #expect(MessagingCapabilities.messenger.contains(.polls))
    }

    @Test @MainActor func pastedImagesStayScopedAndRespectLimits() {
        let store = InstagramStore()
        store.selectedThreadID = "thread-a"
        let image = PastedChatImage(data: Data([1]), mimeType: "image/png", filename: "a.png")
        let invalid = PastedChatImage(data: Data(), mimeType: "image/png", filename: "empty.png")
        store.addPastedImages([image, invalid])
        #expect(store.pastedImages.count == 1)
        #expect(store.hasSendablePastedImages)
        store.selectedThreadID = "thread-b"
        #expect(store.pastedImages.isEmpty)
        store.selectedThreadID = "thread-a"
        store.removePastedImage(image.id)
        #expect(store.pastedImages.isEmpty)
        store.selectedThreadID = "new-42"
        store.addPastedImages([image])
        #expect(store.pastedImages.isEmpty)
    }

    @Test @MainActor func cookieImportRequiresInstagramSession() {
        let raw = #"sessionid=abc; csrftoken=csrf; ds_user_id=123; xs=unrelated; mid=device"#
        let cookies = InstagramStore.importedCookies(raw)
        #expect(cookies?["sessionid"] == "abc")
        #expect(cookies?["mid"] == "device")
        #expect(cookies?["xs"] == nil)
        #expect(InstagramStore.importedCookies("sessionid=abc; ds_user_id=123") == nil)
        #expect(InstagramStore.importedCookies("sessionid=abc; csrftoken=csrf; ds_user_id=bad") == nil)
        #expect(InstagramStore.importedCookies(#"[{"name":"sessionid","value":"abc"},{"name":"csrftoken","value":"csrf"},{"name":"ds_user_id","value":"123"}]"#)?["ds_user_id"] == "123")
    }

    @Test func datesShowInboxTimeAndGroupMessages() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        #expect(!InstagramDates.inbox(ms, now: now, calendar: calendar).isEmpty)
        #expect(InstagramDates.inbox(0, now: now, calendar: calendar).isEmpty)
        #expect(InstagramDates.message(ms, previous: nil, now: now, calendar: calendar).section != nil)
        #expect(InstagramDates.message(ms, previous: ms - 60_000, now: now, calendar: calendar).section == nil)
        #expect(InstagramDates.message(ms, previous: ms - 1_200_000, now: now, calendar: calendar).section != nil)
    }

    @Test func decodeReadOnlyInstagramPoll() throws {
        let data = Data("""
        {"id":"m2","threadID":"t1","senderID":"42","senderName":"Alice","body":"",
         "timestamp":1234,"outgoing":false,"attachments":[],"reactions":[],"edited":false,
         "poll":{"pollID":10,"question":"Which?","options":[{"optionID":1,"text":"A","voteCount":2,"voted":true}]}}
        """.utf8)
        let message = try JSONDecoder().decode(InstagramMessage.self, from: data).message
        #expect(message.poll?.question == "Which?")
        #expect(message.poll?.options.first?.voted == true)
        #expect(!MessagingCapabilities.instagram.contains(.polls))
    }

    @Test func decodeInstagramMessage() throws {
        let data = Data("""
        {"id":"m1","threadID":"t1","senderID":"42","senderName":"Alice","body":"hello",
         "timestamp":1234,"outgoing":false,"attachments":[],"reactions":[{"emoji":"❤️","count":1,"actorIDs":["7"]}],
         "replyTo":{"senderName":"Bob","snippet":"previous","targetID":"m0"},"edited":true}
        """.utf8)
        let message = try JSONDecoder().decode(InstagramMessage.self, from: data).message
        #expect(message.id == "m1")
        #expect(message.text == "hello")
        #expect(message.reactions.first?.actorIDs == ["7"])
        #expect(message.replyTo?.targetID == "m0")
        #expect(message.isEdited)
    }

    @Test func decodeInstagramSendResultWithMessageID() throws {
        let data = Data(#"{"state":"sent","messageID":"mid.123","threadID":"t.456"}"#.utf8)
        let result = try JSONDecoder().decode(InstagramSendResult.self, from: data)
        #expect(result.state == "sent")
        #expect(result.messageID == "mid.123")
        #expect(result.threadID == "t.456")
    }

    @Test func optimisticPromotionAndRefreshMergePreserveInFlightMessage() {
        let older = Message(id: "m1", senderName: "Peer", isOutgoing: false, text: "hi", timestampMs: 1000)
        let optimistic = Message(
            id: "opt_req1",
            senderName: "You",
            isOutgoing: true,
            text: "yo",
            timestampMs: 2000,
            deliveryStatus: "sending",
            isOptimistic: true
        )

        // Background refresh before server returns must keep the in-flight optimistic message.
        let refreshedBeforeAck = InstagramStore.mergeRefreshMessages(existing: [older, optimistic], incoming: [older])
        #expect(refreshedBeforeAck.map(\.id) == ["m1", "opt_req1"])

        // Promoting optimistic ID -> serverID updates status and clears isOptimistic.
        let promoted = InstagramStore.promoteOptimisticMessage(refreshedBeforeAck, optimisticID: "opt_req1", serverID: "m2")
        #expect(promoted.map(\.id) == ["m1", "m2"])
        #expect(promoted[1].deliveryStatus == "sent")
        #expect(!promoted[1].isOptimistic)

        // Subsequent refresh deduplicates cleanly by serverID.
        let serverCopy = Message(id: "m2", senderName: "You", isOutgoing: true, text: "yo", timestampMs: 2000)
        let refreshedAfterAck = InstagramStore.mergeRefreshMessages(existing: promoted, incoming: [older, serverCopy])
        #expect(refreshedAfterAck.map(\.id) == ["m1", "m2"])
    }
}
