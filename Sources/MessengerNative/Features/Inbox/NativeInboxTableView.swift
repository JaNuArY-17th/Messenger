import AppKit
import SwiftUI

// MARK: - AppKit TableView with Single Hover Tracker

final class InboxTableView: NSTableView {
    var onHoveredRowChanged: ((Int?) -> Void)?
    private var hoverTrackingArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { false }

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
            onHoveredRowChanged?(nil)
            super.mouseMoved(with: event)
            return
        }
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        onHoveredRowChanged?(row >= 0 ? row : nil)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHoveredRowChanged?(nil)
    }
}

// MARK: - NSViewRepresentable Bridge

struct NativeInboxTableView: NSViewRepresentable {
    let rows: [InboxTableRow]
    let config: InboxTableRenderConfig
    let scrollMetrics: ScrollMetricsModel
    let restoredOffset: CGFloat?
    let actions: InboxTableActions

    func makeCoordinator() -> Coordinator {
        Coordinator(scrollMetrics: scrollMetrics)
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
        scrollView.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 8, right: 0)

        let tableView = InboxTableView()
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.usesAutomaticRowHeights = false
        tableView.rowHeight = config.isCompact ? 54 : 64
        tableView.style = .plain
        tableView.gridStyleMask = []
        tableView.allowsColumnSelection = false
        tableView.allowsMultipleSelection = false
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("InboxColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        scrollView.documentView = tableView

        context.coordinator.attach(scrollView: scrollView, clipView: clipView, tableView: tableView)
        context.coordinator.update(rows: rows, config: config, restoredOffset: restoredOffset, actions: actions)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let isModalBlocked = OverlayOcclusionRegistry.shared.hasBlockingModal
        context.coordinator.update(rows: rows, config: config, restoredOffset: restoredOffset, actions: actions)
        if isModalBlocked, let tableView = scrollView.documentView as? InboxTableView {
            tableView.onHoveredRowChanged?(nil)
        }
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private static let threadCellID = NSUserInterfaceItemIdentifier("FastInboxRowCell")
        private static let hostCellID = NSUserInterfaceItemIdentifier("InboxHostingCell")

        private let scrollMetrics: ScrollMetricsModel
        private weak var scrollView: NSScrollView?
        private weak var clipView: ChatClipView?
        private weak var tableView: InboxTableView?

        private var rows: [InboxTableRow] = []
        private var config: InboxTableRenderConfig?
        private var actions: InboxTableActions?
        private var currentRouteKey: String?
        private var hoveredRowIndex: Int?
        private var isLiveScrolling = false
        private var lastLoadMoreRowCount: Int = -1
        private var observers: [NSObjectProtocol] = []

        init(scrollMetrics: ScrollMetricsModel) {
            self.scrollMetrics = scrollMetrics
            super.init()
        }

        func attach(scrollView: NSScrollView, clipView: ChatClipView, tableView: InboxTableView) {
            self.scrollView = scrollView
            self.clipView = clipView
            self.tableView = tableView
            scrollMetrics.scrollView = scrollView

            tableView.dataSource = self
            tableView.delegate = self
            tableView.target = self
            tableView.action = #selector(handleRowClick)
            tableView.onHoveredRowChanged = { [weak self] rowIdx in
                self?.handleHoverChanged(rowIdx)
            }

            clipView.postsBoundsChangedNotifications = true
            clipView.postsFrameChangedNotifications = true
            tableView.postsFrameChangedNotifications = true

            let nc = NotificationCenter.default
            observers.append(
                nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isLiveScrolling = true
                        self?.handleHoverChanged(nil)
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isLiveScrolling = false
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
                        self?.syncMetrics(userInitiated: false)
                    }
                }
            )
            observers.append(
                nc.addObserver(forName: NSView.frameDidChangeNotification, object: tableView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.syncMetrics(userInitiated: false)
                    }
                }
            )
        }

        func detach() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
            tableView?.onHoveredRowChanged = nil
            if scrollMetrics.scrollView === scrollView {
                scrollMetrics.scrollView = nil
            }
        }

        func update(
            rows newRows: [InboxTableRow],
            config newConfig: InboxTableRenderConfig,
            restoredOffset: CGFloat?,
            actions: InboxTableActions
        ) {
            self.actions = actions
            let oldRows = self.rows
            let oldConfig = self.config
            self.config = newConfig
            let routeChanged = currentRouteKey != newConfig.routeKey

            if oldRows.count != newRows.count {
                lastLoadMoreRowCount = -1
            }

            guard let tableView, let clipView, let scrollView else {
                self.rows = newRows
                self.currentRouteKey = newConfig.routeKey
                return
            }

            let styleChanged = oldConfig != nil && (
                oldConfig?.isCompact != newConfig.isCompact ||
                oldConfig?.colorScheme != newConfig.colorScheme ||
                oldConfig?.liquidGlassEnabled != newConfig.liquidGlassEnabled ||
                oldConfig?.accentColor != newConfig.accentColor
            )

            if routeChanged || styleChanged || oldRows.isEmpty || newRows.isEmpty {
                self.currentRouteKey = newConfig.routeKey
                self.rows = newRows
                self.hoveredRowIndex = nil
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                clipView.suppressBoundsNotifications = true
                tableView.reloadData()
                tableView.layoutSubtreeIfNeeded()
                if routeChanged {
                    let target = restoredOffset ?? 0
                    let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
                    clipView.scroll(to: NSPoint(x: 0, y: min(max(0, target), maxY)))
                    scrollView.reflectScrolledClipView(clipView)
                }
                clipView.suppressBoundsNotifications = false
                CATransaction.commit()
                syncMetrics(userInitiated: false)
                return
            }

            if oldRows == newRows {
                return
            }

            // Incremental reload for changed rows / appended pages so scroll position stays rock-solid.
            self.rows = newRows
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clipView.suppressBoundsNotifications = true
            let prefixMatches = zip(oldRows, newRows).allSatisfy { $0.stableID == $1.stableID }
            if oldRows.count == newRows.count && prefixMatches {
                var reload = IndexSet()
                for i in 0..<newRows.count where oldRows[i] != newRows[i] {
                    reload.insert(i)
                }
                if !reload.isEmpty {
                    tableView.reloadData(forRowIndexes: reload, columnIndexes: IndexSet(integer: 0))
                }
            } else if newRows.count > oldRows.count && prefixMatches {
                tableView.beginUpdates()
                tableView.insertRows(at: IndexSet(oldRows.count..<newRows.count), withAnimation: [])
                tableView.endUpdates()
                var reload = IndexSet()
                for i in 0..<oldRows.count where oldRows[i] != newRows[i] {
                    reload.insert(i)
                }
                if !reload.isEmpty {
                    tableView.reloadData(forRowIndexes: reload, columnIndexes: IndexSet(integer: 0))
                }
            } else {
                let prevOffset = clipView.bounds.minY
                tableView.reloadData()
                tableView.layoutSubtreeIfNeeded()
                let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
                clipView.scroll(to: NSPoint(x: 0, y: min(max(0, prevOffset), maxY)))
                scrollView.reflectScrolledClipView(clipView)
            }
            clipView.suppressBoundsNotifications = false
            CATransaction.commit()
            syncMetrics(userInitiated: false)
        }

        private func handleHoverChanged(_ newIndex: Int?) {
            guard !isLiveScrolling, let tableView else { return }
            let resolved: Int?
            if let newIndex, newIndex >= 0, newIndex < rows.count, case .thread = rows[newIndex] {
                resolved = newIndex
            } else {
                resolved = nil
            }
            guard resolved != hoveredRowIndex else { return }
            let oldIndex = hoveredRowIndex
            hoveredRowIndex = resolved
            if let oldIndex, oldIndex < tableView.numberOfRows,
               let cell = tableView.view(atColumn: 0, row: oldIndex, makeIfNecessary: false) as? FastInboxRowCellView {
                cell.setHovered(false)
            }
            if let resolved, resolved < tableView.numberOfRows,
               let cell = tableView.view(atColumn: 0, row: resolved, makeIfNecessary: false) as? FastInboxRowCellView {
                cell.setHovered(true)
            }
        }

        @objc private func handleRowClick() {
            guard let tableView else { return }
            let row = tableView.clickedRow
            guard row >= 0, row < rows.count else { return }
            switch rows[row] {
            case .thread(let model):
                actions?.onSelectRow(model)
            case .remoteSearchResult(let result):
                actions?.onSelectRemoteResult(result)
            default:
                break
            }
        }

        private func handleBoundsChanged() {
            guard let clipView, !clipView.suppressBoundsNotifications else { return }
            let userInitiated = isLiveScrolling || scrollMetrics.isDragging
            syncMetrics(userInitiated: userInitiated)
            if userInitiated {
                actions?.onScrollOffsetChanged(currentOffset())
            }
            checkEarlyLoadMore()
        }

        private func checkEarlyLoadMore() {
            guard let tableView, let clipView, !rows.isEmpty, lastLoadMoreRowCount != rows.count else { return }
            let contentHeight = tableView.bounds.height
            let visibleHeight = clipView.bounds.height
            guard contentHeight > visibleHeight else { return }
            let offset = currentOffset()
            let distanceToBottom = (contentHeight - visibleHeight) - offset
            if distanceToBottom <= 360 {
                lastLoadMoreRowCount = rows.count
                actions?.onLoadMore()
            }
        }

        private func currentOffset() -> CGFloat {
            guard let clipView, let tableView else { return 0 }
            let maxY = max(0, tableView.bounds.height - clipView.bounds.height)
            return min(max(0, clipView.bounds.minY), maxY)
        }

        private func syncMetrics(userInitiated: Bool) {
            guard let clipView, let tableView else { return }
            scrollMetrics.update(
                contentHeight: tableView.bounds.height,
                visibleHeight: clipView.bounds.height,
                scrollOffset: currentOffset(),
                userScrolled: userInitiated
            )
        }

        // MARK: - NSTableViewDataSource & NSTableViewDelegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            rows.count
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0, row < rows.count else { return 64 }
            switch rows[row] {
            case .thread(let model):
                return model.isCompact ? 54 : 64
            case .remoteSearchHeader:
                return 24
            case .remoteSearchSkeleton:
                return 48
            case .remoteSearchResult:
                return 48
            case .loadingMoreSkeleton(let count, let isCompact):
                return CGFloat(count) * (isCompact ? 54 : 64)
            case .loadMoreUnifiedButton:
                return 44
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row >= 0, row < rows.count, let config, let actions else { return nil }
            switch rows[row] {
            case .thread(let model):
                let cell = (tableView.makeView(withIdentifier: Self.threadCellID, owner: self) as? FastInboxRowCellView)
                    ?? FastInboxRowCellView(identifier: Self.threadCellID)
                cell.configure(model: model, config: config, isHovered: hoveredRowIndex == row, actions: actions)
                return cell

            case .remoteSearchHeader(let text):
                return makeHostedCell(tableView: tableView) {
                    HStack {
                        Text(text)
                            .font(.googleSans(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                }

            case .remoteSearchSkeleton(_, let titleWidth):
                return makeHostedCell(tableView: tableView) {
                    RemoteSearchRowSkeleton(titleWidth: titleWidth)
                        .padding(.horizontal, 10)
                }

            case .remoteSearchResult(let result):
                return makeHostedCell(tableView: tableView) {
                    HStack(spacing: 10) {
                        CachedAvatarView(urlString: result.avatarURL, title: result.title, size: 34)
                        Text(result.title)
                            .font(.googleSans(size: 13, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                        SolarIcon(name: .arrowToTopRight, size: 11)
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 7)
                }

            case .loadingMoreSkeleton(let count, let isCompact):
                return makeHostedCell(tableView: tableView) {
                    ThreadListSkeletonView(count: count, isCompact: isCompact)
                        .padding(.horizontal, 10)
                }

            case .loadMoreUnifiedButton(let title):
                return makeHostedCell(tableView: tableView) {
                    Button(title) { actions.onLoadMore() }
                        .buttonStyle(.plain)
                        .font(.googleSans(size: 12, weight: .semibold))
                        .foregroundStyle(config.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(8)
                }
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        private func makeHostedCell<Content: View>(tableView: NSTableView, @ViewBuilder content: () -> Content) -> ChatHostingCellView {
            let cell = (tableView.makeView(withIdentifier: Self.hostCellID, owner: self) as? ChatHostingCellView)
                ?? ChatHostingCellView(identifier: Self.hostCellID)
            cell.configure(with: content().environment(\.colorScheme, config?.colorScheme ?? .dark))
            return cell
        }
    }
}
