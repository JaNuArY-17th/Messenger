import XCTest
@testable import MessengerNative

final class MessengerContactsTests: XCTestCase {
    func testDecodeMessengerContactsDirectory() throws {
        let json = """
        {
          "contacts": [
            {
              "id": "101",
              "name": "Tuan Nguyen",
              "avatarURL": "https://example.com/tuan.jpg",
              "hasThread": true,
              "lastActivityMs": 1700000000123
            }
          ],
          "groups": [
            {
              "id": "201",
              "title": "Group Chat",
              "avatarURL": "",
              "memberCount": 6,
              "updatedAt": 1700000000500
            }
          ]
        }
        """
        let directory = try JSONDecoder().decode(MessengerContactsDirectory.self, from: Data(json.utf8))
        XCTAssertEqual(directory.contacts.count, 1)
        XCTAssertEqual(directory.contacts[0].id, "101")
        XCTAssertEqual(directory.contacts[0].name, "Tuan Nguyen")
        XCTAssertTrue(directory.contacts[0].hasThread)
        XCTAssertEqual(directory.groups.count, 1)
        XCTAssertEqual(directory.groups[0].id, "201")
        XCTAssertEqual(directory.groups[0].memberCount, 6)
    }

    @MainActor
    func testSwitchFolderContactsPreservesThreadsAndOpenDirectSwitchesToChats() {
        let store = MessengerStore()
        let direct = Conversation(id: "101", href: "/t/101", title: "Tuan Nguyen", snippet: "Hi", timestampText: "")
        store.threads = [direct]

        store.switchFolder(.contacts)
        XCTAssertEqual(store.selectedFolder, .contacts)
        XCTAssertEqual(store.threads.count, 1)

        store.openDirectChat(userID: "101", name: "Tuan Nguyen", avatarURL: nil)
        XCTAssertEqual(store.selectedFolder, .chats)
        XCTAssertEqual(store.selectedThreadID, "101")
    }

    @MainActor
    func testOpenGroupFromContactsSwitchesToChatsAndSelectsGroup() {
        let store = MessengerStore()
        store.switchFolder(.contacts)
        let group = MessengerGroupItem(id: "201", title: "Study Group", avatarURL: "", memberCount: 4, updatedAt: 1700000000000)

        store.openGroupFromContacts(group)
        XCTAssertEqual(store.selectedFolder, .chats)
        XCTAssertEqual(store.selectedThreadID, "201")
        XCTAssertEqual(store.threads.first?.title, "Study Group")
    }
}
