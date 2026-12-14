import Foundation
import XCTest
@testable import MessengerNative

final class BridgeDecodingTests: XCTestCase {
    func testDecodeProfileMetadataAndLegacyProfilePayload() throws {
        let fullJSON = """
        {
          "type": "profile",
          "profile": {
            "name": "Long",
            "avatarURL": "https://example.com/avatar.jpg",
            "username": "NHL0000L",
            "nickname": "Long Nguyễn"
          }
        }
        """.data(using: .utf8)!

        let fullPayload = try JSONDecoder().decode(BridgePayload.self, from: fullJSON)
        let fullProfile = try XCTUnwrap(fullPayload.profile)
        XCTAssertEqual(fullProfile.name, "Long")
        XCTAssertEqual(fullProfile.avatarURL, "https://example.com/avatar.jpg")
        XCTAssertEqual(fullProfile.username, "NHL0000L")
        XCTAssertEqual(fullProfile.nickname, "Long Nguyễn")

        let legacyJSON = """
        {
          "type": "profile",
          "profile": { "name": "Long", "avatarURL": null }
        }
        """.data(using: .utf8)!
        let legacyPayload = try JSONDecoder().decode(BridgePayload.self, from: legacyJSON)
        let legacyProfile = try XCTUnwrap(legacyPayload.profile)
        XCTAssertEqual(legacyProfile.name, "Long")
        XCTAssertNil(legacyProfile.username)
        XCTAssertNil(legacyProfile.nickname)
    }

    func testDecodeThreadsPayload() throws {
        let json = """
        {
          "type": "threads",
          "unreadTitleCount": 3,
          "threads": [
            {
              "id": "7015886435199386",
              "href": "/e2ee/t/7015886435199386/",
              "title": "Test User",
              "snippet": "Hello world",
              "timestampText": "2m",
              "avatarURL": "https://example.com/a.jpg",
              "isUnread": true,
              "isActive": true,
              "isE2EE": true
            }
          ]
        }
        """.data(using: .utf8)!

        let payload = try JSONDecoder().decode(BridgePayload.self, from: json)
        XCTAssertEqual(payload.type, "threads")
        XCTAssertEqual(payload.unreadTitleCount, 3)
        XCTAssertEqual(payload.threads?.count, 1)
        XCTAssertEqual(payload.threads?.first?.isE2EE, true)
        XCTAssertEqual(payload.threads?.first?.isUnread, true)
    }

    func testDecodeMessagesWithReplyAndReactions() throws {
        let json = """
        {
          "type": "messages",
          "activeHeader": {
            "threadId": "7015886435199386",
            "href": "/e2ee/t/7015886435199386/",
            "title": "Self Chat",
            "subtitle": "End-to-end encrypted",
            "isE2EE": true
          },
          "messages": [
            {
              "id": "0_o_hi_0",
              "domIndex": 0,
              "senderName": "You",
              "isOutgoing": true,
              "text": "Chào buổi tối!",
              "timestampText": "18:45",
              "sectionTimestamp": "Today 18:45",
              "attachments": [],
              "reactions": [
                { "emoji": "❤️", "count": 2 }
              ],
              "replyTo": {
                "senderName": "You replied to yourself",
                "snippet": "Original message"
              },
              "deliveryStatus": "Đã gửi",
              "isOptimistic": false
            }
          ]
        }
        """.data(using: .utf8)!

        let payload = try JSONDecoder().decode(BridgePayload.self, from: json)
        XCTAssertEqual(payload.messages?.count, 1)
        let msg = try XCTUnwrap(payload.messages?.first)
        XCTAssertEqual(msg.reactions.first?.emoji, "❤️")
        XCTAssertEqual(msg.reactions.first?.count, 2)
        XCTAssertEqual(msg.replyTo?.snippet, "Original message")
        XCTAssertEqual(msg.deliveryStatus, "Đã gửi")
    }

    func testMessagesCanBeDecodedFromRouteThreadIDBeforeHeaderIsAvailable() throws {
        let json = """
        {
          "type": "messages",
          "protocolVersion": 1,
          "threadID": "7015886435199386",
          "messages": [
            { "id": "m1", "domIndex": 0, "senderName": "A", "isOutgoing": false, "text": "Ready" }
          ]
        }
        """.data(using: .utf8)!
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])

        let payload = try BridgeCodec.decodePayload(from: object)
        XCTAssertEqual(payload.threadID, "7015886435199386")
        XCTAssertNil(payload.activeHeader)
        XCTAssertEqual(payload.messages?.map(\.id), ["m1"])
    }

    @MainActor
    func testOptimisticMessageReconciliation() {
        let opt1 = ChatMessage(
            id: "opt_1",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "Test message",
            isOptimistic: true
        )
        let opt2 = ChatMessage(
            id: "opt_2",
            domIndex: 1,
            senderName: "You",
            isOutgoing: true,
            text: "Still sending",
            isOptimistic: true
        )
        let confirmed = ChatMessage(
            id: "dom_0",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "Test message",
            isOptimistic: false
        )

        let merged = MessengerStore.reconcileMessages(existing: [opt1, opt2], incoming: [confirmed])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].id, "dom_0")
        XCTAssertEqual(merged[1].id, "opt_2")
        XCTAssertTrue(merged[1].isOptimistic)
    }

    @MainActor
    func testStaleOptimisticMessagesArePrunedAfterTwelveSeconds() {
        let stale = ChatMessage(
            id: "opt_stale",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "Stuck sending",
            isOptimistic: true,
            optimisticCreatedAt: Date().addingTimeInterval(-13)
        )
        let fresh = ChatMessage(
            id: "opt_fresh",
            domIndex: 1,
            senderName: "You",
            isOutgoing: true,
            text: "Still fresh",
            isOptimistic: true,
            optimisticCreatedAt: Date().addingTimeInterval(-5)
        )
        let confirmed = ChatMessage(
            id: "dom_0",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "Delivered",
            isOptimistic: false
        )

        let merged = MessengerStore.reconcileMessages(existing: [stale, fresh], incoming: [confirmed])
        XCTAssertEqual(merged.map(\.id), ["dom_0", "opt_fresh"])
    }

    func testDecodeMutedThreadAndSearchResultsAndTyping() throws {
        let searchJSON = """
        {
          "type": "searchResults",
          "searchResults": [
            { "index": 0, "title": "Nguyễn Hoàng Long", "avatarURL": "https://example.com/u.jpg" }
          ]
        }
        """.data(using: .utf8)!
        let searchPayload = try JSONDecoder().decode(BridgePayload.self, from: searchJSON)
        XCTAssertEqual(searchPayload.searchResults?.count, 1)
        XCTAssertEqual(searchPayload.searchResults?.first?.title, "Nguyễn Hoàng Long")

        let typingJSON = """
        { "type": "typing", "isTyping": true }
        """.data(using: .utf8)!
        let typingPayload = try JSONDecoder().decode(BridgePayload.self, from: typingJSON)
        XCTAssertEqual(typingPayload.isTyping, true)

        let mutedJSON = """
        {
          "id": "12345",
          "href": "/t/12345/",
          "title": "Muted Group",
          "snippet": "Hey",
          "timestampText": "5m",
          "isMuted": true
        }
        """.data(using: .utf8)!
        let thread = try JSONDecoder().decode(ThreadItem.self, from: mutedJSON)
        XCTAssertTrue(thread.isMuted)
        XCTAssertFalse(thread.isUnread)
    }

    func testDecodeAuthPromptPayloads() throws {
        let loginFormJSON = """
        {
          "type": "authState",
          "authStatus": "needsLogin",
          "authPrompt": {
            "stage": "loginForm",
            "title": "Sign in to Messenger",
            "message": "Enter your credentials to continue.",
            "errorMessage": null,
            "continueAsName": null,
            "requiresCodeInput": false,
            "canSwitchAccount": false
          }
        }
        """.data(using: .utf8)!

        let loginPayload = try JSONDecoder().decode(BridgePayload.self, from: loginFormJSON)
        let loginPrompt = try XCTUnwrap(loginPayload.authPrompt)
        XCTAssertEqual(loginPayload.type, "authState")
        XCTAssertEqual(loginPrompt.stage, "loginForm")
        XCTAssertEqual(loginPrompt.title, "Sign in to Messenger")
        XCTAssertEqual(loginPrompt.message, "Enter your credentials to continue.")
        XCTAssertNil(loginPrompt.errorMessage)
        XCTAssertFalse(loginPrompt.requiresCodeInput)

        let continueAsJSON = """
        {
          "type": "authState",
          "authStatus": "needsLogin",
          "authPrompt": {
            "stage": "continueAs",
            "title": "Welcome Back",
            "message": "Continue with your saved session.",
            "errorMessage": null,
            "continueAsName": "Alex Nguyen",
            "requiresCodeInput": false,
            "canSwitchAccount": true
          }
        }
        """.data(using: .utf8)!

        let continueAsPayload = try JSONDecoder().decode(BridgePayload.self, from: continueAsJSON)
        let continueAsPrompt = try XCTUnwrap(continueAsPayload.authPrompt)
        XCTAssertEqual(continueAsPrompt.stage, "continueAs")
        XCTAssertEqual(continueAsPrompt.continueAsName, "Alex Nguyen")
        XCTAssertTrue(continueAsPrompt.canSwitchAccount)
        XCTAssertFalse(continueAsPrompt.requiresCodeInput)

        let twoFactorJSON = """
        {
          "type": "authState",
          "authStatus": "needsLogin",
          "authPrompt": {
            "stage": "twoFactor",
            "title": "Two-Factor Verification",
            "message": "Enter the 6-digit code from your authenticator app.",
            "errorMessage": "Invalid verification code. Please try again.",
            "continueAsName": null,
            "requiresCodeInput": true,
            "canSwitchAccount": false
          }
        }
        """.data(using: .utf8)!

        let twoFactorPayload = try JSONDecoder().decode(BridgePayload.self, from: twoFactorJSON)
        let twoFactorPrompt = try XCTUnwrap(twoFactorPayload.authPrompt)
        XCTAssertEqual(twoFactorPrompt.stage, "twoFactor")
        XCTAssertTrue(twoFactorPrompt.requiresCodeInput)
        XCTAssertEqual(twoFactorPrompt.errorMessage, "Invalid verification code. Please try again.")

        let e2eePinJSON = """
        {
          "type": "authState",
          "authStatus": "needsLogin",
          "authPrompt": {
            "stage": "e2eePin",
            "title": "Unlock Encrypted Chats",
            "message": "Enter your 6-digit PIN.",
            "errorMessage": null,
            "continueAsName": null,
            "requiresCodeInput": true,
            "canSwitchAccount": false
          }
        }
        """.data(using: .utf8)!

        let e2eePayload = try JSONDecoder().decode(BridgePayload.self, from: e2eePinJSON)
        let e2eePrompt = try XCTUnwrap(e2eePayload.authPrompt)
        XCTAssertEqual(e2eePrompt.stage, "e2eePin")
        XCTAssertEqual(e2eePrompt.title, "Unlock Encrypted Chats")
        XCTAssertTrue(e2eePrompt.requiresCodeInput)
    }

    @MainActor
    func testMessengerStoreAuthStateTransitions() throws {
        let store = MessengerStore(autoStart: false)
        XCTAssertEqual(store.authState, .loading)
        XCTAssertFalse(store.isSubmittingAuth)

        let loginJSON = """
        {
          "type": "authState",
          "authPrompt": {
            "stage": "loginForm",
            "title": "Sign in to Messenger",
            "message": "Use your Facebook or Messenger account.",
            "requiresCodeInput": false,
            "canSwitchAccount": false
          }
        }
        """.data(using: .utf8)!
        let loginPayload = try JSONDecoder().decode(BridgePayload.self, from: loginJSON)

        store.isSubmittingAuth = true
        store.handleBridgePayload(loginPayload)
        XCTAssertEqual(store.authState, .needsAuth(try XCTUnwrap(loginPayload.authPrompt)))
        XCTAssertFalse(store.isSubmittingAuth)

        let twoFactorJSON = """
        {
          "type": "authState",
          "authPrompt": {
            "stage": "twoFactor",
            "title": "Two-Factor Verification",
            "message": "Enter your 6-digit security code.",
            "errorMessage": "Code expired",
            "requiresCodeInput": true,
            "canSwitchAccount": false
          }
        }
        """.data(using: .utf8)!
        let twoFactorPayload = try JSONDecoder().decode(BridgePayload.self, from: twoFactorJSON)

        store.isSubmittingAuth = true
        store.handleBridgePayload(twoFactorPayload)
        XCTAssertEqual(store.authState, .needsAuth(try XCTUnwrap(twoFactorPayload.authPrompt)))
        XCTAssertFalse(store.isSubmittingAuth)

        let readyJSON = """
        {
          "type": "authState",
          "authStatus": "ready",
          "authPrompt": {
            "stage": "ready",
            "title": "Connected",
            "message": "",
            "requiresCodeInput": false,
            "canSwitchAccount": false
          }
        }
        """.data(using: .utf8)!
        let readyPayload = try JSONDecoder().decode(BridgePayload.self, from: readyJSON)

        store.isSubmittingAuth = true
        store.handleBridgePayload(readyPayload)
        XCTAssertEqual(store.authState, .ready)
        XCTAssertFalse(store.isSubmittingAuth)
    }

    @MainActor
    func testDecodeAndHandleErrorAuthPrompt() throws {
        let errorJSON = """
        {
          "type": "authState",
          "authStatus": "needsLogin",
          "authPrompt": {
            "stage": "error",
            "title": "Bạn hiện không xem được nội dung này",
            "message": "Liên kết bạn đã theo dõi có thể đã hết hạn hoặc trang này chỉ hiển thị với một đối tượng khác.",
            "errorMessage": "The login or verification redirect expired. Return to Messenger to sign in again.",
            "continueAsName": null,
            "requiresCodeInput": false,
            "canSwitchAccount": false
          }
        }
        """.data(using: .utf8)!

        let payload = try JSONDecoder().decode(BridgePayload.self, from: errorJSON)
        let prompt = try XCTUnwrap(payload.authPrompt)
        XCTAssertEqual(payload.type, "authState")
        XCTAssertEqual(payload.authStatus, "needsLogin")
        XCTAssertEqual(prompt.stage, "error")
        XCTAssertEqual(prompt.title, "Bạn hiện không xem được nội dung này")
        XCTAssertFalse(prompt.requiresCodeInput)
        XCTAssertFalse(prompt.canSwitchAccount)

        let store = MessengerStore(autoStart: false)
        store.isSubmittingAuth = true
        store.handleBridgePayload(payload)
        XCTAssertEqual(store.authState, .needsAuth(prompt))
        XCTAssertFalse(store.isSubmittingAuth)
    }

    @MainActor
    func testParseSessionCookiesFormats() {
        let headerCookies = MessengerWebEngine.parseSessionCookies(
            from: "Cookie: c_user=100012345; xs=abc%3Adef%3A2; datr=xyz_987"
        )
        XCTAssertEqual(headerCookies, [
            ParsedCookie(name: "c_user", value: "100012345"),
            ParsedCookie(name: "xs", value: "abc%3Adef%3A2"),
            ParsedCookie(name: "datr", value: "xyz_987")
        ])

        let plainCookies = MessengerWebEngine.parseSessionCookies(
            from: "  c_user=100012345 ;  xs=token=with=equals ; empty= ; malformed "
        )
        XCTAssertEqual(plainCookies, [
            ParsedCookie(name: "c_user", value: "100012345"),
            ParsedCookie(name: "xs", value: "token=with=equals")
        ])

        let jsonCookies = MessengerWebEngine.parseSessionCookies(
            from: """
            [
              {"name": "c_user", "value": "100012345", "domain": ".messenger.com"},
              {"name": "xs", "value": "secret_xs", "httpOnly": true},
              {"name": "", "value": "ignored"},
              {"name": "emptyVal", "value": ""}
            ]
            """
        )
        XCTAssertEqual(jsonCookies, [
            ParsedCookie(name: "c_user", value: "100012345"),
            ParsedCookie(name: "xs", value: "secret_xs")
        ])

        XCTAssertTrue(MessengerWebEngine.parseSessionCookies(from: "").isEmpty)
        XCTAssertTrue(MessengerWebEngine.parseSessionCookies(from: "not-a-cookie").isEmpty)
        XCTAssertTrue(MessengerWebEngine.parseSessionCookies(from: "[{invalid json").isEmpty)
    }

    @MainActor
    func testDecodeE2EERestoreStateAndStoreSheetHandling() throws {
        let readyWithRestoreJSON = """
        {
          "type": "authState",
          "authStatus": "ready",
          "authPrompt": {
            "stage": "ready",
            "title": "",
            "message": "",
            "requiresCodeInput": false,
            "canSwitchAccount": false
          },
          "e2eeRestoreAvailable": true,
          "e2eeRestoreMessage": "Restore encrypted messages with your PIN or 40-character code."
        }
        """.data(using: .utf8)!

        let readyPayload = try JSONDecoder().decode(BridgePayload.self, from: readyWithRestoreJSON)
        XCTAssertEqual(readyPayload.e2eeRestoreAvailable, true)
        XCTAssertEqual(
            readyPayload.e2eeRestoreMessage,
            "Restore encrypted messages with your PIN or 40-character code."
        )

        let store = MessengerStore(autoStart: false)
        store.handleBridgePayload(readyPayload)
        XCTAssertEqual(store.authState, .ready)
        XCTAssertTrue(store.e2eeRestoreAvailable)
        XCTAssertEqual(
            store.e2eeRestoreMessage,
            "Restore encrypted messages with your PIN or 40-character code."
        )
        XCTAssertFalse(store.showRestoreSheet)

        let inInboxPinJSON = """
        {
          "type": "authState",
          "authStatus": "needsLogin",
          "authPrompt": {
            "stage": "e2eePin",
            "title": "Restore Encrypted Messages",
            "message": "Enter your PIN or 40-character recovery code.",
            "errorMessage": "Incorrect PIN. Try again.",
            "requiresCodeInput": true,
            "canSwitchAccount": false
          }
        }
        """.data(using: .utf8)!
        let inInboxPinPayload = try JSONDecoder().decode(BridgePayload.self, from: inInboxPinJSON)
        store.isSubmittingRestore = true
        store.handleBridgePayload(inInboxPinPayload)

        XCTAssertEqual(store.authState, .ready)
        XCTAssertTrue(store.isE2EEPinChallengeActive)
        XCTAssertFalse(store.showRestoreSheet)
        XCTAssertFalse(store.isSubmittingRestore)
        XCTAssertEqual(store.restoreErrorMessage, "Incorrect PIN. Try again.")

        let restoredReadyJSON = """
        {
          "type": "authState",
          "authStatus": "ready",
          "authPrompt": {
            "stage": "ready",
            "title": "",
            "message": "",
            "requiresCodeInput": false,
            "canSwitchAccount": false
          },
          "e2eeRestoreAvailable": false
        }
        """.data(using: .utf8)!
        let restoredReadyPayload = try JSONDecoder().decode(BridgePayload.self, from: restoredReadyJSON)
        store.handleBridgePayload(restoredReadyPayload)

        XCTAssertEqual(store.authState, .ready)
        XCTAssertFalse(store.isE2EEPinChallengeActive)
        XCTAssertFalse(store.showRestoreSheet)
        XCTAssertFalse(store.e2eeRestoreAvailable)
        XCTAssertNil(store.restoreErrorMessage)

        let preInboxStore = MessengerStore(autoStart: false)
        preInboxStore.handleBridgePayload(inInboxPinPayload)
        XCTAssertEqual(preInboxStore.authState, .needsAuth(try XCTUnwrap(inInboxPinPayload.authPrompt)))
        XCTAssertFalse(preInboxStore.isE2EEPinChallengeActive)
        XCTAssertFalse(preInboxStore.showRestoreSheet)
    }

    @MainActor
    func testHandleIncomingURLCookieImport() throws {
        let store = MessengerStore(autoStart: false)

        // 1. Valid base64url JSON array
        let jsonPayload = #"[{"name":"c_user","value":"100012345"},{"name":"xs","value":"secret_xs+1/2="}]"#
        let base64urlJSON = Data(jsonPayload.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let jsonURL = try XCTUnwrap(URL(string: "messengernative://import?data=\(base64urlJSON)"))
        XCTAssertTrue(store.handleIncomingURL(jsonURL))
        XCTAssertTrue(store.isSubmittingAuth)

        // 2. Valid base64url Cookie string
        let store2 = MessengerStore(autoStart: false)
        let cookieStr = "c_user=100099999; xs=token_abc_123; datr=xyz"
        let base64urlCookie = Data(cookieStr.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let cookieURL = try XCTUnwrap(URL(string: "messengernative://import?data=\(base64urlCookie)"))
        XCTAssertTrue(store2.handleIncomingURL(cookieURL))
        XCTAssertTrue(store2.isSubmittingAuth)

        // 3. Invalid scheme
        let store3 = MessengerStore(autoStart: false)
        let badSchemeURL = try XCTUnwrap(URL(string: "https://import?data=\(base64urlJSON)"))
        XCTAssertFalse(store3.handleIncomingURL(badSchemeURL))
        XCTAssertFalse(store3.isSubmittingAuth)

        // 4. Invalid host
        let badHostURL = try XCTUnwrap(URL(string: "messengernative://other?data=\(base64urlJSON)"))
        XCTAssertFalse(store3.handleIncomingURL(badHostURL))
        XCTAssertFalse(store3.isSubmittingAuth)

        // 5. Missing data query item
        let missingDataURL = try XCTUnwrap(URL(string: "messengernative://import"))
        XCTAssertFalse(store3.handleIncomingURL(missingDataURL))
        XCTAssertFalse(store3.isSubmittingAuth)

        // 6. Missing xs cookie in payload
        let incompleteJSON = #"[{"name":"c_user","value":"100012345"}]"#
        let incompleteB64 = Data(incompleteJSON.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let incompleteURL = try XCTUnwrap(URL(string: "messengernative://import?data=\(incompleteB64)"))
        XCTAssertFalse(store3.handleIncomingURL(incompleteURL))
        XCTAssertFalse(store3.isSubmittingAuth)
    }

    @MainActor
    func testSubmitRestoreCodeReportsErrorWhenNoActivePromptExists() async throws {
        let store = MessengerStore(autoStart: false)
        store.submitRestoreCode("123456")
        XCTAssertTrue(store.isSubmittingRestore)

        for _ in 0..<20 {
            if !store.isSubmittingRestore { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertFalse(store.isSubmittingRestore)
        XCTAssertEqual(
            store.restoreErrorMessage,
            "No active Messenger PIN prompt found yet. Click 'Open Prompt in Engine' or wait a moment for the dialog to open."
        )
    }

    func testDecodeSenderAvatarAndSeenByAvatars() throws {
        let withAvatarsJSON = """
        {
          "id": "msg_1",
          "domIndex": 1,
          "senderName": "Alex",
          "senderAvatarURL": "https://example.com/sender.jpg",
          "isOutgoing": true,
          "text": "Hello",
          "seenByAvatars": [
            "https://example.com/seen1.jpg",
            "https://example.com/seen2.jpg"
          ]
        }
        """.data(using: .utf8)!

        let msg = try JSONDecoder().decode(ChatMessage.self, from: withAvatarsJSON)
        XCTAssertEqual(msg.senderAvatarURL, "https://example.com/sender.jpg")
        XCTAssertEqual(msg.seenByAvatars, [
            "https://example.com/seen1.jpg",
            "https://example.com/seen2.jpg"
        ])
        XCTAssertEqual(msg.timestampText, "")
        XCTAssertTrue(msg.attachments.isEmpty)
        XCTAssertFalse(msg.isOptimistic)

        let legacyJSON = """
        {
          "id": "msg_legacy",
          "domIndex": 0,
          "senderName": "Bob",
          "isOutgoing": false,
          "text": "Hi"
        }
        """.data(using: .utf8)!

        let legacyMsg = try JSONDecoder().decode(ChatMessage.self, from: legacyJSON)
        XCTAssertNil(legacyMsg.senderAvatarURL)
        XCTAssertTrue(legacyMsg.seenByAvatars.isEmpty)
    }

    @MainActor
    func testDuplicateTextOptimisticReconciliation() {
        let store = MessengerStore(autoStart: false)
        let tid = "thread_dup"
        store.selectedThreadID = tid

        let existingConfirmed = ChatMessage(
            id: "dom_0",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "Ok",
            isOptimistic: false
        )
        store.messagesByThread[tid] = [existingConfirmed]

        // Send the exact same text twice in a row
        store.currentDraft = "Ok"
        store.sendCurrentDraft()
        store.currentDraft = "Ok"
        store.sendCurrentDraft()

        let afterSends = store.messagesByThread[tid] ?? []
        XCTAssertEqual(afterSends.count, 3)
        XCTAssertEqual(afterSends[1].optimisticBaselineCount, 1)
        XCTAssertEqual(afterSends[2].optimisticBaselineCount, 2)

        // Incoming still only has original 1 confirmed "Ok" -> both optimistic stay
        let stillOne = MessengerStore.reconcileMessages(existing: afterSends, incoming: [existingConfirmed])
        XCTAssertEqual(stillOne.count, 3)
        XCTAssertTrue(stillOne[1].isOptimistic)
        XCTAssertTrue(stillOne[2].isOptimistic)

        // First new "Ok" lands in DOM -> only first optimistic is confirmed; second remains pending
        let dom1 = ChatMessage(id: "dom_1", domIndex: 1, senderName: "You", isOutgoing: true, text: "Ok", isOptimistic: false)
        let afterFirstConfirm = MessengerStore.reconcileMessages(existing: stillOne, incoming: [existingConfirmed, dom1])
        XCTAssertEqual(afterFirstConfirm.count, 3)
        XCTAssertEqual(afterFirstConfirm[0].id, "dom_0")
        XCTAssertEqual(afterFirstConfirm[1].id, "dom_1")
        XCTAssertTrue(afterFirstConfirm[2].isOptimistic)

        // Repeated DOM scan with still 2 confirmed "Ok" -> second optimistic STILL remains pending
        let repeatedScan = MessengerStore.reconcileMessages(existing: afterFirstConfirm, incoming: [existingConfirmed, dom1])
        XCTAssertEqual(repeatedScan.count, 3)
        XCTAssertTrue(repeatedScan[2].isOptimistic)

        // Second new "Ok" lands in DOM -> all optimistic messages confirmed
        let dom2 = ChatMessage(id: "dom_2", domIndex: 2, senderName: "You", isOutgoing: true, text: "Ok", isOptimistic: false)
        let afterSecondConfirm = MessengerStore.reconcileMessages(existing: repeatedScan, incoming: [existingConfirmed, dom1, dom2])
        XCTAssertEqual(afterSecondConfirm.map(\.id), ["dom_0", "dom_1", "dom_2"])
        XCTAssertFalse(afterSecondConfirm.contains(where: \.isOptimistic))

        // Also verify consuming matched counts when two in-flight optimistic messages share the same baseline
        let optA = ChatMessage(id: "opt_a", domIndex: 0, senderName: "You", isOutgoing: true, text: "Ping", isOptimistic: true, optimisticBaselineCount: 0)
        let optB = ChatMessage(id: "opt_b", domIndex: 1, senderName: "You", isOutgoing: true, text: "Ping", isOptimistic: true, optimisticBaselineCount: 0)
        let domPing = ChatMessage(id: "dom_ping", domIndex: 0, senderName: "You", isOutgoing: true, text: "Ping", isOptimistic: false)
        let partial = MessengerStore.reconcileMessages(existing: [optA, optB], incoming: [domPing])
        XCTAssertEqual(partial.map(\.id), ["dom_ping", "opt_b"])
    }

    @MainActor
    func testRecentFallbackDuplicatesAreCappedToOneOptimisticSend() {
        let optimistic = ChatMessage(
            id: "opt_a4",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "Unique test message",
            isOptimistic: true,
            optimisticBaselineCount: 0
        )
        let firstDOMRow = ChatMessage(
            id: "fallback_row_0",
            domIndex: 4,
            senderName: "You",
            isOutgoing: true,
            text: "Unique test message"
        )
        let duplicateDOMRow = ChatMessage(
            id: "fallback_row_1",
            domIndex: 5,
            senderName: "You",
            isOutgoing: true,
            text: "Unique test message"
        )

        let merged = MessengerStore.reconcileMessages(
            existing: [optimistic],
            incoming: [firstDOMRow, duplicateDOMRow]
        )

        XCTAssertEqual(merged.map(\.id), ["fallback_row_0"])
        XCTAssertFalse(merged.contains(where: \.isOptimistic))
        XCTAssertEqual(merged.first?.optimisticBaselineCount, 0)
        XCTAssertNotNil(merged.first?.optimisticCreatedAt)

        let repeatedDOMScan = MessengerStore.reconcileMessages(
            existing: merged,
            incoming: [
                ChatMessage(id: "fallback_row_2", domIndex: 4, senderName: "You", isOutgoing: true, text: "Unique test message"),
                ChatMessage(id: "fallback_row_3", domIndex: 5, senderName: "You", isOutgoing: true, text: "Unique test message")
            ]
        )
        XCTAssertEqual(repeatedDOMScan.count, 1)
    }

    @MainActor
    func testRecentFallbackDuplicatesPreserveTwoLocalSends() {
        let firstOptimistic = ChatMessage(
            id: "opt_first",
            domIndex: 0,
            senderName: "You",
            isOutgoing: true,
            text: "Repeat this",
            isOptimistic: true,
            optimisticBaselineCount: 0
        )
        let secondOptimistic = ChatMessage(
            id: "opt_second",
            domIndex: 1,
            senderName: "You",
            isOutgoing: true,
            text: "Repeat this",
            isOptimistic: true,
            optimisticBaselineCount: 1
        )
        let rows = (0..<4).map { index in
            ChatMessage(
                id: "fallback_repeat_\(index)",
                domIndex: index,
                senderName: "You",
                isOutgoing: true,
                text: "Repeat this"
            )
        }

        let merged = MessengerStore.reconcileMessages(
            existing: [firstOptimistic, secondOptimistic],
            incoming: rows
        )

        XCTAssertEqual(merged.map(\.id), ["fallback_repeat_0", "fallback_repeat_1"])
        XCTAssertFalse(merged.contains(where: \.isOptimistic))

        let repeatedDOMScan = MessengerStore.reconcileMessages(existing: merged, incoming: rows)
        XCTAssertEqual(repeatedDOMScan.map(\.id), ["fallback_repeat_0", "fallback_repeat_1"])
    }

    @MainActor
    func testHistoricalRepeatedMessagesRemainDistinctWithoutPendingSend() {
        let first = ChatMessage(id: "dom_repeat_0", domIndex: 2, senderName: "You", isOutgoing: true, text: "Repeat this")
        let second = ChatMessage(id: "dom_repeat_1", domIndex: 3, senderName: "You", isOutgoing: true, text: "Repeat this")

        let merged = MessengerStore.reconcileMessages(existing: [], incoming: [first, second])

        XCTAssertEqual(merged.map(\.id), ["dom_repeat_0", "dom_repeat_1"])
    }

    @MainActor
    func testExpiredLocalSendMarkerDoesNotCollapseHistoricalDuplicates() {
        let previousSend = ChatMessage(
            id: "dom_repeat_0",
            domIndex: 2,
            senderName: "You",
            isOutgoing: true,
            text: "Repeat this",
            optimisticCreatedAt: Date().addingTimeInterval(-13),
            optimisticBaselineCount: 0
        )
        let first = ChatMessage(id: "fallback_repeat_1", domIndex: 3, senderName: "You", isOutgoing: true, text: "Repeat this")
        let second = ChatMessage(id: "fallback_repeat_2", domIndex: 4, senderName: "You", isOutgoing: true, text: "Repeat this")

        let merged = MessengerStore.reconcileMessages(existing: [previousSend], incoming: [first, second])

        XCTAssertEqual(merged.map(\.id), ["fallback_repeat_1", "fallback_repeat_2"])
    }

    @MainActor
    func testHistoryWindowsKeepNewerRowsAndRefreshOverlappingRows() {
        func row(_ id: String, index: Int = 0) -> ChatMessage {
            ChatMessage(id: id, domIndex: index, senderName: "Sender", isOutgoing: false, text: id)
        }

        let initial = [row("3"), row("4"), row("5")]
        let first = MessengerStore.mergeMessageWindow(existing: initial, incoming: [row("1"), row("2"), row("3", index: 2)])
        XCTAssertEqual(first.map(\.id), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(first.first(where: { $0.id == "3" })?.domIndex, 2)
        let second = MessengerStore.mergeMessageWindow(existing: first, incoming: [row("0"), row("1")])
        XCTAssertEqual(second.map(\.id), ["0", "1", "2", "3", "4", "5"])
        let updated = MessengerStore.mergeMessageWindow(existing: second, incoming: [row("5"), row("6"), row("6")])
        XCTAssertEqual(updated.map(\.id), ["0", "1", "2", "3", "4", "5", "6"])
        let disjoint = MessengerStore.mergeMessageWindow(existing: updated, incoming: [row("unknown")])
        XCTAssertEqual(disjoint.map(\.id), updated.map(\.id))
    }

    @MainActor
    func testThreadSwitchRaceProtectionIgnoresStaleHeaderButStoresMessages() throws {
        let store = MessengerStore(autoStart: false)
        let threadA = ThreadItem(id: "111", href: "/t/111/", title: "Thread A", snippet: "Hi", timestampText: "1m")
        let threadB = ThreadItem(id: "222", href: "/t/222/", title: "Thread B", snippet: "Yo", timestampText: "now")
        store.threads = [threadA, threadB]

        // Start on Thread A
        store.selectedThreadID = "111"
        store.activeHeader = ActiveThreadHeader(threadId: "111", href: "/t/111/", title: "Thread A")

        // User switches to Thread B
        store.selectThread(threadB)
        XCTAssertEqual(store.selectedThreadID, "222")

        // Stale activeHeader for Thread A arrives within 1.5s -> must NOT revert selectedThreadID or activeHeader
        let staleHeaderJSON = """
        {
          "type": "activeHeader",
          "activeHeader": {
            "threadId": "111",
            "href": "/t/111/",
            "title": "Thread A Updated",
            "subtitle": "",
            "isE2EE": false
          }
        }
        """.data(using: .utf8)!
        let staleHeaderPayload = try JSONDecoder().decode(BridgePayload.self, from: staleHeaderJSON)
        store.handleBridgePayload(staleHeaderPayload)
        XCTAssertEqual(store.selectedThreadID, "222")
        XCTAssertEqual(store.activeHeader?.title, "Thread A")

        // Stale messages payload for Thread A arrives -> must NOT overwrite activeHeader, but MUST store Thread A's messages
        let staleMessagesJSON = """
        {
          "type": "messages",
          "activeHeader": {
            "threadId": "111",
            "href": "/t/111/",
            "title": "Thread A Stale",
            "subtitle": "",
            "isE2EE": false
          },
          "messages": [
            {
              "id": "m_a1",
              "domIndex": 0,
              "senderName": "Alice",
              "isOutgoing": false,
              "text": "Late message in A"
            }
          ]
        }
        """.data(using: .utf8)!
        let staleMessagesPayload = try JSONDecoder().decode(BridgePayload.self, from: staleMessagesJSON)
        store.handleBridgePayload(staleMessagesPayload)
        XCTAssertEqual(store.selectedThreadID, "222")
        XCTAssertEqual(store.activeHeader?.title, "Thread A")
        XCTAssertEqual(store.messagesByThread["111"]?.map(\.text), ["Late message in A"])

        // Target activeHeader for Thread B arrives -> accepted and clears pending switch
        let targetHeaderJSON = """
        {
          "type": "activeHeader",
          "activeHeader": {
            "threadId": "222",
            "href": "/t/222/",
            "title": "Thread B",
            "subtitle": "",
            "isE2EE": false
          }
        }
        """.data(using: .utf8)!
        let targetHeaderPayload = try JSONDecoder().decode(BridgePayload.self, from: targetHeaderJSON)
        store.handleBridgePayload(targetHeaderPayload)
        XCTAssertEqual(store.selectedThreadID, "222")
        XCTAssertEqual(store.activeHeader?.threadId, "222")
        XCTAssertEqual(store.activeHeader?.title, "Thread B")
    }

    @MainActor
    func testLegacyChatThemePayloadIsIgnored() throws {
        let json = """
        {
          "type": "activeHeader",
          "activeHeader": {
            "threadId": "999",
            "href": "/e2ee/t/999/",
            "title": "Meep Morp",
            "subtitle": "phoi.loitoi.18",
            "isE2EE": true,
            "theme": {
              "backgroundColorHex": "#331c20",
              "backgroundGradientHexes": [],
              "backgroundImageURL": "https://example.com/bg.jpg",
              "outgoingBubbleHexes": ["#f4ece8"],
              "outgoingTextHex": "#1c1e21",
              "incomingBubbleHex": "#ffffff1f",
              "incomingTextHex": "#ffffff",
              "accentHex": "#f4ece8",
              "quickReactionEmoji": "🍌"
            }
          }
        }
        """.data(using: .utf8)!

        let payload = try JSONDecoder().decode(BridgePayload.self, from: json)
        let header = try XCTUnwrap(payload.activeHeader)
        XCTAssertEqual(header.threadId, "999")
        XCTAssertEqual(header.title, "Meep Morp")

        let store = MessengerStore(autoStart: false)
        store.handleBridgePayload(payload)
        XCTAssertEqual(store.activeHeader?.threadId, "999")
        XCTAssertEqual(store.activeHeader?.title, "Meep Morp")
    }

    func testMessageGroupingMatchesMessengerWebRules() {
        let msgs = [
            ChatMessage(id: "1", domIndex: 0, senderName: "Morp", isOutgoing: false, text: "Rea"),
            ChatMessage(id: "2", domIndex: 1, senderName: "", isOutgoing: false, text: "How find api"),
            ChatMessage(id: "3", domIndex: 2, senderName: "You", isOutgoing: true, text: "ko phải api"),
            ChatMessage(id: "4", domIndex: 3, senderName: "You", isOutgoing: true, text: "mà là chạy 1 cái tiến trình web ẩn", seenByAvatars: ["https://example.com/a.jpg"]),
            ChatMessage(id: "5", domIndex: 4, senderName: "You", isOutgoing: true, text: "xong lấy DOM ra"),
            ChatMessage(id: "6", domIndex: 5, senderName: "You", isOutgoing: true, text: "😡")
        ]

        let result = MessageGrouping.compute(for: msgs)
        XCTAssertEqual(result.map(\.position), [.top, .bottom, .top, .bottom, .single, .single])
        XCTAssertEqual(result.map(\.samePrev), [false, true, false, true, false, false])
    }

    @MainActor
    func testDraftsRemainIsolatedAcrossThreadSwitches() {
        let store = MessengerStore(autoStart: false)
        let selfThread = ThreadItem(
            id: "self-thread",
            href: "/t/self-thread/",
            title: "Nguyễn Hoàng Long",
            snippet: "",
            timestampText: ""
        )
        let otherThread = ThreadItem(
            id: "other-thread",
            href: "/t/other-thread/",
            title: "Meep Morp",
            snippet: "",
            timestampText: ""
        )

        store.threads = [selfThread, otherThread]
        store.selectThread(selfThread)
        store.currentDraft = "self draft"

        store.selectThread(otherThread)
        XCTAssertEqual(store.currentDraft, "")
        store.currentDraft = "other draft"

        store.selectThread(selfThread)
        XCTAssertEqual(store.currentDraft, "self draft")
        store.selectThread(otherThread)
        XCTAssertEqual(store.currentDraft, "other draft")
    }

    func testUltraLiteContentRulesUseSeparateWebKitCompatibleFontFilters() throws {
        let json = MessengerWebEngine.ultraLiteContentRuleJSON()
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        XCTAssertEqual(rules.count, 5)

        let fontFilters = rules.compactMap { rule -> String? in
            guard let trigger = rule["trigger"] as? [String: Any],
                  (trigger["resource-type"] as? [String]) == ["font"] else { return nil }
            return trigger["url-filter"] as? String
        }
        XCTAssertEqual(fontFilters, [".*\\.woff2", ".*\\.woff", ".*\\.ttf", ".*\\.otf"])
        XCTAssertFalse(fontFilters.contains { $0.contains("|") || $0.contains("(") })

        let mediaRuleCount = rules.filter { rule in
            let trigger = rule["trigger"] as? [String: Any]
            return (trigger?["resource-type"] as? [String]) == ["media"]
        }.count
        XCTAssertEqual(mediaRuleCount, 1)
    }
}
