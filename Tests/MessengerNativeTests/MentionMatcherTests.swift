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
}
