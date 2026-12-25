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
    var onScrollTowardHistory: ((CGFloat, UUID, Bool) -> Void)?
    var onScrollTowardEnd: ((CGFloat, CGFloat) -> Void)?
    var onUserScrollOffsetChange: ((CGFloat, CGFloat) -> Void)?
    @ObservationIgnored var onDocumentHeightChange: ((CGFloat) -> Void)?

    @ObservationIgnored
    private var hideWorkItem: DispatchWorkItem?
    /// Correct using the live clip view after SwiftUI has laid out a prepended page.
    func adjustScroll(by delta: CGFloat) {
        guard abs(delta) > 1, let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let offset = clip.isFlipped ? clip.bounds.minY - document.bounds.minY : document.bounds.maxY - clip.bounds.maxY
        contentHeight = document.bounds.height
        visibleHeight = clip.bounds.height
        scrollTo(offset: offset + delta)
    }

    var isScrollable: Bool {
        contentHeight > visibleHeight + 1
    }

    var maxOffset: CGFloat {
        max(0, contentHeight - visibleHeight)
    }

    func update(contentHeight: CGFloat, visibleHeight: CGFloat, scrollOffset: CGFloat, userScrolled: Bool) {
        let clampedOffset = min(max(0, scrollOffset), max(0, contentHeight - visibleHeight))
        let offsetChanged = abs(self.scrollOffset - clampedOffset) > 0.5
        if abs(self.contentHeight - contentHeight) > 0.5 {
            self.contentHeight = contentHeight
        }
        if abs(self.visibleHeight - visibleHeight) > 0.5 {
            self.visibleHeight = visibleHeight
        }
        if offsetChanged {
            self.scrollOffset = clampedOffset
        }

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

        if !userInitiated {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clipView.scroll(to: NSPoint(x: visibleBounds.origin.x, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
            CATransaction.commit()
        } else {
            clipView.scroll(to: NSPoint(x: visibleBounds.origin.x, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
        }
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
    private let onScrollTowardHistory: ((CGFloat, UUID, Bool) -> Void)?
    private let onScrollTowardEnd: ((CGFloat, CGFloat) -> Void)?
    private let content: () -> Content

    @State private var model: ScrollMetricsModel

    init(
        showsIndicators: Bool = true,
        metrics: ScrollMetricsModel? = nil,
        onUserScrollOffsetChange: ((CGFloat, CGFloat) -> Void)? = nil,
        onScrollTowardHistory: ((CGFloat, UUID, Bool) -> Void)? = nil,
        onScrollTowardEnd: ((CGFloat, CGFloat) -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        _model = State(initialValue: metrics ?? ScrollMetricsModel())
        self.showsIndicators = showsIndicators
        self.onUserScrollOffsetChange = onUserScrollOffsetChange
        self.onScrollTowardHistory = onScrollTowardHistory
        self.onScrollTowardEnd = onScrollTowardEnd
        self.content = content
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ScrollView {
            content()
                .background {
                    ScrollViewBridge(
                        model: model,
                        onUserScrollOffsetChange: onUserScrollOffsetChange,
                        onScrollTowardHistory: onScrollTowardHistory,
                        onScrollTowardEnd: onScrollTowardEnd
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

/// Minimal floating capsule scrollbar thumb that switches between Liquid Glass and Solid style.
struct CustomScrollbarOverlay: View {
    @Bindable var model: ScrollMetricsModel
    @State private var dragStartOffset: CGFloat?
    @State private var dragGestureID = UUID()

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let verticalInset: CGFloat = 6
    private let trailingInset: CGFloat = 4

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    private var usesGlass: Bool {
        liquidGlassEnabled && !reduceTransparency
    }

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

                    scrollbarThumb(isActive: isActive, thumbHeight: thumbHeight)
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
                                dragGestureID = UUID()
                            }
                            let startOffset = dragStartOffset ?? model.scrollOffset
                            let deltaProgress = value.translation.height / availableTravel
                            let targetOffset = startOffset + deltaProgress * model.maxOffset
                            model.scrollTo(offset: targetOffset, userInitiated: true)
                            model.onScrollTowardHistory?(model.scrollOffset, dragGestureID, deltaProgress < 0)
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

    @ViewBuilder
    private func scrollbarThumb(isActive: Bool, thumbHeight: CGFloat) -> some View {
        if usesGlass {
            Capsule()
                .fill(Color.primary.opacity(isActive ? 0.28 : 0.16))
                .frame(width: isActive ? 8 : 6.5, height: thumbHeight)
                .nativeGlass(in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(
                            Color.white.opacity(colorScheme == .dark ? 0.24 : 0.55),
                            lineWidth: 0.5
                        )
                        .allowsHitTesting(false)
                }
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.10),
                    radius: isActive ? 4 : 2.5,
                    y: 1
                )
        } else {
            Capsule()
                .fill(Color.primary.opacity(isActive ? 0.45 : 0.28))
                .frame(width: isActive ? 7 : 6, height: thumbHeight)
        }
    }
}

private struct ScrollViewBridge: NSViewRepresentable {
    let model: ScrollMetricsModel
    let onUserScrollOffsetChange: ((CGFloat, CGFloat) -> Void)?
    let onScrollTowardHistory: ((CGFloat, UUID, Bool) -> Void)?
    let onScrollTowardEnd: ((CGFloat, CGFloat) -> Void)?

    func makeNSView(context: Context) -> ScrollObserverNSView {
        let view = ScrollObserverNSView()
        view.model = model
        model.onScrollTowardHistory = onScrollTowardHistory
        model.onScrollTowardEnd = onScrollTowardEnd
        model.onUserScrollOffsetChange = onUserScrollOffsetChange
        return view
    }

    func updateNSView(_ nsView: ScrollObserverNSView, context: Context) {
        nsView.model = model
        model.onScrollTowardHistory = onScrollTowardHistory
        model.onScrollTowardEnd = onScrollTowardEnd
        model.onUserScrollOffsetChange = onUserScrollOffsetChange
        nsView.attachIfNeeded()
    }
}

private final class ScrollObserverNSView: NSView {
    weak var model: ScrollMetricsModel?
    private weak var observedScrollView: NSScrollView?
    private let observerBag = ObserverBag()
    private var wheelGestureID = UUID()
    private var lastWheelTimestamp: TimeInterval = 0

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

        if model?.onScrollTowardHistory != nil || model?.onScrollTowardEnd != nil {
            observerBag.eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let scrollView = observedScrollView,
                      event.window === scrollView.window,
                      abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
                      event.momentumPhase.isEmpty,
                      scrollView.contentView.bounds.contains(scrollView.contentView.convert(event.locationInWindow, from: nil))
                else { return event }
                let delta = event.scrollingDeltaY
                if event.phase.contains(.began) || (event.phase.isEmpty && event.timestamp - lastWheelTimestamp > 0.35) {
                    wheelGestureID = UUID()
                }
                lastWheelTimestamp = event.timestamp
                guard delta != 0 else { return event }
                let gestureID = wheelGestureID
                DispatchQueue.main.async { [weak self] in
                    guard let self, let model = self.model, let view = self.observedScrollView,
                          let document = view.documentView else { return }
                    let clip = view.contentView
                    let offset = clip.isFlipped ? clip.bounds.minY - document.bounds.minY : document.bounds.maxY - clip.bounds.maxY
                    model.onScrollTowardHistory?(max(0, offset), gestureID, delta > 0)
                    if delta < 0, model.maxOffset - model.scrollOffset <= 120 {
                        model.onScrollTowardEnd?(model.scrollOffset, model.maxOffset)
                    }
                }
                return event
            }
        }

        let nc = NotificationCenter.default
        observerBag.add(
            nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleMetrics(user: false) }
            }
        )
        observerBag.add(
            nc.addObserver(forName: NSScrollView.didLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleMetrics(user: true) }
            }
        )
        observerBag.add(
            nc.addObserver(forName: NSView.frameDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleMetrics(user: false) }
            }
        )
        if let docView = scrollView.documentView {
            observerBag.add(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: docView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if self.model?.onDocumentHeightChange != nil {
                            self.syncMetrics(userScrolled: false)
                        } else {
                            self.scheduleMetrics(user: false)
                        }
                    }
                }
            )
        }

        Task { @MainActor [weak self] in
            self?.syncMetrics(userScrolled: false)
        }
    }

    private var pendingUser = false
    private var scheduled = false
    private func scheduleMetrics(user: Bool) {
        pendingUser = pendingUser || user
        guard !scheduled else { return }
        scheduled = true
        let fps = window?.screen?.maximumFramesPerSecond ?? 60
        DispatchQueue.main.asyncAfter(deadline: .now() + 1 / Double(max(60, fps))) { [weak self] in
            guard let self else { return }
            scheduled = false
            let user = pendingUser
            pendingUser = false
            syncMetrics(userScrolled: user)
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
        model?.onDocumentHeightChange?(docBounds.height)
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
