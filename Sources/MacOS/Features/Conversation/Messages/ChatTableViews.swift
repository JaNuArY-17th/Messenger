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
    case typingIndicator(senders: [TypingSender])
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
    var themeSubtitle: Color? = nil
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
    var onOpenDirectChat: ((Message) -> Void)? = nil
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
    weak var hoverOverlayView: NSView?
    private var hoverTrackingArea: NSTrackingArea?
    private var isElevatingHoverOverlay = false

    override var acceptsFirstResponder: Bool { false }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard !isElevatingHoverOverlay,
              let overlay = hoverOverlayView,
              overlay !== subview,
              overlay.superview === self,
              subviews.last !== overlay else { return }
        isElevatingHoverOverlay = true
        defer { isElevatingHoverOverlay = false }
        addSubview(overlay, positioned: .above, relativeTo: nil)
    }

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
            super.mouseMoved(with: event)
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
