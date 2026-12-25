import Foundation
import Testing
@testable import MessengerNative

@MainActor
struct CookieLoginDraftTests {
    private let messenger = "Cookie: c_user=123; xs=example==; datr=device; sb=browser; fr=fresh; unrelated=ignore"
    private let instagram = #"{"sessionid":"example","csrftoken":"test","ds_user_id":"42","mid":"test","extra":"ignore"}"#

    @Test func invalidPasteReplacesPreviousDraft() {
        let draft = CookieLoginDraft()
        for text in [nil, "", "   ", "unrelated text", "c_user=123; xs=abc", "c_user=oops; xs=x; datr=d"] {
            draft.paste(messenger, for: .messenger)
            #expect(draft.canSubmit)
            draft.paste(text, for: .messenger)
            #expect(!draft.canSubmit)
            #expect(draft.submit { _ in Issue.record("Unexpected sign-in") } == nil)
        }
    }

    @Test func refusesWrongAndMixedPlatforms() {
        let draft = CookieLoginDraft()
        draft.paste(messenger, for: .instagram)
        #expect(draft.status == .wrongPlatform)
        draft.paste(instagram, for: .messenger)
        #expect(draft.status == .wrongPlatform)
        for provider in [MessagingProviderID.instagram, .messenger] {
            draft.paste(messenger + "; sessionid=abc; csrftoken=test; ds_user_id=42", for: provider)
            #expect(draft.status == .wrongPlatform)
            #expect(!draft.canSubmit)
        }
    }

    @Test func submitsOnceAndKeepsOnlyProviderFields() async throws {
        let draft = CookieLoginDraft()
        draft.paste(messenger, for: .messenger)
        #expect(draft.status == .ready)
        let first = try #require(draft.submit { cookies in
            #expect(cookies == ["xs": "example==", "c_user": "123", "datr": "device", "sb": "browser", "fr": "fresh"])
        })
        #expect(draft.status == .submitting)
        draft.paste(instagram, for: .instagram)
        #expect(draft.submit { _ in Issue.record("Duplicate sign-in") } == nil)
        await first.value
        #expect(draft.status == .empty)
        #expect(!draft.canSubmit)
        draft.paste(instagram, for: .instagram)
        let second = try #require(draft.submit { cookies in
            #expect(Set(cookies.keys) == ["sessionid", "csrftoken", "ds_user_id", "mid"])
        })
        await second.value
        #expect(draft.status == .empty)
    }

    @Test func retryWithoutRepastingOnlyOnTransientFailure() async throws {
        let draft = CookieLoginDraft()
        draft.paste(instagram, for: .instagram)
        let offline = try #require(draft.submit { _ in throw BackendTransportError.httpFailure(503, "offline") })
        await offline.value
        #expect(draft.status == .retry)
        #expect(draft.canSubmit)
        let rejected = try #require(draft.submit { _ in throw BackendTransportError.httpFailure(401, "invalid") })
        await rejected.value
        #expect(draft.status == .rejected)
        #expect(!draft.canSubmit)
    }

    @Test func dismissCancelsAndIgnoresStaleResults() async throws {
        let draft = CookieLoginDraft()
        draft.paste(messenger, for: .messenger)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let old = try #require(draft.submit { _ in
            signal.yield()
            signal.finish()
            try await Task.sleep(for: .seconds(1))
        })
        for await _ in started { break }
        draft.clear()
        #expect(old.isCancelled)
        #expect(!draft.canSubmit)
        draft.paste(instagram, for: .instagram)
        await old.value
        #expect(draft.status == .ready)
        draft.clear()
        #expect(draft.status == .empty)
    }

    @Test func updateFieldKeepsAuxiliaryCookiesAndOmitsBlankFields() async throws {
        let draft = CookieLoginDraft()
        draft.updateField("c_user", value: "123", for: .messenger)
        draft.updateField("xs", value: "token", for: .messenger)
        draft.updateField("datr", value: "device", for: .messenger)
        draft.updateField("sb", value: "browser", for: .messenger)
        draft.updateField("fr", value: "   ", for: .messenger)
        draft.updateField("wd", value: "1920x1080", for: .messenger)
        #expect(draft.status == .ready)
        let messengerTask = try #require(draft.submit { cookies in
            #expect(cookies == ["c_user": "123", "xs": "token", "datr": "device", "sb": "browser", "wd": "1920x1080"])
        })
        await messengerTask.value

        draft.updateField("sessionid", value: "sess", for: .instagram)
        draft.updateField("csrftoken", value: "csrf", for: .instagram)
        draft.updateField("ds_user_id", value: "42", for: .instagram)
        draft.updateField("mid", value: "mid-val", for: .instagram)
        draft.updateField("ig_did", value: "did-val", for: .instagram)
        draft.updateField("rur", value: "", for: .instagram)
        #expect(draft.status == .ready)
        let igTask = try #require(draft.submit { cookies in
            #expect(cookies == ["sessionid": "sess", "csrftoken": "csrf", "ds_user_id": "42", "mid": "mid-val", "ig_did": "did-val"])
        })
        await igTask.value
    }

    @Test func adoptSetsCookiesAndStatusForBothProviders() async throws {
        let draft = CookieLoginDraft()

        // Messenger: missing required datr -> .incomplete
        draft.adopt(["c_user": "123", "xs": "token"], for: .messenger)
        #expect(draft.status == .incomplete)
        #expect(!draft.canSubmit)

        // Messenger: complete + extra ignored key -> .ready & auto-submit carries only allowed cookies
        draft.adopt(["c_user": "123", "xs": "token", "datr": "device", "sb": "browser", "extra": "ignore"], for: .messenger)
        #expect(draft.status == .ready)
        #expect(draft.canSubmit)
        var submittedMessenger: [String: String]?
        let msgTask = try #require(draft.submit { cookies in
            submittedMessenger = cookies
        })
        await msgTask.value
        #expect(submittedMessenger == ["c_user": "123", "xs": "token", "datr": "device", "sb": "browser"])
        #expect(draft.status == .empty)

        // Instagram: missing ds_user_id -> .incomplete
        draft.adopt(["sessionid": "sess", "csrftoken": "csrf"], for: .instagram)
        #expect(draft.status == .incomplete)
        #expect(!draft.canSubmit)

        // Instagram: complete -> .ready & auto-submit
        draft.adopt(["sessionid": "sess", "csrftoken": "csrf", "ds_user_id": "42", "mid": "mid-val", "other": "drop"], for: .instagram)
        #expect(draft.status == .ready)
        var submittedIG: [String: String]?
        let igTask = try #require(draft.submit { cookies in
            submittedIG = cookies
        })
        await igTask.value
        #expect(submittedIG == ["sessionid": "sess", "csrftoken": "csrf", "ds_user_id": "42", "mid": "mid-val"])

        // Empty dict -> .empty, unsupported provider -> .wrongPlatform
        draft.adopt([:], for: .messenger)
        #expect(draft.status == .empty)
        draft.adopt(["c_user": "123", "xs": "token", "datr": "device"], for: .zalo)
        #expect(draft.status == .wrongPlatform)
    }

    @Test func defaultBrowserImportServiceBuildsArgsAndValidatesJSON() {
        let args = DefaultBrowserCookieImportService.buildHelperArguments(
            site: "messenger",
            browserAppURL: URL(fileURLWithPath: "/Applications/Microsoft Edge.app")
        )
        #expect(args == ["cookie-import", "--from-default-browser", "--site", "messenger", "--browser-app", "/Applications/Microsoft Edge.app"])

        let msgJSON = #"[{"name":"c_user","value":"123"},{"name":"xs","value":"token"},{"name":"datr","value":"device"}]"#
        #expect(DefaultBrowserCookieImportService.validateCookies(from: msgJSON, for: .messenger) == ["c_user": "123", "xs": "token", "datr": "device"])
        #expect(DefaultBrowserCookieImportService.validateCookies(from: msgJSON, for: .instagram) == nil)

        let igJSON = #"[{"name":"sessionid","value":"s"},{"name":"csrftoken","value":"c"},{"name":"ds_user_id","value":"42"}]"#
        #expect(DefaultBrowserCookieImportService.validateCookies(from: igJSON, for: .instagram) == ["sessionid": "s", "csrftoken": "c", "ds_user_id": "42"])
        #expect(DefaultBrowserCookieImportService.validateCookies(from: igJSON, for: .messenger) == nil)
    }

    @Test func defaultBrowserImportServiceClassifiesPermissionAndKeychainErrors() {
        #expect(DefaultBrowserCookieImportService.classifyHelperError("permission_denied: cannot read Edge data") == .permissionDenied)
        #expect(DefaultBrowserCookieImportService.classifyHelperError("keychain_denied: timed out") == .keychainDenied)
        #expect(DefaultBrowserCookieImportService.classifyHelperError("timed out waiting for instagram browser sign-in") == .helperFailed("timed out waiting for instagram browser sign-in"))
    }
}
