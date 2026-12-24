import Foundation
import SwiftUI
import Testing
@testable import MessengerNative

struct ZaloIntegrationTests {
    @Test @MainActor func signingOutOneAccountKeepsOtherSessions() async throws {
        let suite = "zalo-signout-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let secondSlot = UUID().uuidString
        let slots = [ZaloAccountSlot(id: "default", name: "First", accountID: "test-first"),
                     ZaloAccountSlot(id: secondSlot, name: "Second", accountID: "test-second")]
        defaults.set(try JSONEncoder().encode(slots), forKey: "zalo.accountSlots.v1")
        defaults.set("default", forKey: "zalo.selectedAccountSlot.v1")
        let coordinator = ZaloAccountCoordinator(userDefaults: defaults)
        coordinator.storesBySlot["default"]?.account = "test-first"
        coordinator.storesBySlot[secondSlot]?.account = "test-second"

        enum LogoutFailure: Error { case unavailable }
        do {
            try await coordinator.signOut(slot: "default", performLogout: { _ in throw LogoutFailure.unavailable })
            Issue.record("Expected logout to fail")
        } catch LogoutFailure.unavailable {
            #expect(coordinator.selectedSlotID == "default")
            #expect(coordinator.connectedStores.count == 2)
        }
        try await coordinator.signOut(slot: "default", performLogout: { _ in })
        #expect(coordinator.selectedSlotID == secondSlot)
        #expect(coordinator.connectedStores.compactMap(\.account) == ["test-second"])

        try await coordinator.signOut(slot: secondSlot, performLogout: { _ in })
        #expect(coordinator.connectedStores.isEmpty)
        #expect(coordinator.selectedSlotID == "default")
        #expect(coordinator.storesBySlot[secondSlot] == nil)
    }

    @Test @MainActor func hiddenThreadsRequireUnlockAndStayOutOfChats() {
        let store = ZaloStore()
        let visible = Conversation(id: "u-visible", href: "", title: "Visible", snippet: "", timestampText: "")
        let hidden = Conversation(id: "u-hidden", href: "", title: "Hidden", snippet: "", timestampText: "")
        store.threads = [visible, hidden]
        store.hiddenZaloThreads = [hidden]

        #expect(store.filteredThreads.map(\.id) == [visible.id])
        store.selectedFolder = .hidden
        #expect(store.filteredThreads.isEmpty)
        store.hiddenThreadsUnlocked = true
        #expect(store.filteredThreads.map(\.id) == [hidden.id])
        store.selectedFolder = .chats
        #expect(store.filteredThreads.map(\.id) == [visible.id])
        store.selectedFolder = .hidden
        store.lockHiddenThreads()
        #expect(store.selectedFolder == .chats)
        #expect(store.filteredThreads.map(\.id) == [visible.id])
    }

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

    @Test @MainActor func zaloContactsFolderAndCapabilities() {
        #expect(MessagingCapabilities.zalo.contains(.contacts))
        #expect(!MessagingCapabilities.messenger.contains(.contacts))
        #expect(L10n(language: .vietnamese).folderTitle(.contacts) == "Danh bạ")
        #expect(L10n(language: .english).folderTitle(.contacts) == "Contacts")

        let store = ZaloStore()
        #expect(store.selectedFolder == .chats)
        store.switchFolder(.contacts)
        #expect(store.selectedFolder == .contacts)
        store.switchFolder(.archive)
        #expect(store.selectedFolder == .contacts)
    }

    @Test func fileTypeBadgeResolvesDocumentTypes() {
        #expect(ZaloFileTypeBadge.resolve(filename: "BaoGia.docx").label == "W")
        #expect(ZaloFileTypeBadge.resolve(filename: "ThuyetTrinh.pdf").label == "PDF")
        #expect(ZaloFileTypeBadge.resolve(filename: "Data.xlsx").label == "X")
        #expect(ZaloFileTypeBadge.resolve(filename: "Slide.pptx").label == "P")
        #expect(ZaloFileTypeBadge.resolve(filename: "Archive.zip").label == "ZIP")
        #expect(ZaloFileTypeBadge.resolve(filename: "index.html").label == "</>")
    }

    @Test func zaloExportGuideImageLoadsFromBundle() {
        let image = ZaloGuideImageLoader.loadGuideImage()
        #expect(image != nil)
        #expect((image?.size.width ?? 0) > 0)
        #expect((image?.size.height ?? 0) > 0)
    }

    @Test @MainActor func postLoginImportPromptStateResetsOnSignOut() {
        let store = ZaloStore()
        #expect(store.needsPostLoginImportPrompt == false)
        store.account = "12345"
        store.needsPostLoginImportPrompt = true
        store.signOut()
        #expect(store.needsPostLoginImportPrompt == false)
        #expect(store.account == nil)
    }
}
