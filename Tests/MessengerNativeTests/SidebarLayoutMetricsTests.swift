import AppKit
import XCTest
@testable import MessengerNative

final class SidebarLayoutMetricsTests: XCTestCase {
    @MainActor
    func testMinimumWidthScalesWithHeaderTitleAndChevron() {
        let font = NSFont.systemFont(ofSize: 20, weight: .bold)
        let chats = SidebarLayoutMetrics.minimumWidth(title: "Chats", showsChevron: true, trailingButtonCount: 3, font: font)
        let allInbox = SidebarLayoutMetrics.minimumWidth(title: "All inbox", showsChevron: false, trailingButtonCount: 3, font: font)
        let vietnameseChats = SidebarLayoutMetrics.minimumWidth(title: "Đoạn chat", showsChevron: true, trailingButtonCount: 3, font: font)
        let vietnameseRequests = SidebarLayoutMetrics.minimumWidth(title: "Tin nhắn đang chờ", showsChevron: true, trailingButtonCount: 3, font: font)

        XCTAssertGreaterThanOrEqual(chats, SidebarLayoutMetrics.defaultFloorWidth)
        XCTAssertGreaterThan(allInbox, 230)
        XCTAssertGreaterThan(vietnameseChats, chats)
        XCTAssertGreaterThan(vietnameseRequests, vietnameseChats)
    }

    @MainActor
    func testChevronAndCollapseButtonIncreaseMinimumWidth() {
        let font = NSFont.systemFont(ofSize: 20, weight: .bold)
        let title = "All conversations"
        let withoutChevron = SidebarLayoutMetrics.minimumWidth(title: title, showsChevron: false, trailingButtonCount: 2, font: font)
        let withChevron = SidebarLayoutMetrics.minimumWidth(title: title, showsChevron: true, trailingButtonCount: 2, font: font)
        let withThreeButtons = SidebarLayoutMetrics.minimumWidth(title: title, showsChevron: false, trailingButtonCount: 3, font: font)

        XCTAssertEqual(withChevron - withoutChevron, 17, accuracy: 1)
        XCTAssertEqual(withThreeButtons - withoutChevron, 40, accuracy: 1)
    }

    @MainActor
    func testMaximumWidthNeverFallsBelowMinWidth() {
        let maxW = SidebarLayoutMetrics.maximumWidth(availableWidth: 600, railWidth: 190, infoWidth: 0, minWidth: 280)
        XCTAssertEqual(maxW, 280)
    }
}
