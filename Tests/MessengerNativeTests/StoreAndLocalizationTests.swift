import XCTest
@testable import MessengerNative

@MainActor
final class StoreAndLocalizationTests: XCTestCase {
    func testLocalizationSwitchesBetweenVietnameseAndEnglish() {
        let vi = L10n(language: .vietnamese)
        let en = L10n(language: .english)

        XCTAssertEqual(vi.settings, "Cài đặt")
        XCTAssertEqual(en.settings, "Settings")
        XCTAssertEqual(vi.muteButton, "Tắt thông báo")
        XCTAssertEqual(en.muteButton, "Mute")
    }

    func testRestorePINAcceptsOnlySixASCIIDigits() {
        XCTAssertTrue(MessengerStore.isSixDigitRestorePIN("012345"))
        XCTAssertFalse(MessengerStore.isSixDigitRestorePIN("１２３４５６"))
        XCTAssertFalse(MessengerStore.isSixDigitRestorePIN("١٢٣٤٥٦"))
        XCTAssertFalse(MessengerStore.isSixDigitRestorePIN("12345a"))
        XCTAssertFalse(MessengerStore.isSixDigitRestorePIN("12345"))
    }

    func testE2EEOverlayActivatesFromBackendPinRequiredState() {
        let store = MessengerStore()
        XCTAssertFalse(store.isE2EEPinChallengeActive)

        store.encryptedHistoryStatus = BackendHistoryStatus(
            available: true,
            enrolled: false,
            backfillState: "",
            state: "pin_required"
        )
        XCTAssertTrue(store.isE2EEPinChallengeActive)

        store.dismissE2EEPinChallenge()
        XCTAssertFalse(store.isE2EEPinChallengeActive)

        store.isE2EEPinChallengeDismissed = false
        store.encryptedHistoryStatus = BackendHistoryStatus(
            available: true,
            enrolled: true,
            backfillState: "pending",
            state: "enrolled"
        )
        XCTAssertFalse(store.isE2EEPinChallengeActive)
    }

    func testRestoreFailuresNeverDisappearWhenBackendErrorIsEmpty() {
        let enrollmentFailure = MessengerStore.historyRestoreFailureMessage(
            state: "enrollment_failed",
            error: "  "
        )
        XCTAssertTrue(enrollmentFailure.contains("accepted the PIN"))
        XCTAssertTrue(enrollmentFailure.contains("register this device"))

        let deviceRegistrationFailure = MessengerStore.historyRestoreFailureMessage(
            state: "device_registration_failed",
            error: "timed_out"
        )
        XCTAssertTrue(deviceRegistrationFailure.contains("accepted the PIN"))
        XCTAssertTrue(deviceRegistrationFailure.contains("timed out"))

        let backupLoadFailure = MessengerStore.historyRestoreFailureMessage(
            state: "backup_load_failed",
            error: ""
        )
        XCTAssertTrue(backupLoadFailure.contains("encrypted backup"))

        let genericFailure = MessengerStore.historyRestoreFailureMessage(
            state: "restore_failed",
            error: ""
        )
        XCTAssertTrue(genericFailure.contains("did not complete encrypted history restore"))
    }

    func testQueuedFileSendKeepsConversationSelectedAtEnqueueTime() {
        var selectedThreadID = "thread-a"
        let queued = PendingFileSend(
            source: .data(Data([1, 2, 3]), filename: "image.png", mimeType: "image/png"),
            threadID: selectedThreadID
        )

        selectedThreadID = "thread-b"

        XCTAssertEqual(queued.threadID, "thread-a")
        XCTAssertNotEqual(queued.threadID, selectedThreadID)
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

        let store1 = MessengerStore()
        store1.appLanguage = .english
        store1.notificationsEnabled = false
        store1.accentTheme = .emerald

        let store2 = MessengerStore()
        XCTAssertEqual(store2.appLanguage, .english)
        XCTAssertFalse(store2.notificationsEnabled)
        XCTAssertEqual(store2.accentTheme, .emerald)
    }
}
