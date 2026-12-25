import AppKit
import SwiftUI
import os

enum MessageHistoryPage {
    static let size = 60
}

/// Distance-based continuous prefetch gate that triggers older-page loads ahead
/// of the top edge (including trackpad momentum) while preventing runaway loops
/// when the user rests near the top.
struct HistoryPrefetchController {
    private(set) var armed = true
    private var lastTriggerOffset: CGFloat?

    static func threshold(visibleHeight: CGFloat) -> CGFloat {
        max(450, visibleHeight * 1.25)
    }

    mutating func observe(
        offset: CGFloat,
        visibleHeight: CGFloat,
        upward: Bool,
        canLoad: Bool
    ) -> Bool {
        guard canLoad else { return false }
        let limit = Self.threshold(visibleHeight: visibleHeight)
        if offset > limit {
            armed = true
            lastTriggerOffset = nil
            return false
        }
        guard upward || offset <= 2 else { return false }
        if armed {
            armed = false
            lastTriggerOffset = offset
            return true
        }
        if offset <= 2 {
            if let last = lastTriggerOffset, last <= 2 {
                return false
            }
            lastTriggerOffset = offset
            return true
        }
        if let last = lastTriggerOffset, last - offset >= 48 {
            lastTriggerOffset = offset
            return true
        }
        return false
    }

    mutating func didFinishLoad(didPrepend: Bool, currentOffset: CGFloat, visibleHeight: CGFloat) {
        let limit = Self.threshold(visibleHeight: visibleHeight)
        if currentOffset > limit {
            armed = true
            lastTriggerOffset = nil
        } else {
            armed = false
            lastTriggerOffset = didPrepend ? currentOffset : min(currentOffset, lastTriggerOffset ?? currentOffset)
        }
    }

    mutating func consume(at offset: CGFloat) {
        armed = false
        lastTriggerOffset = offset
    }

    mutating func reset() {
        armed = true
        lastTriggerOffset = nil
    }
}

/// Lightweight observable model passed into NSTableView cells so toggling
/// scroll motion suppresses hover toolbars without reloading table rows.
@MainActor @Observable
final class ChatMotionModel {
    var isMoving = false
}

@MainActor @Observable
final class ChatScrollCoordinator: NSObject {
    enum Phase { case openingThread, followingLatest, readingHistory, loadingOlder, jumpingToLatest, settling }
    var phase = Phase.openingThread
    var following: Bool { phase != .readingHistory && phase != .loadingOlder }
    var unread = 0
    var isNearBottomForRead = true
    var isUpwardScrollLocked = false
    var isSettlingPrepend = false
    var shouldGateUpwardScroll: Bool { phase == .loadingOlder || isSettlingPrepend }
    var moving = false {
        didSet {
            if motion.isMoving != moving {
                motion.isMoving = moving
            }
        }
    }
    let motion = ChatMotionModel()
    let metrics = ScrollMetricsModel()

    @ObservationIgnored var onScrollToBottom: ((Bool) -> Void)?
    @ObservationIgnored var onScrollToMessage: ((String, Bool) -> Void)?
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var start = 0.0
    @ObservationIgnored private var duration = 0.0
    @ObservationIgnored private var origin: CGFloat = 0
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var lastOffset = CGFloat.infinity
    @ObservationIgnored private var prefetch = HistoryPrefetchController()
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var settleFallbackTask: Task<Void, Never>?

    static func seconds(pages: CGFloat) -> Double {
        pages < 1 ? 0.18 : pages < 3 ? 0.24 : pages < 8 ? 0.30 : 0.36
    }

    func reset() {
        stop()
        historyTask?.cancel()
        historyTask = nil
        settleFallbackTask?.cancel()
        settleFallbackTask = nil
        prefetch.reset()
        lastOffset = .infinity
        phase = .openingThread
        unread = 0
        isNearBottomForRead = true
        isUpwardScrollLocked = false
        isSettlingPrepend = false
    }

    func finishPrependSettlement() {
        settleFallbackTask?.cancel()
        settleFallbackTask = nil
        isSettlingPrepend = false
        isUpwardScrollLocked = false
    }

    func stop() {
        link?.invalidate()
        link = nil
        idle?.cancel()
        moving = false
    }

    func updateReadProximity(offset: CGFloat, maximum: CGFloat, visibleHeight: CGFloat) {
        let near = visibleHeight > 0 && (maximum - offset) <= 48
        if isNearBottomForRead != near {
            isNearBottomForRead = near
        }
    }

    func userScroll(_ offset: CGFloat, _ maximum: CGFloat, store: WorkspaceStore) {
        handleScroll(
            offset: offset,
            maximum: maximum,
            visibleHeight: metrics.visibleHeight,
            userInitiated: true,
            store: store
        )
    }

    func handleScroll(
        offset: CGFloat,
        maximum: CGFloat,
        visibleHeight: CGFloat,
        userInitiated: Bool,
        store: WorkspaceStore
    ) {
        updateReadProximity(offset: offset, maximum: maximum, visibleHeight: visibleHeight)
        let upward = offset < lastOffset - 0.5 || offset <= 1
        lastOffset = offset

        if userInitiated {
            if link != nil { stop() }
            idle?.cancel()
            moving = true
            idle = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(130))
                if !Task.isCancelled { self?.moving = false }
            }
            if maximum - offset > 110 || (upward && offset <= 1) {
                if following { store.readHistory() }
                if phase != .loadingOlder {
                    phase = .readingHistory
                }
            } else if maximum - offset < 50 && !upward && !following {
                jump(store, animated: false)
                return
            }
        }

        guard phase == .readingHistory || (userInitiated && upward) else { return }
        let canLoad = historyTask == nil
            && !store.isLoadingOlderMessages
            && !store.historyReachedBeginning
            && !store.historyLoadNeedsRetry
        if prefetch.observe(offset: offset, visibleHeight: visibleHeight, upward: upward, canLoad: canLoad) {
            load(store)
        }
    }

    func handleTopEdgeWheel(offset: CGFloat, upward: Bool, store: WorkspaceStore) {
        guard upward, offset <= 2 else { return }
        let canLoad = historyTask == nil
            && !store.isLoadingOlderMessages
            && !store.historyReachedBeginning
            && !store.historyLoadNeedsRetry
        guard canLoad else { return }
        prefetch.reset()
        if prefetch.observe(offset: offset, visibleHeight: metrics.visibleHeight, upward: true, canLoad: true) {
            load(store)
        }
    }

    func load(_ store: WorkspaceStore, retry: Bool = false) {
        guard !store.isLoadingOlderMessages, !store.historyReachedBeginning,
              retry || !store.historyLoadNeedsRetry,
              historyTask == nil, let threadID = store.selectedThreadID else { return }
        prefetch.consume(at: metrics.scrollOffset)
        if following { stop() }
        phase = .loadingOlder
        historyTask = Task { @MainActor [weak self] in
            let didPrepend = await store.loadOlderPage(for: threadID)
            guard !Task.isCancelled, let self else { return }
            self.historyTask = nil
            if self.phase == .loadingOlder { self.phase = .readingHistory }
            self.prefetch.didFinishLoad(
                didPrepend: didPrepend,
                currentOffset: self.metrics.scrollOffset,
                visibleHeight: self.metrics.visibleHeight
            )
            if didPrepend {
                self.isSettlingPrepend = true
                self.settleFallbackTask?.cancel()
                self.settleFallbackTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(180))
                    guard !Task.isCancelled else { return }
                    self?.finishPrependSettlement()
                }
            } else {
                self.finishPrependSettlement()
            }
        }
    }

    func jump(_ store: WorkspaceStore, animated: Bool = true) {
        guard phase != .jumpingToLatest else { return }
        stop()
        finishPrependSettlement()
        phase = .jumpingToLatest
        unread = 0
        store.jumpToLatest()
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let view = metrics.scrollView, metrics.visibleHeight > 0 else {
            metrics.scrollTo(offset: metrics.maxOffset)
            onScrollToBottom?(false)
            phase = .followingLatest
            updateReadProximity(offset: metrics.maxOffset, maximum: metrics.maxOffset, visibleHeight: metrics.visibleHeight)
            return
        }
        let distance = metrics.maxOffset - metrics.scrollOffset
        if distance <= 2 {
            phase = .followingLatest
            updateReadProximity(offset: metrics.maxOffset, maximum: metrics.maxOffset, visibleHeight: metrics.visibleHeight)
            return
        }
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
        let target = origin + (metrics.maxOffset - origin) * (1 - pow(1 - t, 3))
        metrics.scrollTo(offset: target)
        if t >= 1 {
            stop()
            phase = .followingLatest
            onScrollToBottom?(false)
            updateReadProximity(offset: metrics.maxOffset, maximum: metrics.maxOffset, visibleHeight: metrics.visibleHeight)
        }
    }
}
