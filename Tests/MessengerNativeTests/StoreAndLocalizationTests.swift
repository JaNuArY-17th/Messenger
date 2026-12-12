import XCTest
@testable import MessengerNative

@MainActor
final class StoreAndLocalizationTests: XCTestCase {
    func testDuplicateThreadIDsDoNotCrashNotifyIfNewUnread() throws {
        let store = MessengerStore(autoStart: false)
        let t1 = ThreadItem(id: "100", href: "/t/100/", title: "Alice", snippet: "Hi", timestampText: "1m", isUnread: true)
        let t1Dup = ThreadItem(id: "100", href: "/t/100/", title: "Alice", snippet: "Hi 2", timestampText: "1m", isUnread: true)
        let t2 = ThreadItem(id: "200", href: "/t/200/", title: "Bob", snippet: "Yo", timestampText: "2m", isUnread: true)

        store.threads = [t1, t1Dup]
        let payloadJSON = """
        {
          "type": "threads",
          "threads": [
            { "id": "100", "href": "/t/100/", "title": "Alice", "snippet": "New", "timestampText": "now", "isUnread": true },
            { "id": "200", "href": "/t/200/", "title": "Bob", "snippet": "Yo", "timestampText": "2m", "isUnread": true }
          ]
        }
        """.data(using: .utf8)!
        let payload = try JSONDecoder().decode(BridgePayload.self, from: payloadJSON)
        store.handleBridgePayload(payload)

        XCTAssertEqual(store.threads.map(\.id), [t1.id, t2.id])
    }

    func testStaleMessagesCachedPerThreadWithoutOverwritingActiveHeader() throws {
        let store = MessengerStore(autoStart: false)
        let target = ThreadItem(id: "222", href: "/t/222/", title: "Target", snippet: "", timestampText: "")
        store.selectThread(target)

        let staleJSON = """
        {
          "type": "messages",
          "activeHeader": { "threadId": "111", "href": "/t/111/", "title": "Old", "subtitle": "", "isE2EE": false },
          "messages": [
            { "id": "m1", "domIndex": 0, "senderName": "Old", "isOutgoing": false, "text": "Stale" }
          ]
        }
        """.data(using: .utf8)!
        let stalePayload = try JSONDecoder().decode(BridgePayload.self, from: staleJSON)
        store.handleBridgePayload(stalePayload)

        XCTAssertEqual(store.messagesByThread["111"]?.map(\.text), ["Stale"])
        XCTAssertNil(store.activeHeader)
        XCTAssertEqual(store.selectedThreadID, "222")
    }

    func testIncomingURLRequiresConfirmationBeforeImport() {
        let store = MessengerStore(autoStart: false)
        let raw = "c_user=123456; xs=secret_token"
        let b64 = Data(raw.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let url = URL(string: "messengernative://import?data=\(b64)")!

        XCTAssertTrue(store.stageIncomingURLForConfirmation(url))
        XCTAssertEqual(store.pendingCookieImportRaw, raw)
        XCTAssertFalse(store.isSubmittingAuth)

        store.cancelPendingCookieImport()
        XCTAssertNil(store.pendingCookieImportRaw)
    }

    func testLocalizationSwitchesBetweenVietnameseAndEnglish() {
        let vi = L10n(language: .vietnamese)
        let en = L10n(language: .english)

        XCTAssertEqual(vi.settings, "Cài đặt")
        XCTAssertEqual(en.settings, "Settings")
        XCTAssertEqual(vi.muteButton, "Tắt thông báo")
        XCTAssertEqual(en.muteButton, "Mute")
    }

    func testPreferencesPersistAcrossStoreInstances() {
        let defaults = UserDefaults.standard
        let keys = [
            "messenger.pref.appLanguage",
            "messenger.pref.notificationsEnabled",
            "messenger.pref.accentTheme"
        ]
        let saved = Dictionary(uniqueKeysWithValues: keys.map { ($0, defaults.object(forKey: $0)) })
        defer {
            for (key, value) in saved {
                if let value {
                    defaults.set(value, forKey: key)
                } else {
                    defaults.removeObject(forKey: key)
                }
            }
        }

        let store1 = MessengerStore(autoStart: false)
        store1.appLanguage = .english
        store1.notificationsEnabled = false
        store1.accentTheme = .emerald

        let store2 = MessengerStore(autoStart: false)
        XCTAssertEqual(store2.appLanguage, .english)
        XCTAssertFalse(store2.notificationsEnabled)
        XCTAssertEqual(store2.accentTheme, .emerald)
    }
}
