import Foundation
import Testing
@testable import MessengerNative

@Test func zaloAccountMonitorExcludesActiveAndDuplicateSessions() {
    let slots = [
        ZaloAccountSlot(id: "a", name: "A", accountID: "1"),
        ZaloAccountSlot(id: "b", name: "B", accountID: "1"),
        ZaloAccountSlot(id: "c", name: "C", accountID: "2"),
        ZaloAccountSlot(id: "d", name: "D", accountID: "2"),
        ZaloAccountSlot(id: "e", name: "E")
    ]
    #expect(ZaloAccountMonitoring.candidates(slots: slots, selectedSlot: "a", activeAccount: "1").map(\.id) == ["c"])
}

@MainActor @Test func zaloVideoSizePreservesPortraitAndLandscape() {
    let portrait = MessageAttachment(kind: "video", url: "", aspectRatio: 0.5)
    let landscape = MessageAttachment(kind: "video", url: "", aspectRatio: 2)
    let p = ZaloInlineVideoView.size(for: portrait, maxWidth: 280)
    let l = ZaloInlineVideoView.size(for: landscape, maxWidth: 280)
    #expect(p.width == 160 && p.height == 320)
    #expect(l.width == 280 && l.height == 140)
}

@Test func zaloSearchHighlightsUTF16Ranges() {
    let text = "😀 Đà Nẵng, ĐÀ NẴNG"
    let ranges = MessageSearchHighlight.ranges(in: text, query: "đà nẵng")
    #expect(ranges.count == 2)
    #expect(ranges.first?.location == 3)
    #expect(MessageSearchHighlight.ranges(in: text, query: "").isEmpty)
}

@Test func zaloSearchNavigationWraps() {
    #expect(InThreadSearchFormatting.nextIndex(current: nil, count: 0, backwards: false) == nil)
    #expect(InThreadSearchFormatting.nextIndex(current: nil, count: 3, backwards: false) == 0)
    #expect(InThreadSearchFormatting.nextIndex(current: nil, count: 3, backwards: true) == 2)
    #expect(InThreadSearchFormatting.nextIndex(current: 2, count: 3, backwards: false) == 0)
    #expect(InThreadSearchFormatting.nextIndex(current: 0, count: 3, backwards: true) == 2)
}

struct ZaloPendingFileTests {
    @Test @MainActor func stagesAndRemovesFilesPerThread() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("report.pdf")
        let second = root.appendingPathComponent("notes.txt")
        try Data("report".utf8).write(to: first)
        try Data("notes".utf8).write(to: second)
        let store = ZaloStore()
        defer { store.clearPendingFiles() }
        store.selectedThreadID = "u-1"
        store.stageFiles([first, second])
        #expect(store.pendingFiles.map(\.name) == ["report.pdf", "notes.txt"])
        let staged = try #require(store.pendingFiles.first)
        #expect(try Data(contentsOf: staged.url) == Data("report".utf8))
        store.selectedThreadID = "u-2"
        #expect(store.pendingFiles.isEmpty)
        store.stageFiles([second])
        store.selectedThreadID = "u-1"
        store.removePendingFile(staged.id)
        #expect(store.pendingFiles.count == 1)
        #expect(!FileManager.default.fileExists(atPath: staged.url.path))
        let remaining = try #require(store.pendingFiles.first)
        store.pendingFilesByThread["u-1"]?[0].uncertain = true
        store.removePendingFile(remaining.id)
        #expect(store.pendingFiles.count == 1)
        store.confirmPendingFileNotSent(remaining.id)
        #expect(store.pendingFiles.first?.uncertain == false)
    }

    @Test func rejectsDirectoriesAndEmptyFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let empty = root.appendingPathComponent("empty")
        try Data().write(to: empty)
        #expect(throws: (any Error).self) { try ZaloPendingFile.stage(root) }
        #expect(throws: (any Error).self) { try ZaloPendingFile.stage(empty) }
    }
}
