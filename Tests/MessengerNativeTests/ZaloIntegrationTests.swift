import Foundation
import SwiftUI
import Testing
@testable import MessengerNative

struct ZaloIntegrationTests {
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
