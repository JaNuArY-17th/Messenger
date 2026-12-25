import XCTest
@testable import MessengerNative

final class LocalizationTests: XCTestCase {
    func testAllKeysExistInVietnameseAndEnglishAndAreNonEmpty() {
        for key in L10nKey.allCases {
            let viValue = L10nTable.vi[key]
            let enValue = L10nTable.en[key]
            XCTAssertNotNil(viValue, "Missing Vietnamese translation for key: \(key.rawValue)")
            XCTAssertNotNil(enValue, "Missing English translation for key: \(key.rawValue)")
            XCTAssertFalse((viValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "Empty Vietnamese translation for key: \(key.rawValue)")
            XCTAssertFalse((enValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           "Empty English translation for key: \(key.rawValue)")
        }
    }

    func testFormatPlaceholdersMatchBetweenLanguages() {
        let pattern = #"%(?:\d+\$)?[@difs]"#
        let regex = try! NSRegularExpression(pattern: pattern)

        func placeholders(in string: String) -> [String] {
            let range = NSRange(string.startIndex..<string.endIndex, in: string)
            return regex.matches(in: string, range: range).compactMap { match in
                Range(match.range, in: string).map { String(string[$0]) }
            }
        }

        for key in L10nKey.allCases {
            guard let vi = L10nTable.vi[key], let en = L10nTable.en[key] else { continue }
            XCTAssertEqual(
                placeholders(in: vi).count,
                placeholders(in: en).count,
                "Placeholder count mismatch for \(key.rawValue): vi=\(vi) | en=\(en)"
            )
        }
    }

    func testDebugShowKeysToggleDisplaysRawKeys() {
        let defaults = UserDefaults.standard
        let key = L10nTable.debugShowKeysDefaultsKey
        let previous = defaults.object(forKey: key)
        defer {
            if let previous {
                defaults.set(previous, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }

        defaults.set(true, forKey: key)
        let vi = L10n(language: .vietnamese)
        XCTAssertEqual(vi.common.close, "[common.close]")
        XCTAssertEqual(vi.chat.replyingTo("An"), "[chat.replyingTo]")

        defaults.set(false, forKey: key)
        XCTAssertEqual(vi.common.close, "Đóng")
        XCTAssertEqual(vi.chat.replyingTo("An"), "Đang trả lời An")
    }

    func testNamespacedAccessorsResolveForBothLanguages() {
        let vi = L10n(language: .vietnamese)
        let en = L10n(language: .english)

        XCTAssertEqual(vi.menu.quickSwitcher, "Chuyển nhanh…")
        XCTAssertEqual(en.menu.quickSwitcher, "Quick Switcher…")
        XCTAssertEqual(vi.menu.unreadCount(3), "3 chưa đọc")
        XCTAssertEqual(en.menu.unreadCount(3), "3 unread")
        XCTAssertEqual(vi.notifications.newZaloMessage, "Tin nhắn Zalo mới")
        XCTAssertEqual(en.notifications.newZaloMessage, "New Zalo message")
        XCTAssertEqual(vi.calls.answer, "Trả lời")
        XCTAssertEqual(en.calls.answer, "Answer")
        XCTAssertEqual(vi.searchUI.createGroup, "Tạo nhóm")
        XCTAssertEqual(en.searchUI.createGroup, "Create group")
    }
}
