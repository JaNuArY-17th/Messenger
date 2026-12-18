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

    @Test func capabilitiesReflectSDKIntegration() {
        #expect(MessagingCapabilities.zalo.contains(.pinning))
        #expect(MessagingCapabilities.zalo.contains(.outboxResolution))
        #expect(!MessagingCapabilities.zalo.contains(.attachments))
        #expect(MessagingCapabilities.zalo.contains([.replies, .textRepliesOnly]))
    }

    @Test func restrictsCDNHosts() {
        #expect(ZaloMediaLoader.accepts(URL(string: "https://s120.avatar.zaloapp.com/a")!))
        #expect(ZaloMediaLoader.accepts(URL(string: "https://photo.zadn.vn/a")!))
        for value in ["http://zadn.vn/a", "https://zadn.vn.evil.test/a",
                      "https://user@zaloapp.com/a", "https://zadn.vn:444/a"] {
            #expect(!ZaloMediaLoader.accepts(URL(string: value)!))
        }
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
