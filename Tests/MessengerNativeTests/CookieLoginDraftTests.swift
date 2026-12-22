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
}
