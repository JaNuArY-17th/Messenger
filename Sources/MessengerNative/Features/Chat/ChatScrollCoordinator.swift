import AppKit
import SwiftUI
import os

@MainActor @Observable
final class ChatScrollCoordinator: NSObject {
    enum Phase { case openingThread, followingLatest, readingHistory, loadingOlder, jumpingToLatest, settling }
    var phase = Phase.openingThread
    var following: Bool { phase != .readingHistory && phase != .loadingOlder }
    var unread = 0
    @ObservationIgnored var moving = false
    let metrics = ScrollMetricsModel()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var start = 0.0
    @ObservationIgnored private var duration = 0.0
    @ObservationIgnored private var origin: CGFloat = 0
    @ObservationIgnored private var idle: Task<Void,Never>?
    @ObservationIgnored private var lastLoad = -Double.infinity
    @ObservationIgnored private var lastOffset = CGFloat.infinity

    static func seconds(pages: CGFloat) -> Double {
        pages < 1 ? 0.18 : pages < 3 ? 0.24 : pages < 8 ? 0.30 : 0.36
    }

    func reset() {
        stop()
        metrics.clearPrependAnchor()
        lastOffset = .infinity
        lastLoad = -.infinity
        phase = .openingThread
        unread = 0
    }

    func stop() {
        link?.invalidate()
        link = nil
        idle?.cancel()
        moving = false
    }

    func userScroll(_ offset: CGFloat, _ maximum: CGFloat, store: MessengerStore) {
        let upward = offset < lastOffset || offset <= 1
        lastOffset = offset
        if link != nil { stop() }
        idle?.cancel()
        metrics.clearPrependAnchor()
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
        if upward && offset <= min(420, max(180, metrics.visibleHeight / 2)) { load(store) }
    }

    func load(_ store: MessengerStore, retry: Bool = false) {
        let now = CACurrentMediaTime()
        guard !store.isLoadingOlderMessages, !store.historyReachedBeginning,
              retry || now - lastLoad > 0.7 else { return }
        lastLoad = now
        if following { stop() }
        phase = .loadingOlder
        capture()
        store.loadOlderMessages()
    }

    func capture() {
        guard !following else { return }
        metrics.capturePrependAnchor()
    }

    func jump(_ store: MessengerStore, animated: Bool = true) {
        guard phase != .jumpingToLatest else { return }
        stop()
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
