import AppKit
import Observation
import SwiftUI

/// Observable scroll metrics bridged from the underlying `NSScrollView`.
@MainActor
@Observable
final class ScrollMetricsModel {
    weak var scrollView: NSScrollView?
    var contentHeight: CGFloat = 0
    var visibleHeight: CGFloat = 0
    var scrollOffset: CGFloat = 0
    var isScrolling: Bool = false
    var isHovered: Bool = false
    var isDragging: Bool = false
    var onScrollTowardHistory: (() -> Void)?
    var onUserScrollOffsetChange: ((CGFloat, CGFloat) -> Void)?

    @ObservationIgnored
    private var hideWorkItem: DispatchWorkItem?

    var isScrollable: Bool {
        contentHeight > visibleHeight + 1
    }

    var maxOffset: CGFloat {
        max(0, contentHeight - visibleHeight)
    }

    func update(contentHeight: CGFloat, visibleHeight: CGFloat, scrollOffset: CGFloat, userScrolled: Bool) {
        let offsetChanged = abs(self.scrollOffset - scrollOffset) > 0.5
        self.contentHeight = contentHeight
        self.visibleHeight = visibleHeight
        self.scrollOffset = min(max(0, scrollOffset), max(0, contentHeight - visibleHeight))

        if userScrolled && contentHeight > visibleHeight + 1 {
            if offsetChanged {
                bumpVisibility()
            }
            onUserScrollOffsetChange?(self.scrollOffset, maxOffset)
        }
    }

    func bumpVisibility() {
        isScrolling = true
        hideWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if !self.isHovered && !self.isDragging {
                self.isScrolling = false
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: item)
    }

    func scrollTo(offset: CGFloat, userInitiated: Bool = false) {
        guard let scrollView,
              let documentView = scrollView.documentView else { return }

        let clipView = scrollView.contentView
        let docBounds = documentView.bounds
        let visibleBounds = clipView.bounds
        let clampedOffset = min(max(0, offset), maxOffset)

        let targetY: CGFloat
        if clipView.isFlipped {
            targetY = docBounds.minY + clampedOffset
        } else {
            targetY = docBounds.maxY - visibleBounds.height - clampedOffset
        }

        clipView.scroll(to: NSPoint(x: visibleBounds.origin.x, y: targetY))
        scrollView.reflectScrolledClipView(clipView)
        scrollOffset = clampedOffset
        if userInitiated {
            bumpVisibility()
            onUserScrollOffsetChange?(clampedOffset, maxOffset)
        }
    }
}

/// Drop-in `ScrollView` replacement with a minimal floating pill scrollbar (no outer track or wrapper).
struct CustomScrollView<Content: View>: View {
    private let showsIndicators: Bool
    private let onUserScrollOffsetChange: ((CGFloat, CGFloat) -> Void)?
    private let onScrollTowardHistory: (() -> Void)?
    private let content: () -> Content

    @State private var model = ScrollMetricsModel()

    init(
        showsIndicators: Bool = true,
        onUserScrollOffsetChange: ((CGFloat, CGFloat) -> Void)? = nil,
        onScrollTowardHistory: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.showsIndicators = showsIndicators
        self.onUserScrollOffsetChange = onUserScrollOffsetChange
        self.onScrollTowardHistory = onScrollTowardHistory
        self.content = content
    }

    var body: some View {
        ScrollView {
            content()
                .background {
                    ScrollViewBridge(
                        model: model,
                        onUserScrollOffsetChange: onUserScrollOffsetChange,
                        onScrollTowardHistory: onScrollTowardHistory
                    )
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                }
        }
        .scrollIndicators(.never)
        .overlay(alignment: .trailing) {
            if showsIndicators {
                CustomScrollbarOverlay(model: model)
            }
        }
    }
}

/// Minimal floating capsule scrollbar thumb without any background track or container.
private struct CustomScrollbarOverlay: View {
    @Bindable var model: ScrollMetricsModel
    @State private var dragStartOffset: CGFloat?

    private let verticalInset: CGFloat = 6
    private let trailingInset: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            if model.isScrollable {
                let trackHeight = max(0, geo.size.height - verticalInset * 2)
                let ratio = min(1, model.visibleHeight / max(1, model.contentHeight))
                let thumbHeight = min(trackHeight, max(28, trackHeight * ratio))
                let availableTravel = max(1, trackHeight - thumbHeight)
                let progress = model.maxOffset > 0 ? (model.scrollOffset / model.maxOffset) : 0
                let thumbY = verticalInset + availableTravel * min(1, max(0, progress))
                let isActive = model.isHovered || model.isDragging
                let isVisible = model.isScrolling || isActive

                ZStack(alignment: .topTrailing) {
                    Color.clear
                        .frame(width: 16, height: geo.size.height)
                        .contentShape(Rectangle())

                    Capsule()
                        .fill(Color.primary.opacity(isActive ? 0.42 : 0.28))
                        .frame(width: isActive ? 7 : 6, height: thumbHeight)
                        .offset(x: -trailingInset, y: thumbY)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .opacity(isVisible ? 1 : 0)
                .animation(.easeInOut(duration: 0.18), value: isVisible)
                .animation(.easeOut(duration: 0.12), value: isActive)
                .onHover { hovering in
                    model.isHovered = hovering
                    if hovering {
                        model.isScrolling = true
                    } else if !model.isDragging {
                        model.bumpVisibility()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if dragStartOffset == nil {
                                model.isDragging = true
                                dragStartOffset = model.scrollOffset
                            }
                            let startOffset = dragStartOffset ?? model.scrollOffset
                            let deltaProgress = value.translation.height / availableTravel
                            let targetOffset = startOffset + deltaProgress * model.maxOffset
                            model.scrollTo(offset: targetOffset, userInitiated: true)
                        }
                        .onEnded { _ in
                            dragStartOffset = nil
                            model.isDragging = false
                            model.bumpVisibility()
                        }
                )
            }
        }
        .frame(width: 16)
    }
}

private struct ScrollViewBridge: NSViewRepresentable {
    let model: ScrollMetricsModel
    let onUserScrollOffsetChange: ((CGFloat, CGFloat) -> Void)?
    let onScrollTowardHistory: (() -> Void)?

    func makeNSView(context: Context) -> ScrollObserverNSView {
        let view = ScrollObserverNSView()
        view.model = model
        model.onScrollTowardHistory = onScrollTowardHistory
        model.onUserScrollOffsetChange = onUserScrollOffsetChange
        return view
    }

    func updateNSView(_ nsView: ScrollObserverNSView, context: Context) {
        nsView.model = model
        model.onScrollTowardHistory = onScrollTowardHistory
        model.onUserScrollOffsetChange = onUserScrollOffsetChange
        nsView.attachIfNeeded()
    }
}

private final class ScrollObserverNSView: NSView {
    weak var model: ScrollMetricsModel?
    private weak var observedScrollView: NSScrollView?
    private let observerBag = ObserverBag()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        attachIfNeeded()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        attachIfNeeded()
    }

    func attachIfNeeded() {
        guard window != nil, let scrollView = enclosingScrollView else {
            detach()
            return
        }
        if observedScrollView === scrollView {
            syncMetrics(userScrolled: false)
            return
        }

        detach()
        observedScrollView = scrollView
        model?.scrollView = scrollView

        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        clipView.postsFrameChangedNotifications = true
        scrollView.documentView?.postsFrameChangedNotifications = true

        if model?.onScrollTowardHistory != nil {
            observerBag.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let scrollView = observedScrollView,
                      event.window === scrollView.window, event.scrollingDeltaY > 0,
                      abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
                      event.momentumPhase.isEmpty,
                      scrollView.contentView.bounds.contains(scrollView.contentView.convert(event.locationInWindow, from: nil))
                else { return event }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    syncMetrics(userScrolled: true)
                    if let model, model.scrollOffset <= 72 { model.onScrollTowardHistory?() }
                }
                return event
            }
        }

        let nc = NotificationCenter.default
        observerBag.add(
            nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.syncMetrics(userScrolled: false)
                }
            }
        )
        observerBag.add(
            nc.addObserver(forName: NSScrollView.didLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.syncMetrics(userScrolled: true)
                }
            }
        )
        observerBag.add(
            nc.addObserver(forName: NSView.frameDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.syncMetrics(userScrolled: false)
                }
            }
        )
        if let docView = scrollView.documentView {
            observerBag.add(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: docView, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.syncMetrics(userScrolled: false)
                    }
                }
            )
        }

        Task { @MainActor [weak self] in
            self?.syncMetrics(userScrolled: false)
        }
    }

    private func detach() {
        observerBag.removeAll()
        observedScrollView = nil
    }

    @MainActor
    private func syncMetrics(userScrolled: Bool) {
        guard let scrollView = observedScrollView,
              let documentView = scrollView.documentView else { return }

        let clipView = scrollView.contentView
        let docBounds = documentView.bounds
        let visibleBounds = clipView.bounds

        let offset: CGFloat
        if clipView.isFlipped {
            offset = visibleBounds.origin.y - docBounds.minY
        } else {
            offset = docBounds.maxY - visibleBounds.maxY
        }

        model?.update(
            contentHeight: docBounds.height,
            visibleHeight: visibleBounds.height,
            scrollOffset: offset,
            userScrolled: userScrolled
        )
    }
}

private final class ObserverBag {
    private var tokens: [NSObjectProtocol] = []
    var eventMonitor: Any?

    func add(_ token: NSObjectProtocol) {
        tokens.append(token)
    }

    func removeAll() {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        let nc = NotificationCenter.default
        for token in tokens {
            nc.removeObserver(token)
        }
        tokens.removeAll()
    }

    deinit {
        removeAll()
    }
}
