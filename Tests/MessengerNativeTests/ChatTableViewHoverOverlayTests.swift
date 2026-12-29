import AppKit
import XCTest
@testable import MessengerNative

final class ChatTableViewHoverOverlayTests: XCTestCase {
    @MainActor
    func testHoverOverlayRemainsTopmostForHitTestingAfterAddingRowViews() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let tableView = ChatTableView(frame: container.bounds)
        container.addSubview(tableView)
        let firstRow = NSTableRowView(frame: NSRect(x: 0, y: 0, width: 400, height: 60))
        tableView.addSubview(firstRow)

        let overlay = NSView(frame: NSRect(x: 200, y: 10, width: 120, height: 40))
        let button = NSButton(frame: NSRect(x: 10, y: 5, width: 30, height: 30))
        overlay.addSubview(button)
        tableView.addSubview(overlay, positioned: .above, relativeTo: nil)
        tableView.hoverOverlayView = overlay

        // Simulate NSTableView inserting/re-adding row views after the hover overlay was attached.
        let laterRow = NSTableRowView(frame: NSRect(x: 0, y: 0, width: 400, height: 120))
        tableView.addSubview(laterRow)

        XCTAssertTrue(tableView.subviews.last === overlay)
        let pointInSuperview = tableView.convert(NSPoint(x: 220, y: 25), to: container)
        let hit = tableView.hitTest(pointInSuperview)
        XCTAssertTrue(hit === button)
    }
}
