import Foundation
import Testing
@testable import MessengerNative

struct CallAdapterTests {
    @Test func messengerRoutes() {
        let adapter = MessengerCallAdapter()
        #expect(adapter.destinationURL(href: "/e2ee/t/123/")?.path == "/e2ee/t/123")
        #expect(adapter.destinationURL(href: "https://evil.example/t/123/") == nil)
        #expect(adapter.destinationURL(href: "//evil.example/t/123/") == nil)
        #expect(adapter.destinationURL(href: "/t/not-an-id/") == nil)
    }

    @Test func messengerCredentialPlatformsAndCookieDomains() {
        let adapter = MessengerCallAdapter()
        #expect(adapter.acceptsCredentialPlatform("messenger"))
        #expect(adapter.acceptsCredentialPlatform("messenger-lite-android"))
        #expect(adapter.acceptsCredentialPlatform("facebook"))
        #expect(adapter.acceptsCredentialPlatform("Facebook-Web"))
        #expect(!adapter.acceptsCredentialPlatform("instagram"))
        #expect(!adapter.acceptsCredentialPlatform("zalo"))
        #expect(adapter.cookieDomains.contains(".messenger.com"))
        #expect(adapter.cookieDomains.contains(".facebook.com"))
        #expect(adapter.allowedCookieNames.contains("c_user"))
        #expect(adapter.allowedCookieNames.contains("xs"))
        #expect(adapter.allowedCookieNames.contains("datr"))
    }

    @Test func messengerThreadMatchingAcrossE2EE() {
        let adapter = MessengerCallAdapter()
        let plain = URL(string: "https://www.messenger.com/t/123456/")!
        let e2ee = URL(string: "https://www.messenger.com/e2ee/t/123456/")!
        let other = URL(string: "https://www.messenger.com/t/999999/")!
        #expect(adapter.matchesThread(url: e2ee, destination: plain))
        #expect(adapter.matchesThread(url: plain, destination: e2ee))
        #expect(!adapter.matchesThread(url: other, destination: plain))
    }

    @Test func navigationPolicies() {
        let messenger = MessengerCallAdapter()
        #expect(messenger.allowsNavigation(URL(string: "https://www.messenger.com/t/123/")!))
        #expect(messenger.allowsNavigation(URL(string: "https://www.facebook.com/login/")!))
        #expect(messenger.allowsNavigation(URL(string: "https://web.facebook.com/")!))
        #expect(!messenger.allowsNavigation(URL(string: "http://www.messenger.com/t/123/")!))
        #expect(!messenger.allowsNavigation(URL(string: "https://www.messenger.com:8443/t/123/")!))
        #expect(!messenger.allowsNavigation(URL(string: "https://evil.example/t/123/")!))

        let instagram = InstagramCallAdapter()
        #expect(instagram.allowsNavigation(URL(string: "https://www.instagram.com/direct/t/123/")!))
        #expect(instagram.cookieDomains == [".instagram.com"])
        #expect(instagram.acceptsCredentialPlatform("instagram"))
        #expect(!instagram.acceptsCredentialPlatform("messenger"))
    }

    @Test func instagramRoutes() {
        let adapter = InstagramCallAdapter()
        #expect(adapter.destinationURL(href: "https://www.instagram.com/direct/t/123/")?.path == "/direct/t/123")
        #expect(adapter.destinationURL(href: "https://www.instagram.com.evil.example/direct/t/123/") == nil)
        #expect(adapter.destinationURL(href: "http://www.instagram.com/direct/t/123/") == nil)
    }
}
