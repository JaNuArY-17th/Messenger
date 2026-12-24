import Foundation
import SwiftUI
import Testing
@testable import MessengerNative

struct ZaloIntegrationTests {
    @Test func decodesThreadCategoriesAndOptionalStrangerState() throws {
        let known = try JSONDecoder().decode(ZaloThread.self, from: Data(#"""
        {"id":"u-1","title":"A","avatarURL":"","snippet":"","updatedAt":1,"unread":false,"isGroup":false,"muted":false,"pinned":false,"categories":[{"id":"c1","name":"Work","color":"#1677FF","position":2}],"isStranger":true}
        """#.utf8))
        #expect(known.categories?.map(\.id) == ["c1"])
        #expect(known.isStranger == true)
        let unknown = try JSONDecoder().decode(ZaloThread.self, from: Data(#"{"id":"u-2","title":"B","avatarURL":"","snippet":"","updatedAt":1,"unread":false,"isGroup":false,"muted":false,"pinned":false}"#.utf8))
        #expect(unknown.isStranger == nil)
    }

    @Test @MainActor func selectedCategoryFiltersUseAnyMatch() {
        let store = ZaloStore()
        let first = Conversation(id: "u-1", href: "", title: "A", snippet: "", timestampText: "")
        let second = Conversation(id: "u-2", href: "", title: "B", snippet: "", timestampText: "")
        store.threads = [first, second]
        store.threadCategories = ["u-1": [ZaloCategory(id: "a", name: "A", color: "#EF4444", position: 0)],
                                  "u-2": [ZaloCategory(id: "b", name: "B", color: "#1677FF", position: 1)]]
        store.selectedZaloCategoryIDs = ["a", "b"]
        #expect(store.filteredThreads.map(\.id) == ["u-1", "u-2"])
        store.selectedZaloCategoryIDs = ["b"]
        #expect(store.filteredThreads.map(\.id) == ["u-2"])
    }

    @Test func decodesZaloToolsContracts() throws {
        let decoder = JSONDecoder()
        let reminder = try decoder.decode(ZaloReminder.self, from: Data(#"{"id":"r1","title":"Meeting","startTime":123456}"#.utf8))
        #expect(reminder.id == "r1")
        let scheduled = try decoder.decode(ZaloScheduledMessage.self, from: Data(#"{"id":"s1","threadID":"u-1","body":"Hello","sendAt":123456,"state":"pending"}"#.utf8))
        #expect(scheduled.threadID == "u-1")
        let quick = try decoder.decode(ZaloQuickMessage.self, from: Data(#"{"id":1,"keyword":"hello","type":0,"message":{"title":"Hello"}}"#.utf8))
        #expect(quick.message.title == "Hello")
        let outbox = try decoder.decode(UncertainSend.self, from: Data(#"{"clientRequestID":"r","threadID":"u-1","body":"Hello","createdAt":123456}"#.utf8))
        #expect(outbox.createdAt == 123456)
    }
    @Test @MainActor func groupAvatarMembersSurviveMapping() throws {
        let data = Data("""
        {"id":"g-1","title":"Team","avatarURL":"","snippet":"Hi","updatedAt":1700000000000,
         "unread":false,"isGroup":true,"muted":false,"pinned":false,
         "members":[{"id":"1","name":"An","avatarURL":""},{"id":"2","name":"Bình","avatarURL":""},{"id":"3","name":"Chi","avatarURL":""}]}
        """.utf8)
        let thread = try JSONDecoder().decode(ZaloThread.self, from: data).conversation
        #expect(thread.avatarURL == nil)
        #expect(thread.avatarMembers?.map(\.id) == ["1", "2", "3"])
        let roundTrip = try JSONDecoder().decode(Conversation.self, from: JSONEncoder().encode(thread))
        #expect(roundTrip.avatarMembers == thread.avatarMembers)
        let renderer = ImageRenderer(content: ConversationAvatarView(
            urlString: thread.avatarURL, title: thread.title, members: thread.avatarMembers, size: 88
        ))
        let image = try #require(renderer.nsImage)
        #expect(image.size.width == 88)
        if let path = ProcessInfo.processInfo.environment["ZALO_AVATAR_PREVIEW_PATH"],
           let tiff = image.tiffRepresentation {
            try tiff.write(to: URL(fileURLWithPath: path))
        }
    }

    @Test @MainActor func capabilitiesReflectSDKIntegration() {
        #expect(ZaloAdapter().capabilities == .zalo)
        #expect(MessagingCapabilities.zalo.contains([.pinning, .outboxResolution, .replies, .reactions, .unsending, .deletion, .forwarding, .mentions, .groups, .groupManagement, .polls, .blocking, .stickers, .attachments]))
        #expect(!MessagingCapabilities.zalo.contains(.textRepliesOnly))
    }

    @Test func restrictsCDNHosts() {
        #expect(ZaloMediaLoader.accepts(URL(string: "https://s120.avatar.zaloapp.com/a")!))
        #expect(ZaloMediaLoader.accepts(URL(string: "https://photo.zadn.vn/a")!))
        #expect(ZaloMediaLoader.accepts(URL(string: "https://photo-stal-32.zdn.vn/no/jxl/a.jxl")!))
        #expect(ZaloMediaLoader.accepts(URL(string: "https://dlmd.me/abc/doc.pdf")!))
        #expect(ZaloMediaLoader.accepts(URL(string: "https://dlfl.vn/abc/file.docx")!))
        for value in ["http://zadn.vn/a", "https://zadn.vn.evil.test/a",
                      "https://user@zaloapp.com/a", "https://zadn.vn:444/a"] {
            #expect(!ZaloMediaLoader.accepts(URL(string: value)!))
        }
    }

    @Test func decodesRichLinksWithoutDuplicatingBody() throws {
        let data = Data("""
        {"id":"1","senderID":"7","senderName":"News","body":"Main","timestamp":1000,"outgoing":false,
         "attachments":[{"id":"a","kind":"link","url":"https://example.com/a","title":"Main"},
                        {"id":"b","kind":"link","url":"https://example.com/b","title":"Second","compact":true}]}
        """.utf8)
        let message = try JSONDecoder().decode(ZaloMessage.self, from: data).message(previous: nil)
        #expect(message.text.isEmpty)
        #expect(message.attachments.count == 2)
        #expect(message.attachments.last?.compact == true)
    }

    @Test func decodesAndOrdersMessages() throws {
        let data = Data("""
        {"messages":[
          {"id":"2","senderID":"42","senderName":"Me","body":"Hi","timestamp":2000,"outgoing":true,"attachments":[]},
          {"id":"1","senderID":"7","senderName":"Alice","body":"Hello","timestamp":1000,"outgoing":false,"attachments":[]}
        ],"hasMore":false}
        """.utf8)
        let page = try JSONDecoder().decode(ZaloPage.self, from: data)
        let messages = ZaloMessage.ordered(page.messages)
        #expect(messages.map(\.id) == ["1", "2"])
        #expect(messages.last?.isOutgoing == true)
    }
}
