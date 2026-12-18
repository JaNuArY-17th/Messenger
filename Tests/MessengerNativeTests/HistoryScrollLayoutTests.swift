import AppKit
import SwiftUI
import XCTest
@testable import MessengerNative

@MainActor @Observable private final class HistoryLayoutFixture {
    var ids = Array(40..<140).map(String.init)
    let scroll = ChatScrollCoordinator()
    @ObservationIgnored var frames: [String: CGRect] = [:]
}

private struct HistoryLayoutFixtureView: View {
    let fixture: HistoryLayoutFixture
    @Namespace private var space

    var body: some View {
        let coordinate = space
        CustomScrollView(metrics: fixture.scroll.metrics) {
            LazyVStack(spacing: 0) {
                ForEach(fixture.ids, id: \.self) { id in
                    Text(id).frame(height: 40)
                        .id(id)
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(coordinate)) } action: { frame in
                            fixture.frames[id] = frame
                            fixture.scroll.rowFrameChanged(id, frame: frame)
                        }
                        .onDisappear {
                            fixture.frames.removeValue(forKey: id)
                            fixture.scroll.rowDisappeared(id)
                        }
                }
            }
        }
        .coordinateSpace(name: coordinate)
        .frame(width: 400, height: 400)
    }
}

final class HistoryScrollLayoutTests: XCTestCase {
    @MainActor func testPrependAndIncomingMessageKeepVisibleRowInPlace() async throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("A macOS display is required") }
        _ = NSApplication.shared
        let fixture = HistoryLayoutFixture()
        let window = NSWindow(contentRect: NSRect(x: -2000, y: 0, width: 400, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: HistoryLayoutFixtureView(fixture: fixture))
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil; fixture.scroll.reset() }

        try await Task.sleep(for: .milliseconds(400))
        fixture.scroll.metrics.scrollTo(offset: 120)
        try await Task.sleep(for: .milliseconds(200))
        let before = try XCTUnwrap(fixture.frames["43"])

        let store = WorkspaceStore()
        let messenger = try XCTUnwrap(store.session as? MessengerStore)
        messenger.selectedThreadID = "123"
        fixture.scroll.phase = .readingHistory
        fixture.scroll.load(store)
        try await Task.sleep(for: .milliseconds(40))
        fixture.ids = Array(0..<40).map(String.init) + fixture.ids + ["new"]
        try await Task.sleep(for: .milliseconds(250))
        let after = try XCTUnwrap(fixture.frames["43"])
        XCTAssertEqual(after.minY, before.minY, accuracy: 2)
    }
}
