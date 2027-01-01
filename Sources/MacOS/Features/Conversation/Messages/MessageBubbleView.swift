import AppKit
import SwiftUI

struct MessageBubbleView: View, @MainActor Equatable {
    let message: Message
    let groupPosition: BubbleGroupPosition
    var isThreadFinal: Bool = false
    var isZaloReactionStyle: Bool = false
    var hideMatchingLinkText: Bool = false
    let showSenderLabel: Bool
    var topSpacing: CGFloat = 2
    var maxBubbleWidth: CGFloat = 420
    let incomingAvatarURL: String?
    let incomingTitle: String
    let accentColor: Color
    var themeGradient: [Color] = []
    var themeIncoming: Color? = nil
    var themeChatBackground: Color? = nil
    var themeOutgoingText: Color? = nil
    var themeIncomingText: Color? = nil
    let fontSize: Double
    var fontID: String = AppFontManager.defaultFontID
    let cornerRadius: Double
    let isCompact: Bool
    let l10n: L10n
    var capabilities: MessagingCapabilities = .messenger
    var isReplyHighlighted: Bool = false
    var zaloSearchQuery: String? = nil
    var selfAccountID: String? = nil
    var initialHover: Bool = false
    var containerWidth: CGFloat = 0
    var onNavigateToReply: ((String, Bool) -> Void)? = nil
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onPreviewImage: (String) -> Void
    let onOpenAttachment: (MessageAttachment) -> Void
    var onRetry: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var onShowReactionDetails: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onUnsend: (() -> Void)? = nil
    var onForward: (() -> Void)? = nil
    var onVotePoll: ((PollOptionContent) -> Void)? = nil
    var onZaloSave: (() -> Void)? = nil
    var onZaloPin: (() -> Void)? = nil
    var onZaloModerateDelete: (() -> Void)? = nil
    var onTapAvatar: (() -> Void)? = nil

    static func == (lhs: MessageBubbleView, rhs: MessageBubbleView) -> Bool {
        lhs.capabilities == rhs.capabilities &&
        lhs.isReplyHighlighted == rhs.isReplyHighlighted &&
        lhs.zaloSearchQuery == rhs.zaloSearchQuery &&
        lhs.selfAccountID == rhs.selfAccountID &&
        lhs.message == rhs.message &&
        lhs.groupPosition == rhs.groupPosition &&
        lhs.isThreadFinal == rhs.isThreadFinal &&
        lhs.isZaloReactionStyle == rhs.isZaloReactionStyle &&
        lhs.hideMatchingLinkText == rhs.hideMatchingLinkText &&
        lhs.showSenderLabel == rhs.showSenderLabel &&
        lhs.topSpacing == rhs.topSpacing &&
        lhs.maxBubbleWidth == rhs.maxBubbleWidth &&
        lhs.incomingAvatarURL == rhs.incomingAvatarURL &&
        lhs.incomingTitle == rhs.incomingTitle &&
        lhs.accentColor == rhs.accentColor &&
        lhs.themeGradient == rhs.themeGradient &&
        lhs.themeIncoming == rhs.themeIncoming &&
        lhs.themeChatBackground == rhs.themeChatBackground &&
        lhs.themeOutgoingText == rhs.themeOutgoingText &&
        lhs.themeIncomingText == rhs.themeIncomingText &&
        lhs.fontSize == rhs.fontSize &&
        lhs.fontID == rhs.fontID &&
        lhs.cornerRadius == rhs.cornerRadius &&
        lhs.isCompact == rhs.isCompact &&
        lhs.l10n.isVietnamese == rhs.l10n.isVietnamese &&
        (lhs.onRetry != nil) == (rhs.onRetry != nil) &&
        (lhs.onDelete != nil) == (rhs.onDelete != nil) &&
        (lhs.onTapAvatar != nil) == (rhs.onTapAvatar != nil)
    }

    @State var replyOverlap: CGFloat = 0
    @State var reactionBadgeSize: CGSize = .zero
    @State var isHovering = false
    @State var isHoveringToolbar = false
    @State var isHoveringBubble = false
    @State var showBubbleTimestamp = false
    @State var bubbleTimestampTask: Task<Void, Never>?
    @State var showFullEmojiPicker = false
    @State var showReactionDetails = false
    @Environment(\.colorScheme) var colorScheme
    @Environment(\.liquidGlassEnabled) var liquidGlassEnabled
    @Environment(AppActionMenuController.self) var actionMenu
    @Environment(ReactionPickerController.self) var reactionPicker

    let quickEmojis = ["❤️", "😆", "😮", "😢", "😠", "👍"]

    var actionButtonSize: CGFloat {
        isCompact ? 30 : 34
    }

    var bubbleShape: UnevenRoundedRectangle {
        let full = max(cornerRadius, 18)
        let tight: CGFloat = 4
        if message.isOutgoing {
            switch groupPosition {
            case .single:
                return UnevenRoundedRectangle(topLeadingRadius: full, bottomLeadingRadius: full, bottomTrailingRadius: full, topTrailingRadius: full, style: .continuous)
            case .top:
                return UnevenRoundedRectangle(topLeadingRadius: full, bottomLeadingRadius: full, bottomTrailingRadius: tight, topTrailingRadius: full, style: .continuous)
            case .middle:
                return UnevenRoundedRectangle(topLeadingRadius: full, bottomLeadingRadius: full, bottomTrailingRadius: tight, topTrailingRadius: tight, style: .continuous)
            case .bottom:
                return UnevenRoundedRectangle(topLeadingRadius: full, bottomLeadingRadius: full, bottomTrailingRadius: full, topTrailingRadius: tight, style: .continuous)
            }
        } else {
            switch groupPosition {
            case .single:
                return UnevenRoundedRectangle(topLeadingRadius: full, bottomLeadingRadius: full, bottomTrailingRadius: full, topTrailingRadius: full, style: .continuous)
            case .top:
                return UnevenRoundedRectangle(topLeadingRadius: full, bottomLeadingRadius: tight, bottomTrailingRadius: full, topTrailingRadius: full, style: .continuous)
            case .middle:
                return UnevenRoundedRectangle(topLeadingRadius: tight, bottomLeadingRadius: tight, bottomTrailingRadius: full, topTrailingRadius: full, style: .continuous)
            case .bottom:
                return UnevenRoundedRectangle(topLeadingRadius: tight, bottomLeadingRadius: full, bottomTrailingRadius: full, topTrailingRadius: full, style: .continuous)
            }
        }
    }

    @Environment(\.chatMoving) var chatMoving
    var isReactionPickerOpenForThisMessage: Bool {
        reactionPicker.presentation?.ownerMessageID == message.id
    }

    var showHoverToolbar: Bool {
        !chatMoving &&
        !message.isOptimistic && !message.id.hasPrefix("failed_") &&
        (actionMenu.presentation?.ownerMessageID == message.id ||
         isReactionPickerOpenForThisMessage ||
         showFullEmojiPicker ||
         (reactionPicker.presentation == nil && actionMenu.presentation == nil && (isHovering || isHoveringToolbar)))
    }

    var body: some View {
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 2) {
            if let sectionTime = message.sectionTimestamp, !sectionTime.isEmpty {
                Text(sectionTime)
                    .font(.googleSans(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }

            if showSenderLabel && !message.isOutgoing && !message.senderName.isEmpty {
                Text(message.senderName)
                    .font(.googleSans(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 34)
                    .padding(.top, 4)
            }

            HStack(alignment: .bottom, spacing: 8) {
                if !message.isOutgoing {
                    if groupPosition == .single || groupPosition == .bottom {
                        let avatar = CachedAvatarView(
                            urlString: message.senderAvatarURL ?? incomingAvatarURL,
                            title: message.senderName.isEmpty ? incomingTitle : message.senderName,
                            size: 26
                        )
                        if let onTapAvatar {
                            Button(action: onTapAvatar) {
                                avatar
                            }
                            .buttonStyle(.plain)
                            .help(message.senderName.isEmpty ? incomingTitle : message.senderName)
                        } else {
                            avatar
                        }
                    } else {
                        Color.clear.frame(width: 26, height: 1)
                    }
                } else {
                    Spacer(minLength: 0)
                }

                VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                    if message.isPinned {
                        Label(l10n.pinnedMessage, systemImage: "pin.fill")
                            .font(.googleSans(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    if let reply = message.replyTo {
                        CappedWidthLayout(maxWidth: maxBubbleWidth) {
                            replyPreview(reply)
                        }
                        .padding(.bottom, -3)
                    }

                    HStack(alignment: .center, spacing: 8) {
                        if message.isOutgoing && !message.isEffectivelyUnsent {
                            hoverToolbarSlot
                                .zIndex(showHoverToolbar ? 50 : 1)
                        }

                        CappedWidthLayout(maxWidth: maxBubbleWidth) {
                            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                                if capabilities.contains(.viewOnce),
                                   let waMsg = WhatsAppMessageMetaStore.shared.message(for: message.id) {
                                    if waMsg.isViewOnce == true || waMsg.viewOnceUnavailable == true {
                                        WhatsAppViewOncePill(
                                            message: waMsg,
                                            revealedURL: WhatsAppMessageMetaStore.shared.revealedURL(for: message.id),
                                            isUnavailable: WhatsAppMessageMetaStore.shared.isUnavailable(for: message.id),
                                            onReveal: {
                                                WhatsAppMessageMetaStore.shared.revealViewOnce(
                                                    threadId: waMsg.threadId,
                                                    messageId: waMsg.id
                                                )
                                            }
                                        )
                                    }
                                    if let location = waMsg.location {
                                        WhatsAppLocationCardView(location: location)
                                    }
                                    if let contacts = waMsg.contacts, !contacts.isEmpty {
                                        ForEach(contacts) { contact in
                                            WhatsAppContactCardView(contact: contact) { phone in
                                                WhatsAppMessageMetaStore.shared.startChat(phone: phone)
                                            }
                                        }
                                    }
                                }
                                ZStack(alignment: .bottomTrailing) {
                                    messageBodyContent
                                    if !message.reactions.isEmpty && reactionBadgeSize != .zero {
                                        Capsule()
                                            .frame(
                                                width: reactionBadgeSize.width + ReactionBadgeStyle.borderWidth * 2,
                                                height: reactionBadgeSize.height + ReactionBadgeStyle.borderWidth * 2
                                            )
                                            .offset(
                                                x: ReactionBadgeStyle.trailingOffset + ReactionBadgeStyle.borderWidth,
                                                y: ReactionBadgeStyle.bottomProtrusion + ReactionBadgeStyle.borderWidth
                                            )
                                            .blendMode(.destinationOut)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .compositingGroup()
                                .modifier(ReplyHighlightPulseModifier(
                                    messageID: message.id,
                                    anchor: message.isOutgoing ? .trailing : .leading
                                ))
                            }
                        }
                        .zIndex(0)
                        .onHover { hovering in
                            updateBubbleHover(hovering)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if !message.isEffectivelyUnsent && !message.reactions.isEmpty {
                                reactionBadgePill
                                    .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                                        reactionBadgeSize = size
                                    }
                                    .offset(x: ReactionBadgeStyle.trailingOffset, y: ReactionBadgeStyle.bottomProtrusion)
                            } else if !message.isEffectivelyUnsent && isZaloReactionStyle && (isHovering || isHoveringToolbar) && !message.isOptimistic && capabilities.contains(.reactions) {
                                zaloCornerHeartButton
                                    .offset(x: ReactionBadgeStyle.trailingOffset, y: ReactionBadgeStyle.bottomProtrusion)
                            }
                        }
                        .overlay {
                            if !message.isEffectivelyUnsent {
                                AppContextMenuTrigger { point in
                                    actionMenu.show(at: point, actions: contextActions, ownerMessageID: message.id)
                                }
                            }
                        }

                        if !message.isOutgoing && !message.isEffectivelyUnsent {
                            hoverToolbarSlot
                                .zIndex(showHoverToolbar ? 50 : 1)
                        }
                    }
                }

                if !message.isOutgoing {
                    Spacer(minLength: 0)
                }
            }
            .padding(.bottom, message.reactions.isEmpty ? 0 : 14)
            .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)

            // Delivery status / Failed retry (placed below avatar + reaction badge)
            if message.id.hasPrefix("failed_") {
                HStack(spacing: 8) {
                    Label {
                        Text(l10n.failedStatus)
                    } icon: {
                        SolarIcon(name: .dangerTriangle, size: 11)
                    }
                    .font(.googleSans(size: 10.5, weight: .semibold))
                    .foregroundStyle(.red)

                    if let onRetry {
                        Button(l10n.retry, action: onRetry)
                            .buttonStyle(.plain)
                            .font(.googleSans(size: 10.5, weight: .semibold))
                            .foregroundStyle(accentColor)
                    }
                    if let onDelete {
                        Button(l10n.delete, action: onDelete)
                            .buttonStyle(.plain)
                            .font(.googleSans(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, message.isOutgoing ? 0 : 34)
                .padding(.top, 2)
            } else if message.isEdited || (localizedDeliveryStatus?.isEmpty == false) || (capabilities.contains(.viewOnce) && (message.isOutgoing || WhatsAppMessageMetaStore.shared.message(for: message.id)?.isKept == true)) {
                HStack(spacing: 4) {
                    if capabilities.contains(.viewOnce),
                       WhatsAppMessageMetaStore.shared.message(for: message.id)?.isKept == true {
                        WhatsAppKeptInChatBadge()
                    }
                    if message.isEdited {
                        Text(l10n.editedLabel)
                            .font(.googleSans(size: 10, weight: .regular))
                            .foregroundStyle(.tertiary)
                    }
                    if let status = localizedDeliveryStatus, !status.isEmpty {
                        Text(status)
                            .font(.googleSans(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    if capabilities.contains(.viewOnce), message.isOutgoing {
                        WhatsAppDeliveryTickView(
                            status: message.deliveryStatus,
                            isVoiceNote: WhatsAppMessageMetaStore.shared.message(for: message.id)?.isVoiceMessage ?? false
                        )
                    }
                }
                .padding(.leading, message.isOutgoing ? 0 : 34)
                .padding(.top, 1)
            }

            // Seen-by receipt avatars (1-on-1 & group, shown on both outgoing and incoming messages)
            if !effectiveReadReceipts.isEmpty {
                readReceiptsRow
            }
        }
        .padding(.top, topSpacing)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
        }
        .onAppear {
            if initialHover && !chatMoving {
                isHovering = true
                updateBubbleHover(true)
            }
        }
        .onChange(of: chatMoving) { _, moving in
            if moving {
                bubbleTimestampTask?.cancel()
                bubbleTimestampTask = nil
                showBubbleTimestamp = false
            } else if isHoveringBubble {
                updateBubbleHover(true)
            }
        }
        .onDisappear {
            bubbleTimestampTask?.cancel()
            bubbleTimestampTask = nil
        }
    }
}

private struct ReplyHighlightPulseModifier: ViewModifier {
    let messageID: String
    let anchor: UnitPoint
    @Environment(ChatReplyHighlightModel.self) private var replyHighlight: ChatReplyHighlightModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scale: CGFloat = 1.0
    @State private var opacity: Double = 1.0
    @State private var pulseTask: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale, anchor: anchor)
            .opacity(opacity)
            .onChange(of: replyHighlight?.pulseID ?? 0) { _, _ in
                guard replyHighlight?.messageID == messageID else { return }
                pulseTask?.cancel()
                pulseTask = Task { @MainActor in
                    if reduceMotion {
                        withAnimation(.easeInOut(duration: 0.33)) { opacity = 0.65 }
                        try? await Task.sleep(for: .milliseconds(330))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeInOut(duration: 0.62)) { opacity = 1.0 }
                    } else {
                        scale = 1.0
                        withAnimation(.easeInOut(duration: 0.33)) { scale = 1.07 }
                        try? await Task.sleep(for: .milliseconds(330))
                        guard !Task.isCancelled else { return }
                        withAnimation(.easeInOut(duration: 0.62)) { scale = 1.0 }
                    }
                }
            }
            .onDisappear {
                pulseTask?.cancel()
                pulseTask = nil
                scale = 1.0
                opacity = 1.0
            }
    }
}
