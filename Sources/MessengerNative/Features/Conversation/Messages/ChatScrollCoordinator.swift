import AppKit
import SwiftUI
import os

enum MessageHistoryPage {
    static let size = 40
}

/// A page is loaded once per visit to the top. Layout changes cannot rearm it.
struct HistoryScrollGate {
    private(set) var armed = true
    private var consumedGesture: UUID?

    mutating func observe(offset: CGFloat, gesture: UUID, upward: Bool, canLoad: Bool) -> Bool {
        guard canLoad else { return false }
        if offset > 1 { armed = true }
        guard armed, consumedGesture != gesture, upward, offset <= 1 else { return false }
        armed = false
        consumedGesture = gesture
        return true
    }

    mutating func consume() { armed = false }
}

struct HistoryRowAnchor {
    let id: String
    private(set) var y: CGFloat
    private var scrollOffset: CGFloat

    init(id: String, y: CGFloat, scrollOffset: CGFloat) {
        self.id = id
        self.y = y
        self.scrollOffset = scrollOffset
    }

    mutating func userScrolled(to offset: CGFloat) {
        y -= offset - scrollOffset
        scrollOffset = offset
    }

    mutating func didCorrectScroll(to offset: CGFloat) { scrollOffset = offset }

    func correction(for frame: CGRect) -> CGFloat { frame.minY - y }
}

@MainActor @Observable
final class ChatScrollCoordinator: NSObject {
    enum Phase { case openingThread, followingLatest, readingHistory, loadingOlder, jumpingToLatest, settling }
    var phase = Phase.openingThread
    var following: Bool { phase != .readingHistory && phase != .loadingOlder }
    var unread = 0
    var moving = false
    let metrics = ScrollMetricsModel()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var start = 0.0
    @ObservationIgnored private var duration = 0.0
    @ObservationIgnored private var origin: CGFloat = 0
    @ObservationIgnored private var idle: Task<Void,Never>?
    @ObservationIgnored private var lastOffset = CGFloat.infinity
    @ObservationIgnored private var historyGate = HistoryScrollGate()
    @ObservationIgnored private var rowFrames: [String: CGRect] = [:]
    @ObservationIgnored private var anchors: [String: HistoryRowAnchor] = [:]
    @ObservationIgnored private var anchoring = false
    @ObservationIgnored private var anchorDocumentHeight: CGFloat?
    @ObservationIgnored private var correctionScheduled = false
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var anchorRelease: Task<Void, Never>?

    static func seconds(pages: CGFloat) -> Double {
        pages < 1 ? 0.18 : pages < 3 ? 0.24 : pages < 8 ? 0.30 : 0.36
    }

    func reset() {
        stop()
        historyTask?.cancel()
        historyTask = nil
        clearAnchor()
        rowFrames.removeAll()
        historyGate = HistoryScrollGate()
        lastOffset = .infinity
        phase = .openingThread
        unread = 0
    }

    func stop() {
        link?.invalidate()
        link = nil
        idle?.cancel()
        moving = false
    }

    func userScroll(_ offset: CGFloat, _ maximum: CGFloat, store: WorkspaceStore) {
        let upward = offset < lastOffset || offset <= 1
        lastOffset = offset
        if link != nil { stop() }
        idle?.cancel()
        for id in Array(anchors.keys) { anchors[id]?.userScrolled(to: offset) }
        moving = true
        idle = Task {
            try? await Task.sleep(for: .milliseconds(130))
            if !Task.isCancelled { moving = false }
        }
        if maximum - offset > 110 || (upward && offset <= 1) {
            if following { store.readHistory() }
            phase = .readingHistory
        } else if maximum - offset < 50 && !upward && !following {
            jump(store, animated: false)
        }
    }

    func historyScrollIntent(offset: CGFloat, gesture: UUID, upward: Bool, store: WorkspaceStore) {
        let canLoad = historyTask == nil && !store.isLoadingOlderMessages && !store.historyReachedBeginning && !store.historyLoadNeedsRetry
        if historyGate.observe(offset: offset, gesture: gesture, upward: upward, canLoad: canLoad) { load(store) }
    }

    func load(_ store: WorkspaceStore, retry: Bool = false) {
        guard !store.isLoadingOlderMessages, !store.historyReachedBeginning,
              retry || !store.historyLoadNeedsRetry,
              historyTask == nil, let threadID = store.selectedThreadID else { return }
        historyGate.consume()
        if following { stop() }
        phase = .loadingOlder
        captureAnchor()
        historyTask = Task { @MainActor [weak self] in
            _ = await store.loadOlderPage(for: threadID)
            guard !Task.isCancelled, let self else { return }
            self.historyTask = nil
            if self.phase == .loadingOlder { self.phase = .readingHistory }
            self.anchorRelease = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                self?.clearAnchor()
            }
        }
    }

    func rowFrameChanged(_ id: String, frame: CGRect) {
        rowFrames[id] = frame
        guard anchoring else { return }
        if anchors.isEmpty { captureVisibleRows() }
        guard anchors[id] != nil, !correctionScheduled else { return }
        correctionScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.correctionScheduled = false
            guard self.anchoring,
                  let anchor = self.anchors.values.filter({ candidate in
                      guard let frame = self.rowFrames[candidate.id] else { return false }
                      return frame.maxY > 0 && frame.minY < self.metrics.visibleHeight
                  }).min(by: { $0.y < $1.y }),
                  let frame = self.rowFrames[anchor.id] else { return }
            let delta = anchor.correction(for: frame)
            if abs(delta) > 1 {
                self.metrics.adjustScroll(by: delta)
                self.updateAnchorScrollOffsets()
            }
        }
    }

    func rowDisappeared(_ id: String) {
        rowFrames.removeValue(forKey: id)
    }

    private func captureAnchor() {
        anchorRelease?.cancel()
        anchorRelease = nil
        anchoring = true
        anchorDocumentHeight = metrics.scrollView?.documentView?.bounds.height
        metrics.onDocumentHeightChange = { [weak self] height in
            self?.documentHeightChanged(height)
        }
        anchors.removeAll()
        captureVisibleRows()
    }

    private func documentHeightChanged(_ height: CGFloat) {
        guard anchoring, let oldHeight = anchorDocumentHeight else { return }
        let delta = height - oldHeight
        guard abs(delta) > 1 else { return }
        anchorDocumentHeight = height
        metrics.adjustScroll(by: delta)
        updateAnchorScrollOffsets()
    }

    private func captureVisibleRows() {
        for (id, frame) in rowFrames where frame.maxY > 0 && frame.minY < metrics.visibleHeight {
            anchors[id] = HistoryRowAnchor(id: id, y: frame.minY, scrollOffset: metrics.scrollOffset)
        }
    }

    private func updateAnchorScrollOffsets() {
        for id in Array(anchors.keys) { anchors[id]?.didCorrectScroll(to: metrics.scrollOffset) }
    }

    func clearAnchor() {
        anchorRelease?.cancel()
        anchorRelease = nil
        anchoring = false
        anchors.removeAll()
        anchorDocumentHeight = nil
        metrics.onDocumentHeightChange = nil
    }

    func jump(_ store: WorkspaceStore, animated: Bool = true) {
        guard phase != .jumpingToLatest else { return }
        stop()
        clearAnchor()
        phase = .jumpingToLatest
        unread = 0
        store.jumpToLatest()
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let view = metrics.scrollView, metrics.visibleHeight > 0 else {
            metrics.scrollTo(offset: metrics.maxOffset)
            phase = .settling
            return
        }
        let distance = metrics.maxOffset - metrics.scrollOffset
        duration = Self.seconds(pages: distance / metrics.visibleHeight)
        origin = max(metrics.scrollOffset, metrics.maxOffset - 3 * metrics.visibleHeight)
        start = CACurrentMediaTime()
        moving = true
        let timer = view.displayLink(target: self, selector: #selector(frame))
        link = timer
        timer.add(to: .main, forMode: .common)
    }

    @objc private func frame() {
        let t = min(1, (CACurrentMediaTime() - start) / duration)
        metrics.scrollTo(offset: origin + (metrics.maxOffset - origin) * (1 - pow(1 - t, 3)))
        if t >= 1 {
            stop()
            phase = .settling
        }
    }
}
