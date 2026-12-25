import AppKit
import SwiftUI

enum ChatHistoryHeaderState: Equatable {
    case loading
    case retry
    case offline
    case noOlder
    case beginning
    case spacer
}

enum ChatTableRow: Equatable {
    case historyHeader(ChatHistoryHeaderState)
    case message(id: String, message: Message, grouping: MessageGroupInfo, isFirstMessage: Bool, isHighlighted: Bool)
    case typingIndicator
    case bottomSpacer

    var stableID: String {
        switch self {
        case .historyHeader: return "__history_header__"
        case .message(let id, _, _, _, _): return id
        case .typingIndicator: return "__typing_indicator__"
        case .bottomSpacer: return "__bottom_spacer__"
        }
    }
}

struct ChatTableRenderConfig: Equatable {
    let threadID: String
    let isGroup: Bool
    let headerTitle: String
    let headerAvatarURL: String?
    let maxBubbleWidth: CGFloat
    let accentColor: Color
    let themeGradient: [Color]
    let themeIncoming: Color?
    let themeOutgoingText: Color?
    let themeIncomingText: Color?
    let fontSize: Double
    let fontID: String
    let cornerRadius: Double
    let isCompact: Bool
    let isVietnamese: Bool
    let capabilities: MessagingCapabilities
    let colorScheme: ColorScheme
    let liquidGlassEnabled: Bool
    var isZaloReactionStyle: Bool = false
    var hideMatchingLinkText: Bool = false
    var zaloSearchQuery: String? = nil
    var zaloCanModerate: Bool = false
    var themeChatBackground: Color? = nil
    var selfAccountID: String? = nil
}

struct ChatTableActions {
    let l10n: L10n
    let onRetryLoadOlder: () -> Void
    let onNavigateToReply: (String, Bool) -> Void
    let onReply: (Message) -> Void
    let onReact: (Message, String) -> Void
    let onPreviewImage: (String) -> Void
    let onOpenAttachment: (MessageAttachment) -> Void
    let onRetrySend: (Message) -> Void
    let onDeleteFailed: (Message) -> Void
    let onShowReactionDetails: (Message) -> Void
    let onEdit: (Message) -> Void
    let onUnsend: (Message) -> Void
    let onForward: (Message) -> Void
    let onVotePoll: (Message, PollOptionContent) -> Void
    let onUserScrolled: () -> Void
    let onVisibleTopIndexChanged: (Int) -> Void
    var onZaloSave: ((Message) -> Void)? = nil
    var onZaloPin: ((Message) -> Void)? = nil
    var onZaloModerateDelete: ((Message) -> Void)? = nil
}

// MARK: - AppKit Views

final class ChatClipView: NSClipView {
    var suppressBoundsNotifications = false
    var lockedMinY: CGFloat?

    nonisolated override var isFlipped: Bool { true }

    @objc dynamic override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var constrained = super.constrainBoundsRect(proposedBounds)
        if !suppressBoundsNotifications, let minY = lockedMinY, constrained.origin.y < minY {
            constrained.origin.y = minY
        }
        return constrained
    }

    @objc dynamic override func setBoundsOrigin(_ newOrigin: NSPoint) {
        var target = newOrigin
        if !suppressBoundsNotifications, let minY = lockedMinY, target.y < minY {
            target.y = minY
        }
        if suppressBoundsNotifications {
            let oldPosts = postsBoundsChangedNotifications
            postsBoundsChangedNotifications = false
            super.setBoundsOrigin(target)
            postsBoundsChangedNotifications = oldPosts
        } else {
            super.setBoundsOrigin(target)
        }
    }
}

final class ChatTableView: NSTableView {
    var onHoveredRowChanged: ((Int?, NSPoint?) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        if let window, OverlayOcclusionRegistry.shared.isOccluded(locationInWindow: event.locationInWindow, window: window) {
            onHoveredRowChanged?(nil, nil)
            return
        }
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        onHoveredRowChanged?(row >= 0 ? row : nil, point)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoveredRowChanged?(nil, nil)
    }
}

final class ChatHostingCellView: NSTableCellView {
    private let hostingView: NSHostingView<AnyView>

    init(identifier: NSUserInterfaceItemIdentifier) {
        hostingView = NSHostingView(rootView: AnyView(EmptyView()))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        if #available(macOS 13.0, *) {
            hostingView.sizingOptions = []
        }
        hostingView.wantsLayer = true
        hostingView.layer?.masksToBounds = false
        super.init(frame: .zero)
        self.identifier = identifier
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure<Content: View>(with view: Content) {
        hostingView.rootView = AnyView(view)
    }
}

@MainActor @Observable
final class ChatReplyHighlightModel {
    var messageID: String?
    var pulseID: Int = 0

    func trigger(_ id: String) {
        messageID = id
        pulseID &+= 1
    }
}

private struct ChatCellMotionBridge<Content: View>: View {
    let motion: ChatMotionModel
    let replyHighlight: ChatReplyHighlightModel
    let colorScheme: ColorScheme
    let liquidGlassEnabled: Bool
    let actionMenu: AppActionMenuController
    let reactionPicker: ReactionPickerController
    let content: Content

    var body: some View {
        content
            .environment(\.chatMoving, motion.isMoving)
            .environment(replyHighlight)
            .environment(\.colorScheme, colorScheme)
            .environment(\.liquidGlassEnabled, liquidGlassEnabled)
            .environment(actionMenu)
            .environment(reactionPicker)
    }
}

// MARK: - NSViewRepresentable Bridge

struct NativeMessageTableView: NSViewRepresentable {
    let store: WorkspaceStore
    let scroll: ChatScrollCoordinator
    let rows: [ChatTableRow]
    let config: ChatTableRenderConfig
    let isPanelAnimating: Bool
    let actions: ChatTableActions
    @Environment(AppActionMenuController.self) private var actionMenu
    @Environment(ReactionPickerController.self) private var reactionPicker

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, scroll: scroll, actionMenu: actionMenu, reactionPicker: reactionPicker)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let clipView = ChatClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero

        let tableView = ChatTableView()
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = 56
        tableView.style = .plain
        tableView.gridStyleMask = []
        tableView.allowsColumnSelection = false
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MessageColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.documentView = tableView

        let coordinator = context.coordinator
        coordinator.attach(scrollView: scrollView, clipView: clipView, tableView: tableView)
        coordinator.update(
            store: store,
            rows: rows,
            config: config,
            isPanelAnimating: isPanelAnimating,
            actions: actions,
            actionMenu: actionMenu,
            reactionPicker: reactionPicker
        )
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let isModalBlocked = OverlayOcclusionRegistry.shared.hasBlockingModal
        context.coordinator.update(
            store: store,
            rows: rows,
            config: config,
            isPanelAnimating: isPanelAnimating,
            actions: actions,
            actionMenu: actionMenu,
            reactionPicker: reactionPicker
        )
        if isModalBlocked, let tableView = scrollView.documentView as? ChatTableView {
            tableView.onHoveredRowChanged?(nil, nil)
        }
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let headerCellID = NSUserInterfaceItemIdentifier("HistoryHeaderCell")
        private static let fastTextCellID = NSUserInterfaceItemIdentifier("FastTextMessageCell")
        private static let messageCellID = NSUserInterfaceItemIdentifier("MessageBubbleCell")
        private static let typingCellID = NSUserInterfaceItemIdentifier("TypingIndicatorCell")

        private var store: WorkspaceStore
        private let scroll: ChatScrollCoordinator
        private var actionMenu: AppActionMenuController
        private var reactionPicker: ReactionPickerController
        private let replyHighlight = ChatReplyHighlightModel()
        private let heightCache = ChatRowHeightCache()

        private weak var scrollView: NSScrollView?
        private weak var clipView: ChatClipView?
        private weak var tableView: ChatTableView?

        private var rows: [ChatTableRow] = []
        private var config: ChatTableRenderConfig?
        private var actions: ChatTableActions?
        private var currentThreadID: String?
        private var isPanelAnimating = false
        private var pendingWidthReload = false

        private var isLiveScrolling = false
        private var lastWheelEventTime: CFTimeInterval = 0
        private var lastObservedDocumentHeight: CGFloat = 0
        private var lastTopAnchorID: String?
        private var lastTopAnchorViewportY: CGFloat = 0
        private var lastReportedTopIndex: Int = -1
        private var hoveredMessageID: String?
        private var hoverOverlayHost: NSHostingView<AnyView>?
        private var hoverOverlayController = FastTextHoverController()
        private var observers: [NSObjectProtocol] = []
        private var wheelMonitor: Any?
        private var scrollAnimationLink: CADisplayLink?
        private var scrollAnimationStart: CFTimeInterval = 0
        private var scrollAnimationDuration: CFTimeInterval = 0.30
        private var scrollAnimationFromY: CGFloat = 0
        private var scrollAnimationToY: CGFloat = 0
        private var scrollAnimationEaseInOut = true
        private var scrollAnimationCaptureAnchor = false

        init(
            store: WorkspaceStore,
            scroll: ChatScrollCoordinator,
            actionMenu: AppActionMenuController,
            reactionPicker: ReactionPickerController
        ) {
            self.store = store
            self.scroll = scroll
            self.actionMenu = actionMenu
            self.reactionPicker = reactionPicker
            super.init()
        }

        func attach(scrollView: NSScrollView, clipView: ChatClipView, tableView: ChatTableView) {
            self.scrollView = scrollView
            self.clipView = clipView
            self.tableView = tableView
            scroll.metrics.scrollView = scrollView

            tableView.dataSource = self
            tableView.delegate = self
            tableView.onHoveredRowChanged = { [weak self] rowIndex, point in
                self?.handleHoveredRowChanged(rowIndex, pointInTable: point)
            }

            clipView.postsBoundsChangedNotifications = true
            clipView.postsFrameChangedNotifications = true
            tableView.postsFrameChangedNotifications = true

            scroll.onScrollToBottom = { [weak self] animated in
                self?.scrollToBottom(animated: animated)
            }
            scroll.onScrollToMessage = { [weak self] messageID, animated in
                self?.scrollToMessage(id: messageID, animated: animated)
            }

            let nc = NotificationCenter.default
            observers.append(
                nc.addObserver(forName: .zaloScrollToMessage, object: nil, queue: .main) { [weak self] note in
                    guard let messageID = note.object as? String else { return }
                    MainActor.assumeIsolated {
                        self?.scrollToMessage(id: messageID, animated: true)
                        self?.replyHighlight.trigger(messageID)
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.stopScrollAnimation()
                        self?.isLiveScrolling = true
                        self?.actions?.onUserScrolled()
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isLiveScrolling = false
                        self?.reportTopVisibleMessageIfNeeded()
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleBoundsChanged()
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleViewportFrameChanged()
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: tableView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.handleDocumentFrameChanged()
                    }
                }
            )

            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let scrollView = self.scrollView,
                      event.window === scrollView.window,
                      abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX),
                      scrollView.contentView.bounds.contains(scrollView.contentView.convert(event.locationInWindow, from: nil))
                else { return event }
                let deltaY = event.scrollingDeltaY
                if abs(deltaY) > 0.01 {
                    self.lastWheelEventTime = CACurrentMediaTime()
                    if deltaY > 0 {
                        self.actions?.onUserScrolled()
                    }
                }
                let offset = self.currentScrollOffset()
                if deltaY > 0 {
                    let loadingOrSettling = self.store.isLoadingOlderMessages || self.scroll.shouldGateUpwardScroll
                    if let clipView = self.clipView, clipView.lockedMinY != nil {
                        return nil
                    }
                    if loadingOrSettling && offset <= 8 {
                        self.clipView?.lockedMinY = 0
                        self.scroll.isUpwardScrollLocked = true
                        return nil
                    }
                    if offset <= 2 {
                        DispatchQueue.main.async { [weak self] in
                            guard let self else { return }
                            self.scroll.handleTopEdgeWheel(offset: self.currentScrollOffset(), upward: true, store: self.store)
                        }
                    }
                } else if deltaY < 0, let clipView = self.clipView, clipView.lockedMinY != nil {
                    // Always allow downward scroll freely; unlock once user moves away from top.
                    if offset > 24 {
                        clipView.lockedMinY = nil
                        self.scroll.isUpwardScrollLocked = false
                    }
                }
                return event
            }
        }

        private func handleHoveredRowChanged(_ rowIndex: Int?, pointInTable: NSPoint?) {
            guard let tableView else { return }
            if isLiveScrolling || scroll.moving {
                return
            }
            let hoveredRow: (id: String, msg: Message, rowIndex: Int)?
            if let rowIndex, rowIndex >= 0, rowIndex < rows.count,
               case .message(let id, let msg, _, _, _) = rows[rowIndex] {
                hoveredRow = (id, msg, rowIndex)
            } else {
                hoveredRow = nil
            }

            if let activeReactionID = reactionPicker.presentation?.ownerMessageID,
               hoveredRow?.id != activeReactionID {
                hoverOverlayController.setHoveringBubble(false)
                return
            }

            if let activeID = hoverOverlayController.activeMessageID,
               (hoverOverlayController.isInteractiveOpen || actionMenu.presentation?.ownerMessageID == activeID),
               hoveredRow?.id != activeID {
                hoverOverlayController.setHoveringBubble(false)
                return
            }

            let newID = hoveredRow?.id
            let oldID = hoveredMessageID
            if newID == oldID {
                if let hovered = hoveredRow,
                   let pointInTable,
                   FastTextMessageCellView.canRender(hovered.msg),
                   let cell = tableView.view(atColumn: 0, row: hovered.rowIndex, makeIfNecessary: false) as? FastTextMessageCellView {
                    let bubbleInTable = cell.convert(cell.bubbleFrameInCell, to: tableView)
                    hoverOverlayController.setHoveringBubble(bubbleInTable.contains(pointInTable))
                } else {
                    hoverOverlayController.setHoveringBubble(false)
                }
                return
            }
            if let oldID, actionMenu.presentation?.ownerMessageID == oldID {
                hoverOverlayController.setHoveringBubble(false)
                return
            }
            if let oldID, let oldIdx = rows.firstIndex(where: { $0.stableID == oldID }),
               let oldRowView = tableView.rowView(atRow: oldIdx, makeIfNecessary: false) {
                oldRowView.layer?.zPosition = 0
                (tableView.view(atColumn: 0, row: oldIdx, makeIfNecessary: false) as? FastTextMessageCellView)?.setZaloHovered(false)
            }
            hoveredMessageID = newID

            guard let hovered = hoveredRow,
                  let config,
                  let actions else {
                hideFastHoverOverlay()
                return
            }
            if let newRowView = tableView.rowView(atRow: hovered.rowIndex, makeIfNecessary: false) {
                newRowView.wantsLayer = true
                newRowView.layer?.masksToBounds = false
                newRowView.layer?.zPosition = 1000
            }
            if let cell = tableView.view(atColumn: 0, row: hovered.rowIndex, makeIfNecessary: false) as? FastTextMessageCellView {
                cell.setZaloHovered(true)
            }
            guard FastTextMessageCellView.canRender(hovered.msg),
                  !hovered.msg.isOptimistic,
                  !hovered.msg.id.hasPrefix("failed_"),
                  let cell = tableView.view(atColumn: 0, row: hovered.rowIndex, makeIfNecessary: false) as? FastTextMessageCellView else {
                hideFastHoverOverlay()
                return
            }

            showFastHoverOverlay(for: hovered.msg, cell: cell, config: config, actions: actions, in: tableView)
            if let pointInTable {
                let bubbleInTable = cell.convert(cell.bubbleFrameInCell, to: tableView)
                hoverOverlayController.setHoveringBubble(bubbleInTable.contains(pointInTable))
            } else {
                hoverOverlayController.setHoveringBubble(false)
            }
        }

        private func showFastHoverOverlay(
            for message: Message,
            cell: FastTextMessageCellView,
            config: ChatTableRenderConfig,
            actions: ChatTableActions,
            in tableView: NSTableView
        ) {
            let bubbleInTable = cell.convert(cell.bubbleFrameInCell, to: tableView)
            guard bubbleInTable.width > 0, bubbleInTable.height > 0 else {
                hideFastHoverOverlay()
                return
            }
            let host: NSHostingView<AnyView>
            if let existing = hoverOverlayHost {
                host = existing
                host.layer?.zPosition = 2000
                if host.superview !== tableView {
                    tableView.addSubview(host, positioned: .above, relativeTo: nil)
                }
            } else {
                let created = NSHostingView(rootView: AnyView(EmptyView()))
                created.wantsLayer = true
                created.layer?.backgroundColor = NSColor.clear.cgColor
                created.layer?.masksToBounds = false
                created.layer?.zPosition = 2000
                tableView.addSubview(created, positioned: .above, relativeTo: nil)
                hoverOverlayHost = created
                host = created
            }

            let overlayWidth: CGFloat = 320
            let overlayHeight: CGFloat = max(120, bubbleInTable.height + 80)
            let x: CGFloat = message.isOutgoing
                ? (bubbleInTable.minX - overlayWidth - 8)
                : (bubbleInTable.maxX + 8)
            let y: CGFloat = bubbleInTable.midY - overlayHeight + 22

            host.frame = CGRect(x: x, y: y, width: overlayWidth, height: overlayHeight)
            hoverOverlayController.activate(messageID: message.id)
            host.rootView = AnyView(
                FastTextHoverOverlay(
                    message: message,
                    config: config,
                    actions: actions,
                    actionMenu: actionMenu,
                    reactionPicker: reactionPicker,
                    controller: hoverOverlayController,
                    containerWidth: tableView.bounds.width,
                    overlayOriginX: x,
                    onHoveringOverlay: { [weak self] hovering in
                        if !hovering && self?.hoveredMessageID == nil {
                            self?.hideFastHoverOverlay()
                        }
                    }
                )
            )
            host.isHidden = false
        }

        private func hideFastHoverOverlay() {
            hoverOverlayController.deactivate()
            hoverOverlayHost?.isHidden = true
        }

        func detach() {
            stopScrollAnimation()
            tableView?.onHoveredRowChanged = nil
            hoverOverlayHost?.removeFromSuperview()
            hoverOverlayHost = nil
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            if let monitor = wheelMonitor {
                NSEvent.removeMonitor(monitor)
                wheelMonitor = nil
            }
            scroll.onScrollToBottom = nil
            scroll.onScrollToMessage = nil
            if scroll.metrics.scrollView === scrollView {
                scroll.metrics.scrollView = nil
            }
        }

        // MARK: - Incremental Diff & Update

        func update(
            store: WorkspaceStore,
            rows newRows: [ChatTableRow],
            config newConfig: ChatTableRenderConfig,
            isPanelAnimating: Bool,
            actions: ChatTableActions,
            actionMenu: AppActionMenuController,
            reactionPicker: ReactionPickerController
        ) {
            self.store = store
            self.actions = actions
            self.actionMenu = actionMenu
            self.reactionPicker = reactionPicker
            let wasPanelAnimating = self.isPanelAnimating
            self.isPanelAnimating = isPanelAnimating

            let oldConfig = self.config
            let oldRows = self.rows
            self.config = newConfig

            guard let tableView, let clipView, let scrollView else {
                self.rows = newRows
                self.currentThreadID = newConfig.threadID
                return
            }

            let threadChanged = currentThreadID != newConfig.threadID
            let styleChanged = oldConfig != nil && (
                oldConfig?.maxBubbleWidth != newConfig.maxBubbleWidth ||
                oldConfig?.fontSize != newConfig.fontSize ||
                oldConfig?.fontID != newConfig.fontID ||
                oldConfig?.cornerRadius != newConfig.cornerRadius ||
                oldConfig?.isCompact != newConfig.isCompact ||
                oldConfig?.accentColor != newConfig.accentColor ||
                oldConfig?.themeChatBackground != newConfig.themeChatBackground ||
                oldConfig?.themeGradient != newConfig.themeGradient ||
                oldConfig?.themeIncoming != newConfig.themeIncoming ||
                oldConfig?.themeOutgoingText != newConfig.themeOutgoingText ||
                oldConfig?.themeIncomingText != newConfig.themeIncomingText ||
                oldConfig?.colorScheme != newConfig.colorScheme ||
                oldConfig?.liquidGlassEnabled != newConfig.liquidGlassEnabled ||
                oldConfig?.isGroup != newConfig.isGroup ||
                oldConfig?.isVietnamese != newConfig.isVietnamese ||
                oldConfig?.zaloSearchQuery != newConfig.zaloSearchQuery ||
                oldConfig?.zaloCanModerate != newConfig.zaloCanModerate
            )

            let onlyWidthChanged = oldConfig != nil &&
                oldConfig?.maxBubbleWidth != newConfig.maxBubbleWidth &&
                oldConfig?.fontSize == newConfig.fontSize &&
                oldConfig?.fontID == newConfig.fontID &&
                oldConfig?.cornerRadius == newConfig.cornerRadius &&
                oldConfig?.isCompact == newConfig.isCompact &&
                oldConfig?.accentColor == newConfig.accentColor &&
                oldConfig?.themeChatBackground == newConfig.themeChatBackground &&
                oldConfig?.themeGradient == newConfig.themeGradient &&
                oldConfig?.themeIncoming == newConfig.themeIncoming &&
                oldConfig?.themeOutgoingText == newConfig.themeOutgoingText &&
                oldConfig?.themeIncomingText == newConfig.themeIncomingText &&
                oldConfig?.colorScheme == newConfig.colorScheme &&
                oldConfig?.liquidGlassEnabled == newConfig.liquidGlassEnabled &&
                oldConfig?.isGroup == newConfig.isGroup &&
                oldConfig?.isVietnamese == newConfig.isVietnamese &&
                oldConfig?.zaloSearchQuery == newConfig.zaloSearchQuery &&
                oldConfig?.zaloCanModerate == newConfig.zaloCanModerate

            if threadChanged || oldRows.isEmpty || newRows.isEmpty {
                stopScrollAnimation()
                pendingWidthReload = false
                self.currentThreadID = newConfig.threadID
                self.rows = newRows
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                tableView.reloadData()
                tableView.layoutSubtreeIfNeeded()
                if !newRows.isEmpty {
                    scrollToBottomImmediate(scrollView: scrollView, clipView: clipView, tableView: tableView)
                }
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
                lastObservedDocumentHeight = tableView.bounds.height
                syncMetrics(userInitiated: false)
                captureTopVisibleAnchor()
                if !newRows.isEmpty && scroll.phase == .openingThread {
                    scroll.phase = .followingLatest
                }
                return
            }

            if styleChanged && isPanelAnimating && onlyWidthChanged {
                pendingWidthReload = true
            } else if styleChanged || (pendingWidthReload && !isPanelAnimating) {
                pendingWidthReload = false
                let anchor = scroll.following ? nil : captureVisibleAnchor()
                self.rows = newRows
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                tableView.reloadData()
                tableView.layoutSubtreeIfNeeded()
                if scroll.following && !isPanelAnimating {
                    scrollToBottomImmediate(scrollView: scrollView, clipView: clipView, tableView: tableView)
                } else if let anchor {
                    restoreAnchor(anchor, in: newRows, scrollView: scrollView, clipView: clipView, tableView: tableView)
                }
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
                lastObservedDocumentHeight = tableView.bounds.height
                syncMetrics(userInitiated: false)
                captureTopVisibleAnchor()
                return
            }

            if oldRows == newRows {
                if wasPanelAnimating && !isPanelAnimating && scroll.following {
                    scrollToBottom(animated: false)
                }
                return
            }

            // Fast-path 1: Detect prepend of older messages (with optional header/boundary/tail updates).
            if let prepend = detectPrepend(oldRows: oldRows, newRows: newRows) {
                let anchor = captureVisibleAnchor()
                self.rows = newRows
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                tableView.beginUpdates()
                if prepend.insertedCount > 0 {
                    tableView.insertRows(
                        at: IndexSet(prepend.insertIndex..<(prepend.insertIndex + prepend.insertedCount)),
                        withAnimation: []
                    )
                }
                if prepend.appendedCount > 0 {
                    let start = newRows.count - prepend.appendedCount
                    tableView.insertRows(at: IndexSet(start..<newRows.count), withAnimation: [])
                }
                tableView.endUpdates()

                if !prepend.reloadedIndices.isEmpty {
                    tableView.noteHeightOfRows(withIndexesChanged: prepend.reloadedIndices)
                    tableView.reloadData(forRowIndexes: prepend.reloadedIndices, columnIndexes: IndexSet(integer: 0))
                }
                tableView.layoutSubtreeIfNeeded()
                if let anchor {
                    restoreAnchor(anchor, in: newRows, scrollView: scrollView, clipView: clipView, tableView: tableView)
                }
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
                lastObservedDocumentHeight = tableView.bounds.height
                scroll.finishPrependSettlement()
                updateUpwardLockState()
                syncMetrics(userInitiated: false)
                captureTopVisibleAnchor()
                return
            }

            // Fast-path 2: Detect append / in-place updates (same stable ID prefix).
            if let appendOrUpdate = detectAppendOrInPlaceUpdate(oldRows: oldRows, newRows: newRows) {
                let wasAtTopBeforeLoading: Bool
                if case .historyHeader(let oldHeader) = oldRows.first,
                   case .historyHeader(let newHeader) = newRows.first,
                   oldHeader != .loading, newHeader == .loading,
                   currentScrollOffset() <= 40 {
                    wasAtTopBeforeLoading = true
                } else {
                    wasAtTopBeforeLoading = false
                }
                let anchor = (scroll.following || wasAtTopBeforeLoading) ? nil : captureVisibleAnchor()
                self.rows = newRows
                var highlightPulseRows: [(row: Int, id: String, isOutgoing: Bool)] = []
                var hardReloadIndices = IndexSet()
                for i in appendOrUpdate.reloadedIndices {
                    if Self.isHighlightOnlyChange(oldRows[i], newRows[i]),
                       case .message(let id, let msg, _, _, let isHighlighted) = newRows[i] {
                        if isHighlighted {
                            highlightPulseRows.append((row: i, id: id, isOutgoing: msg.isOutgoing))
                        }
                    } else {
                        hardReloadIndices.insert(i)
                    }
                }
                let hasStructuralChanges = !appendOrUpdate.removedIndices.isEmpty || !appendOrUpdate.insertedIndices.isEmpty
                if hasStructuralChanges || !hardReloadIndices.isEmpty {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    clipView.suppressBoundsNotifications = true
                    if hasStructuralChanges {
                        tableView.beginUpdates()
                        if !appendOrUpdate.removedIndices.isEmpty {
                            tableView.removeRows(at: appendOrUpdate.removedIndices, withAnimation: [])
                        }
                        if !appendOrUpdate.insertedIndices.isEmpty {
                            tableView.insertRows(at: appendOrUpdate.insertedIndices, withAnimation: [])
                        }
                        tableView.endUpdates()
                    }
                    if !hardReloadIndices.isEmpty {
                        tableView.noteHeightOfRows(withIndexesChanged: hardReloadIndices)
                        tableView.reloadData(forRowIndexes: hardReloadIndices, columnIndexes: IndexSet(integer: 0))
                    }
                    tableView.layoutSubtreeIfNeeded()
                    if wasAtTopBeforeLoading {
                        clipView.scroll(to: NSPoint(x: 0, y: 0))
                        scrollView.reflectScrolledClipView(clipView)
                    } else if scroll.following && !isPanelAnimating {
                        scrollToBottomImmediate(scrollView: scrollView, clipView: clipView, tableView: tableView)
                    } else if let anchor {
                        restoreAnchor(anchor, in: newRows, scrollView: scrollView, clipView: clipView, tableView: tableView)
                    }
                    clipView.suppressBoundsNotifications = false
                    CATransaction.commit()
                    lastObservedDocumentHeight = tableView.bounds.height
                    updateUpwardLockState()
                    syncMetrics(userInitiated: false)
                    captureTopVisibleAnchor()
                }
                for target in highlightPulseRows {
                    if let cell = tableView.view(atColumn: 0, row: target.row, makeIfNecessary: false) as? FastTextMessageCellView {
                        cell.playReplyHighlightPulse(isOutgoing: target.isOutgoing, accentColor: NSColor(newConfig.accentColor))
                    } else {
                        replyHighlight.trigger(target.id)
                    }
                }
                return
            }

            // Fallback: Structural change (e.g. unsent message removed from middle).
            let anchor = scroll.following ? nil : captureVisibleAnchor()
            self.rows = newRows
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clipView.suppressBoundsNotifications = true
            tableView.reloadData()
            tableView.layoutSubtreeIfNeeded()
            if scroll.following && !isPanelAnimating {
                scrollToBottomImmediate(scrollView: scrollView, clipView: clipView, tableView: tableView)
            } else if let anchor {
                restoreAnchor(anchor, in: newRows, scrollView: scrollView, clipView: clipView, tableView: tableView)
            }
            clipView.suppressBoundsNotifications = false
            CATransaction.commit()
            lastObservedDocumentHeight = tableView.bounds.height
            syncMetrics(userInitiated: false)
            captureTopVisibleAnchor()
        }

        // MARK: - Diff Helpers

        private struct PrependPlan {
            let insertIndex: Int
            let insertedCount: Int
            let appendedCount: Int
            let reloadedIndices: IndexSet
        }

        private func detectPrepend(oldRows: [ChatTableRow], newRows: [ChatTableRow]) -> PrependPlan? {
            guard oldRows.count >= 2, newRows.count > oldRows.count,
                  case .historyHeader = oldRows[0],
                  case .historyHeader = newRows[0] else { return nil }
            let oldFirstMsgID = oldRows[1].stableID
            guard let shiftIndex = newRows.firstIndex(where: { $0.stableID == oldFirstMsgID }),
                  shiftIndex > 1 else { return nil }
            let insertedCount = shiftIndex - 1
            let oldTailCount = oldRows.count - 1
            guard shiftIndex + oldTailCount <= newRows.count else { return nil }
            // Verify all old rows appear in identical order after the prepended slice.
            for i in 1..<oldRows.count {
                if newRows[shiftIndex + i - 1].stableID != oldRows[i].stableID {
                    return nil
                }
            }
            let appendedCount = newRows.count - (shiftIndex + oldTailCount)
            var reloaded = IndexSet()
            if newRows[0] != oldRows[0] {
                reloaded.insert(0)
            }
            for i in 1..<oldRows.count {
                let newIndex = shiftIndex + i - 1
                if newRows[newIndex] != oldRows[i] {
                    reloaded.insert(newIndex)
                }
            }
            return PrependPlan(
                insertIndex: 1,
                insertedCount: insertedCount,
                appendedCount: appendedCount,
                reloadedIndices: reloaded
            )
        }

        private struct AppendOrUpdatePlan {
            let removedIndices: IndexSet
            let insertedIndices: IndexSet
            let reloadedIndices: IndexSet
        }

        private static func isHighlightOnlyChange(_ old: ChatTableRow, _ new: ChatTableRow) -> Bool {
            guard case .message(let oid, let omsg, let ogrp, let ofirst, let ohl) = old,
                  case .message(let nid, let nmsg, let ngrp, let nfirst, let nhl) = new else {
                return false
            }
            return oid == nid && omsg == nmsg && ogrp == ngrp && ofirst == nfirst && ohl != nhl
        }

        private func detectAppendOrInPlaceUpdate(oldRows: [ChatTableRow], newRows: [ChatTableRow]) -> AppendOrUpdatePlan? {
            let common = min(oldRows.count, newRows.count)
            guard common > 0 else { return nil }
            // Check if all IDs up to common (excluding optional trailing typing indicator) match.
            var matchEnd = 0
            while matchEnd < common && oldRows[matchEnd].stableID == newRows[matchEnd].stableID {
                matchEnd += 1
            }
            // Allow mismatch only at the very tail (e.g. typing indicator inserted/removed or new messages appended).
            let maxTailDiff = 4
            guard oldRows.count - matchEnd <= maxTailDiff else { return nil }

            var removed = IndexSet()
            if matchEnd < oldRows.count {
                removed.insert(integersIn: matchEnd..<oldRows.count)
            }
            var inserted = IndexSet()
            if matchEnd < newRows.count {
                inserted.insert(integersIn: matchEnd..<newRows.count)
            }
            var reloaded = IndexSet()
            for i in 0..<matchEnd where oldRows[i] != newRows[i] {
                reloaded.insert(i)
            }
            return AppendOrUpdatePlan(removedIndices: removed, insertedIndices: inserted, reloadedIndices: reloaded)
        }

        // MARK: - Anchoring & Scrolling

        private struct VisibleAnchor {
            let id: String
            let viewportY: CGFloat
        }

        private func captureVisibleAnchor() -> VisibleAnchor? {
            guard let tableView, let clipView else { return nil }
            let visible = tableView.rows(in: clipView.bounds)
            guard visible.length > 0 else { return nil }
            for row in visible.location..<(visible.location + visible.length) where row < rows.count {
                if case .message(let id, _, _, _, _) = rows[row] {
                    let rowRect = tableView.rect(ofRow: row)
                    return VisibleAnchor(id: id, viewportY: rowRect.minY - clipView.bounds.minY)
                }
            }
            return nil
        }

        private func restoreAnchor(
            _ anchor: VisibleAnchor,
            in targetRows: [ChatTableRow],
            scrollView: NSScrollView,
            clipView: ChatClipView,
            tableView: ChatTableView
        ) {
            guard let newIndex = targetRows.firstIndex(where: { $0.stableID == anchor.id }) else { return }
            let newRect = tableView.rect(ofRow: newIndex)
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            let targetY = min(max(0, newRect.minY - anchor.viewportY), maxY)
            clipView.scroll(to: NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
        }

        private func captureTopVisibleAnchor() {
            if let anchor = captureVisibleAnchor() {
                lastTopAnchorID = anchor.id
                lastTopAnchorViewportY = anchor.viewportY
            } else {
                lastTopAnchorID = nil
            }
        }

        private func scrollToBottomImmediate(scrollView: NSScrollView, clipView: ChatClipView, tableView: ChatTableView) {
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            clipView.scroll(to: NSPoint(x: 0, y: maxY))
            scrollView.reflectScrolledClipView(clipView)
        }

        private func stopScrollAnimation() {
            scrollAnimationLink?.invalidate()
            scrollAnimationLink = nil
        }

        private func startScrollAnimation(
            to targetY: CGFloat,
            duration: CFTimeInterval,
            easeInOut: Bool,
            captureAnchor: Bool
        ) {
            guard let scrollView, let clipView, let tableView else { return }
            stopScrollAnimation()
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            let clampedTarget = min(max(0, targetY), maxY)
            let startY = clipView.bounds.minY
            guard abs(clampedTarget - startY) > 0.5, duration > 0 else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                clipView.scroll(to: NSPoint(x: 0, y: clampedTarget))
                scrollView.reflectScrolledClipView(clipView)
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
                syncMetrics(userInitiated: false)
                if captureAnchor {
                    captureTopVisibleAnchor()
                }
                return
            }
            scrollAnimationStart = CACurrentMediaTime()
            scrollAnimationDuration = duration
            scrollAnimationFromY = startY
            scrollAnimationToY = clampedTarget
            scrollAnimationEaseInOut = easeInOut
            scrollAnimationCaptureAnchor = captureAnchor
            let link = scrollView.displayLink(target: self, selector: #selector(handleScrollAnimationFrame))
            scrollAnimationLink = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func handleScrollAnimationFrame() {
            guard let scrollView, let clipView, let tableView else {
                stopScrollAnimation()
                return
            }
            let elapsed = CACurrentMediaTime() - scrollAnimationStart
            let rawT = min(1.0, max(0.0, elapsed / scrollAnimationDuration))
            let easedT: CGFloat
            if scrollAnimationEaseInOut {
                // Smooth cubic ease-in-out
                easedT = rawT < 0.5
                    ? CGFloat(4.0 * rawT * rawT * rawT)
                    : CGFloat(1.0 - pow(-2.0 * rawT + 2.0, 3.0) / 2.0)
            } else {
                // Smooth cubic ease-out
                easedT = CGFloat(1.0 - pow(1.0 - rawT, 3.0))
            }
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            let currentY = min(max(0, scrollAnimationFromY + (scrollAnimationToY - scrollAnimationFromY) * easedT), maxY)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clipView.suppressBoundsNotifications = true
            clipView.scroll(to: NSPoint(x: 0, y: currentY))
            scrollView.reflectScrolledClipView(clipView)
            clipView.suppressBoundsNotifications = false
            CATransaction.commit()
            if rawT >= 1.0 {
                let shouldCaptureAnchor = scrollAnimationCaptureAnchor
                stopScrollAnimation()
                syncMetrics(userInitiated: false)
                if shouldCaptureAnchor {
                    captureTopVisibleAnchor()
                }
            }
        }

        func scrollToBottom(animated: Bool) {
            guard let scrollView, let clipView, let tableView else { return }
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                startScrollAnimation(to: maxY, duration: 0.22, easeInOut: false, captureAnchor: false)
            } else {
                stopScrollAnimation()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                scrollToBottomImmediate(scrollView: scrollView, clipView: clipView, tableView: tableView)
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
                syncMetrics(userInitiated: false)
            }
        }

        func scrollToMessage(id: String, animated: Bool) {
            guard let scrollView, let clipView, let tableView,
                  let rowIndex = rows.firstIndex(where: { $0.stableID == id }) else { return }
            tableView.layoutSubtreeIfNeeded()
            let rowRect = tableView.rect(ofRow: rowIndex)
            let centeredY = rowRect.midY - clipView.bounds.height * 0.5
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            let targetY = min(max(0, centeredY), maxY)
            if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                startScrollAnimation(to: targetY, duration: 0.30, easeInOut: true, captureAnchor: true)
            } else {
                stopScrollAnimation()
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                clipView.scroll(to: NSPoint(x: 0, y: targetY))
                scrollView.reflectScrolledClipView(clipView)
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
                syncMetrics(userInitiated: false)
                captureTopVisibleAnchor()
            }
        }

        // MARK: - Scroll & Frame Notifications

        private func currentScrollOffset() -> CGFloat {
            guard let clipView, let tableView else { return 0 }
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            return min(max(0, clipView.bounds.minY), maxY)
        }

        private func syncMetrics(userInitiated: Bool) {
            guard let clipView, let tableView else { return }
            let contentHeight = tableView.bounds.height
            let visibleHeight = clipView.bounds.height
            let offset = currentScrollOffset()
            scroll.metrics.update(
                contentHeight: contentHeight,
                visibleHeight: visibleHeight,
                scrollOffset: offset,
                userScrolled: userInitiated
            )
            let maxOffset = max(0, contentHeight - visibleHeight)
            scroll.handleScroll(
                offset: offset,
                maximum: maxOffset,
                visibleHeight: visibleHeight,
                userInitiated: userInitiated,
                store: store
            )
        }

        private func updateUpwardLockState() {
            guard let clipView else { return }
            let loadingOrSettling = store.isLoadingOlderMessages || scroll.shouldGateUpwardScroll
            let offset = currentScrollOffset()
            if loadingOrSettling && offset <= 8 {
                clipView.lockedMinY = 0
                if !scroll.isUpwardScrollLocked {
                    scroll.isUpwardScrollLocked = true
                }
            } else if !loadingOrSettling || offset > 24 {
                clipView.lockedMinY = nil
                if scroll.isUpwardScrollLocked {
                    scroll.isUpwardScrollLocked = false
                }
            }
        }

        private func handleBoundsChanged() {
            guard let clipView, !clipView.suppressBoundsNotifications else { return }
            let isProgrammaticAnimation = scrollAnimationLink != nil || scroll.phase == .jumpingToLatest
            let recentWheel = (CACurrentMediaTime() - lastWheelEventTime) < 0.25
            let maxOffset = max(0, (tableView?.bounds.height ?? 0) - clipView.bounds.height)
            let displacedFromBottomWhileFollowing = !isProgrammaticAnimation
                && scroll.phase == .followingLatest
                && (maxOffset - currentScrollOffset()) > 110
            let userInitiated = isLiveScrolling
                || scroll.metrics.isDragging
                || (recentWheel && !isProgrammaticAnimation)
                || displacedFromBottomWhileFollowing
            if userInitiated {
                hideFastHoverOverlay()
                reactionPicker.dismiss()
            }
            updateUpwardLockState()
            syncMetrics(userInitiated: userInitiated)
            captureTopVisibleAnchor()
            if !isLiveScrolling {
                reportTopVisibleMessageIfNeeded()
            }
        }

        private func handleViewportFrameChanged() {
            guard let scrollView, let clipView, let tableView else { return }
            if scroll.following && !isPanelAnimating && !rows.isEmpty {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                scrollToBottomImmediate(scrollView: scrollView, clipView: clipView, tableView: tableView)
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
            }
            syncMetrics(userInitiated: false)
        }

        private func handleDocumentFrameChanged() {
            guard let scrollView, let clipView, let tableView else { return }
            let newHeight = tableView.bounds.height
            let delta = newHeight - lastObservedDocumentHeight
            lastObservedDocumentHeight = newHeight
            guard abs(delta) > 0.5 else { return }

            // Because `usesAutomaticRowHeights == false` with precomputed exact heights,
            // documentHeight never drifts while scrolling history — only pin bottom when following latest.
            if scroll.following && !isPanelAnimating && !rows.isEmpty {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                scrollToBottomImmediate(scrollView: scrollView, clipView: clipView, tableView: tableView)
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
            }
            syncMetrics(userInitiated: false)
        }

        private func reportTopVisibleMessageIfNeeded() {
            guard let tableView, let clipView, !scroll.following else { return }
            let visible = tableView.rows(in: clipView.bounds)
            guard visible.length > 0 else { return }
            let messageIndex = max(0, visible.location - 1)
            if messageIndex != lastReportedTopIndex {
                lastReportedTopIndex = messageIndex
                actions?.onVisibleTopIndexChanged(messageIndex)
            }
        }

        // MARK: - NSTableViewDataSource & NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0, row < rows.count, let config else { return 56 }
            return heightCache.height(for: rows[row], config: config)
        }

        private static let rowViewID = NSUserInterfaceItemIdentifier("ChatRowView")

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            if let reused = tableView.makeView(withIdentifier: Self.rowViewID, owner: self) as? NSTableRowView {
                reused.layer?.zPosition = 0
                return reused
            }
            let rv = NSTableRowView()
            rv.identifier = Self.rowViewID
            rv.wantsLayer = true
            rv.layer?.masksToBounds = false
            return rv
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < rows.count, let config, let actions else { return nil }
            switch rows[row] {
            case .historyHeader(let state):
                let cell = (tableView.makeView(withIdentifier: Self.headerCellID, owner: self) as? ChatHostingCellView)
                    ?? ChatHostingCellView(identifier: Self.headerCellID)
                cell.configure(with: historyHeaderView(state: state, config: config, actions: actions))
                return cell

            case .message(_, let msg, let item, let isFirstMessage, let isHighlighted):
                if FastTextMessageCellView.canRender(msg) {
                    let cell = (tableView.makeView(withIdentifier: Self.fastTextCellID, owner: self) as? FastTextMessageCellView)
                        ?? FastTextMessageCellView(identifier: Self.fastTextCellID)
                    cell.configure(
                        message: msg,
                        grouping: item,
                        isFirstMessage: isFirstMessage,
                        isHighlighted: isHighlighted,
                        config: config,
                        actions: actions
                    )
                    return cell
                }
                let cell = (tableView.makeView(withIdentifier: Self.messageCellID, owner: self) as? ChatHostingCellView)
                    ?? ChatHostingCellView(identifier: Self.messageCellID)
                let bubble = MessageBubbleView(
                    message: msg,
                    groupPosition: item.position,
                    isThreadFinal: item.isThreadFinal,
                    isZaloReactionStyle: config.isZaloReactionStyle,
                    hideMatchingLinkText: config.hideMatchingLinkText,
                    showSenderLabel: config.isGroup && !item.samePrev,
                    topSpacing: isFirstMessage ? 0 : (item.samePrev ? 2 : 10),
                    maxBubbleWidth: config.maxBubbleWidth,
                    incomingAvatarURL: config.headerAvatarURL,
                    incomingTitle: config.headerTitle,
                    accentColor: config.accentColor,
                    themeGradient: config.themeGradient,
                    themeIncoming: config.themeIncoming,
                    themeChatBackground: config.themeChatBackground,
                    themeOutgoingText: config.themeOutgoingText,
                    themeIncomingText: config.themeIncomingText,
                    fontSize: config.fontSize,
                    fontID: config.fontID,
                    cornerRadius: config.cornerRadius,
                    isCompact: config.isCompact,
                    l10n: actions.l10n,
                    capabilities: config.capabilities,
                    isReplyHighlighted: isHighlighted,
                    zaloSearchQuery: config.zaloSearchQuery,
                    selfAccountID: config.selfAccountID,
                    containerWidth: tableView.bounds.width,
                    onNavigateToReply: { id, unavailable in actions.onNavigateToReply(id, unavailable) },
                    onReply: { actions.onReply(msg) },
                    onReact: { emoji in actions.onReact(msg, emoji) },
                    onPreviewImage: { url in actions.onPreviewImage(url) },
                    onOpenAttachment: { attachment in actions.onOpenAttachment(attachment) },
                    onRetry: msg.id.hasPrefix("failed_") ? { actions.onRetrySend(msg) } : nil,
                    onDelete: (msg.id.hasPrefix("failed_") || msg.id.hasPrefix("uncertain_")) ? { actions.onDeleteFailed(msg) } : nil,
                    onShowReactionDetails: { actions.onShowReactionDetails(msg) },
                    onEdit: (config.capabilities.contains(.editing) && msg.isOutgoing && !msg.text.isEmpty) ? { actions.onEdit(msg) } : nil,
                    onUnsend: (config.capabilities.contains(.unsending) && msg.isOutgoing) ? { actions.onUnsend(msg) } : nil,
                    onForward: (config.capabilities.contains(.forwarding) && msg.canForward) ? { actions.onForward(msg) } : nil,
                    onVotePoll: (config.capabilities.contains(.polls) && msg.poll != nil) ? { option in actions.onVotePoll(msg, option) } : nil,
                    onZaloSave: actions.onZaloSave.map { save in { save(msg) } },
                    onZaloPin: actions.onZaloPin.map { pin in { pin(msg) } },
                    onZaloModerateDelete: config.zaloCanModerate && !msg.isOutgoing
                        ? actions.onZaloModerateDelete.map { delete in { delete(msg) } } : nil
                )
                .padding(.horizontal, 16)
                cell.configure(with: ChatCellMotionBridge(
                    motion: scroll.motion,
                    replyHighlight: replyHighlight,
                    colorScheme: config.colorScheme,
                    liquidGlassEnabled: config.liquidGlassEnabled,
                    actionMenu: actionMenu,
                    reactionPicker: reactionPicker,
                    content: bubble
                ).coordinateSpace(name: "chat_container"))
                return cell

            case .typingIndicator:
                let cell = (tableView.makeView(withIdentifier: Self.typingCellID, owner: self) as? ChatHostingCellView)
                    ?? ChatHostingCellView(identifier: Self.typingCellID)
                let indicator = TypingIndicatorBubble(
                    avatarURL: config.headerAvatarURL,
                    title: config.headerTitle,
                    accent: config.accentColor
                )
                .padding(.horizontal, 16)
                cell.configure(with: ChatCellMotionBridge(
                    motion: scroll.motion,
                    replyHighlight: replyHighlight,
                    colorScheme: config.colorScheme,
                    liquidGlassEnabled: config.liquidGlassEnabled,
                    actionMenu: actionMenu,
                    reactionPicker: reactionPicker,
                    content: indicator
                ))
                return cell

            case .bottomSpacer:
                let cell = (tableView.makeView(withIdentifier: Self.headerCellID, owner: self) as? ChatHostingCellView)
                    ?? ChatHostingCellView(identifier: Self.headerCellID)
                cell.configure(with: Color.clear.frame(height: 14).accessibilityHidden(true))
                return cell
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        @ViewBuilder
        private func historyHeaderView(
            state: ChatHistoryHeaderState,
            config: ChatTableRenderConfig,
            actions: ChatTableActions
        ) -> some View {
            Group {
                switch state {
                case .loading:
                    OlderMessagesSkeletonView(accent: config.accentColor)
                case .retry:
                    Button(actions.l10n.retryLoadOlder) { actions.onRetryLoadOlder() }
                        .buttonStyle(.plain)
                        .font(.googleSans(size: 12))
                        .foregroundStyle(.secondary)
                case .offline:
                    Text(actions.l10n.cachedHistoryOffline)
                        .font(.googleSans(size: 11))
                        .foregroundStyle(.tertiary)
                case .noOlder:
                    Text(actions.l10n.noOlderMessages)
                        .font(.googleSans(size: 12))
                        .foregroundStyle(.tertiary)
                case .beginning:
                    Text(actions.l10n.beginningOfHistory)
                        .font(.googleSans(size: 11))
                        .foregroundStyle(.tertiary)
                case .spacer:
                    Color.clear
                        .accessibilityHidden(true)
                }
            }
            .frame(height: state == .loading ? OlderMessagesSkeletonView.height : 36)
            .frame(maxWidth: .infinity)
            .environment(\.colorScheme, config.colorScheme)
        }
    }
}
