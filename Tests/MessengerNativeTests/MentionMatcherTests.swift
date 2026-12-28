import Foundation
import Testing
@testable import MessengerNative

@Suite("MentionMatcher")
struct MentionMatcherTests {
    private let sampleParticipants: [ThreadParticipant] = [
        ThreadParticipant(
            contactID: "1",
            name: "Hùng Nguyễn",
            nickname: "Mới xem Mordekaiser trên tiktok",
            avatarURL: "",
            isAdmin: false,
            isSelf: false
        ),
        ThreadParticipant(
            contactID: "2",
            name: "Nguyễn Hoàng Linh",
            nickname: "Tồ",
            avatarURL: "",
            isAdmin: false,
            isSelf: false
        ),
        ThreadParticipant(
            contactID: "3",
            name: "Self User",
            nickname: "Me",
            avatarURL: "",
            isAdmin: true,
            isSelf: true
        )
    ]

    @Test("Defaults to real name when query matches real name or is empty")
    func defaultsToRealName() {
        let emptyQuery = MentionMatcher.candidates(participants: sampleParticipants, isGroup: false, query: "")
        #expect(emptyQuery.count == 2)
        #expect(emptyQuery.first(where: { $0.userID == "1" })?.insertDisplayName == "Hùng Nguyễn")
        #expect(emptyQuery.first(where: { $0.userID == "2" })?.insertDisplayName == "Nguyễn Hoàng Linh")

        let hungQuery = MentionMatcher.candidates(participants: sampleParticipants, isGroup: false, query: "Hùng")
        #expect(hungQuery.count == 1)
        #expect(hungQuery[0].insertDisplayName == "Hùng Nguyễn")
    }

    @Test("Switches to nickname when query matches nickname closer than real name")
    func switchesToNicknameWhenCloser() {
        let moiQuery = MentionMatcher.candidates(participants: sampleParticipants, isGroup: false, query: "Mới")
        #expect(moiQuery.count == 1)
        #expect(moiQuery[0].insertDisplayName == "Mới xem Mordekaiser trên tiktok")

        let toQuery = MentionMatcher.candidates(participants: sampleParticipants, isGroup: false, query: "to")
        #expect(toQuery.first?.insertDisplayName == "Tồ")
    }

    @Test("Includes everyone only in group chats")
    func includesEveryoneInGroupsOnly() {
        let dm = MentionMatcher.candidates(participants: sampleParticipants, isGroup: false, query: "moi")
        #expect(!dm.contains(where: { $0.kind == .everyone }))

        let group = MentionMatcher.candidates(participants: sampleParticipants, isGroup: true, query: "moi")
        #expect(group.contains(where: { $0.kind == .everyone }))
    }

    @Test("Shifts and invalidates mention UTF-16 ranges on text edits")
    func adjustsMentionRanges() {
        let m1 = ComposerMention(userID: "1", kind: .person, insertedText: "@Hùng Nguyễn", utf16Range: NSRange(location: 0, length: 12))
        let m2 = ComposerMention(userID: "2", kind: .person, insertedText: "@Tồ", utf16Range: NSRange(location: 13, length: 3))

        // Insert "hi " at start -> both shift +3
        let shifted = MentionMatcher.adjustedMentions([m1, m2], editingRange: NSRange(location: 0, length: 0), replacementLength: 3)
        #expect(shifted.count == 2)
        #expect(shifted[0].utf16Range == NSRange(location: 3, length: 12))
        #expect(shifted[1].utf16Range == NSRange(location: 16, length: 3))

        // Edit inside m1 -> m1 invalidated, m2 shifted
        let invalidated = MentionMatcher.adjustedMentions([m1, m2], editingRange: NSRange(location: 5, length: 1), replacementLength: 0)
        #expect(invalidated.count == 1)
        #expect(invalidated[0].userID == "2")
        #expect(invalidated[0].utf16Range == NSRange(location: 12, length: 3))
    }

    @Test("Trims draft whitespace and shifts UTF-16 mention offsets accurately")
    func trimsDraftAndShiftsMentions() {
        let draft = "  😀 @Hùng Nguyễn ơi  "
        // Leading 2 spaces + "😀" (2 UTF-16) + 1 space => offset 5, length 12
        let input = [MessageMention(userID: "1", offset: 5, length: 12, type: "person")]
        let (trimmed, shifted) = MentionMatcher.trimmedDraft(draft, mentions: input)
        #expect(trimmed == "😀 @Hùng Nguyễn ơi")
        #expect(shifted == [MessageMention(userID: "1", offset: 3, length: 12, type: "person")])
        let nsRange = NSRange(location: shifted[0].offset, length: shifted[0].length)
        #expect((trimmed as NSString).substring(with: nsRange) == "@Hùng Nguyễn")
    }

    @Test("Normalizes mention ranges by sorting, dropping overlaps, and validating UTF-16 bounds")
    func normalizesMentionRanges() {
        let text = "😀 @An và @Bình"
        let ranges = MentionMatcher.normalizedRanges(in: text, mentions: [
            MessageMention(userID: "2", offset: 10, length: 5, type: "person"),
            MessageMention(userID: "1", offset: 3, length: 3, type: "person"),
            MessageMention(userID: "overlap", offset: 4, length: 2, type: "person"),
            MessageMention(userID: "surrogate", offset: 1, length: 2, type: "person"),
            MessageMention(userID: "oob", offset: 99, length: 3, type: "person")
        ])
        #expect(ranges.count == 2)
        #expect(String(text[ranges[0].stringRange]) == "@An")
        #expect(String(text[ranges[1].stringRange]) == "@Bình")
    }

    @Test("Decodes mentions in Messenger BackendMessage and Instagram InstagramMessage")
    func decodesMentionsInMessengerAndInstagram() throws {
        let messengerJSON = Data("""
        {
          "id": "m1",
          "threadID": "t1",
          "senderID": "u1",
          "senderName": "An",
          "body": "Chào @Bình",
          "timestamp": 1700000000000,
          "outgoing": false,
          "reactions": [],
          "attachments": [],
          "mentions": [{"userID": "u2", "offset": 5, "length": 5, "type": "person"}]
        }
        """.utf8)
        let decodedMessenger = try JSONDecoder().decode(BackendMessage.self, from: messengerJSON)
        #expect(decodedMessenger.mentions == [MessageMention(userID: "u2", offset: 5, length: 5, type: "person")])

        let igJSON = Data("""
        {
          "id": "ig1",
          "threadID": "igt1",
          "senderID": "u1",
          "senderName": "An",
          "body": "Hi @everyone",
          "timestamp": 1700000000000,
          "outgoing": true,
          "attachments": [],
          "reactions": [],
          "edited": false,
          "mentions": [{"userID": "-1", "offset": 3, "length": 9, "type": "everyone"}]
        }
        """.utf8)
        let decodedIG = try JSONDecoder().decode(InstagramMessage.self, from: igJSON)
        #expect(decodedIG.message.mentions == [MessageMention(userID: "-1", offset: 3, length: 9, type: "everyone")])
    }

    @Test("Preserves mentions through confirmText, MessageReconciler, and MessageSectionSeam")
    func preservesMentionsAcrossMessageTransforms() {
        let mention = MessageMention(userID: "2", offset: 0, length: 4, type: "person")
        let pending = Message(
            id: "opt_text_1",
            senderName: "You",
            isOutgoing: true,
            text: "@Tồ ơi",
            timestampMs: 1_700_000_000_000,
            isOptimistic: true,
            mentions: [mention]
        )
        let confirmed = MessengerStore.confirmText([pending], optimisticID: "opt_text_1", serverID: "mid_1")
        #expect(confirmed.first?.mentions == [mention])

        let older = Message(
            id: "m0",
            senderName: "An",
            isOutgoing: false,
            text: "trước đó",
            timestampMs: 1_700_000_000_000
        )
        let newer = Message(
            id: "m1",
            senderName: "An",
            isOutgoing: false,
            text: "@Tồ ơi",
            timestampMs: 1_700_000_060_000,
            sectionTimestamp: "Today",
            mentions: [mention]
        )
        let stitched = MessageSectionSeam.prepend([older], to: [newer])
        #expect(stitched.count == 2)
        #expect(stitched[1].sectionTimestamp == nil)
        #expect(stitched[1].mentions == [mention])

        let optimisticEcho = Message(
            id: "opt_legacy_1",
            senderName: "You",
            isOutgoing: true,
            text: "@Tồ ơi",
            isOptimistic: true,
            mentions: [mention],
            optimisticCreatedAt: Date(),
            optimisticBaselineCount: 0
        )
        let serverEcho = Message(
            id: "srv_1",
            senderName: "You",
            isOutgoing: true,
            text: "@Tồ ơi",
            mentions: [mention]
        )
        let reconciled = MessageReconciler.reconcileMessages(existing: [optimisticEcho], incoming: [serverEcho])
        #expect(reconciled.first?.mentions == [mention])
    }
}
