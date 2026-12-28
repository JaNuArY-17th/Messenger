import AppKit
import XCTest
@testable import MessengerNative

final class AppPopoverLayoutTests: XCTestCase {
    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private let shadowPad: CGFloat = 22
    private let gap: CGFloat = 2
    private let margin: CGFloat = 8
    // Effective bubble size: 322 x 430
    private let panelSize = NSSize(width: 322 + 44, height: 430 + 44)

    func testPreferredTopStaysBelowWhenEnoughSpaceExists() {
        let anchor = NSRect(x: 600, y: 760, width: 100, height: 34)
        let placement = SolidPopoverLayout.resolve(
            panelSize: panelSize,
            anchor: anchor,
            bounds: screen,
            screen: screen,
            preferredTipEdge: .top,
            shadowPad: shadowPad,
            gap: gap,
            margin: margin
        )

        XCTAssertEqual(placement.tipEdge, .top)
        let bubbleY = placement.origin.y + shadowPad
        XCTAssertEqual(bubbleY, anchor.minY - gap - 430, accuracy: 0.01)
    }

    func testPreferredTopFlipsAboveNearBottomEdge() {
        // Near bottom of screen/window (matches screenshot scenario)
        let anchor = NSRect(x: 600, y: 120, width: 100, height: 34)
        let placement = SolidPopoverLayout.resolve(
            panelSize: panelSize,
            anchor: anchor,
            bounds: screen,
            screen: screen,
            preferredTipEdge: .top,
            shadowPad: shadowPad,
            gap: gap,
            margin: margin
        )

        XCTAssertEqual(placement.tipEdge, .bottom)
        let bubbleY = placement.origin.y + shadowPad
        XCTAssertEqual(bubbleY, anchor.maxY + gap, accuracy: 0.01)
    }

    func testPreferredBottomFlipsBelowNearTopEdge() {
        let anchor = NSRect(x: 600, y: 800, width: 100, height: 34)
        let placement = SolidPopoverLayout.resolve(
            panelSize: panelSize,
            anchor: anchor,
            bounds: screen,
            screen: screen,
            preferredTipEdge: .bottom,
            shadowPad: shadowPad,
            gap: gap,
            margin: margin
        )

        XCTAssertEqual(placement.tipEdge, .top)
        let bubbleY = placement.origin.y + shadowPad
        XCTAssertEqual(bubbleY, anchor.minY - gap - 430, accuracy: 0.01)
    }

    func testFlipUsesWindowBoundsEvenWithSpaceBelowWindow() {
        // Window sits in upper half of screen; plenty of screen space below window,
        // but inside the window there is more space above the anchor than below.
        let windowBounds = NSRect(x: 200, y: 400, width: 1000, height: 500)
        let anchor = NSRect(x: 600, y: 440, width: 100, height: 34)
        let placement = SolidPopoverLayout.resolve(
            panelSize: panelSize,
            anchor: anchor,
            bounds: windowBounds,
            screen: screen,
            preferredTipEdge: .top,
            shadowPad: shadowPad,
            gap: gap,
            margin: margin
        )

        XCTAssertEqual(placement.tipEdge, .bottom)
    }

    func testVerticalClampKeepsBubbleInsideScreenWhenNeitherSideFits() {
        let shortScreen = NSRect(x: 0, y: 0, width: 1440, height: 480)
        let anchor = NSRect(x: 600, y: 200, width: 100, height: 34)
        let placement = SolidPopoverLayout.resolve(
            panelSize: panelSize,
            anchor: anchor,
            bounds: shortScreen,
            screen: shortScreen,
            preferredTipEdge: .top,
            shadowPad: shadowPad,
            gap: gap,
            margin: margin
        )

        let bubbleY = placement.origin.y + shadowPad
        let bubbleTop = bubbleY + 430
        XCTAssertGreaterThanOrEqual(bubbleY, shortScreen.minY + margin)
        XCTAssertLessThanOrEqual(bubbleTop, shortScreen.maxY - margin)
    }
}
