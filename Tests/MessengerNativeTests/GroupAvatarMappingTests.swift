import XCTest
@testable import MessengerNative

final class GroupAvatarMappingTests: XCTestCase {
    func testMessengerGroupMembersReachConversation() throws {
        let json = """
        {"id":"g","title":"Group","snippet":"","updatedAt":0,"unread":false,"muted":false,
         "isGroup":true,"avatarMembers":[{"id":"1","name":"Alice","avatarURL":"https://example.com/a"}]}
        """
        let row = try JSONDecoder().decode(BackendThread.self, from: Data(json.utf8))
        let conversation = ThreadPageMerger.mapThread(row)
        XCTAssertEqual(conversation.avatarMembers?.map(\.id), ["1"])
        XCTAssertNil(conversation.avatarURL)

        let direct = BackendThread(id: "d", title: "Direct", snippet: "", avatarMembers: row.avatarMembers,
                                   updatedAt: 0, unread: false, muted: false, isGroup: false)
        XCTAssertNil(ThreadPageMerger.mapThread(direct).avatarMembers)
    }

    func testInstagramGroupMembersReachConversation() throws {
        let json = """
        {"id":"g","urlID":"g","title":"Group","snippet":"","avatarURL":"","updatedAt":0,
         "unread":false,"muted":false,"pinned":false,"isGroup":true,"folder":"",
         "avatarMembers":[{"id":"2","name":"Bob","avatarURL":""}]}
        """
        let row = try JSONDecoder().decode(InstagramThread.self, from: Data(json.utf8))
        XCTAssertEqual(row.conversation.avatarMembers?.map(\.name), ["Bob"])
        XCTAssertNil(row.conversation.avatarURL)
    }
}
