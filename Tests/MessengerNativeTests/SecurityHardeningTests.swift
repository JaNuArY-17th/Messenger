import Foundation
import Testing
@testable import MessengerNative

@Suite("Security Hardening")
struct SecurityHardeningTests {
    @Test("SafeURLOpener allows only http/https with host")
    func externalURLValidation() {
        #expect(SafeURLOpener.isAllowedExternalURL(URL(string: "https://example.com/path")!))
        #expect(SafeURLOpener.isAllowedExternalURL(URL(string: "http://example.com")!))

        #expect(!SafeURLOpener.isAllowedExternalURL(URL(string: "file:///etc/passwd")!))
        #expect(!SafeURLOpener.isAllowedExternalURL(URL(string: "smb://server/share")!))
        #expect(!SafeURLOpener.isAllowedExternalURL(URL(string: "javascript:alert(1)")!))
        #expect(!SafeURLOpener.isAllowedExternalURL(URL(string: "zalo-mention://123")!))
        #expect(!SafeURLOpener.isAllowedExternalURL(URL(string: "https://")!))
    }

    @Test("CustomStickerStore rejects path traversal filenames")
    func customStickerFilenameContainment() {
        let parent = URL(fileURLWithPath: "/tmp/CustomStickers/assets", isDirectory: true)
        #expect(CustomStickerStore.safeChildURL(parent: parent, filename: "abc.png") != nil)

        #expect(CustomStickerStore.safeChildURL(parent: parent, filename: "../secret.png") == nil)
        #expect(CustomStickerStore.safeChildURL(parent: parent, filename: "sub/abc.png") == nil)
        #expect(CustomStickerStore.safeChildURL(parent: parent, filename: "..") == nil)
        #expect(CustomStickerStore.safeChildURL(parent: parent, filename: "") == nil)
    }
}
