import AppKit
import SwiftUI

public enum BubbleGroupPosition: Equatable, Sendable {
    case single
    case top
    case middle
    case bottom
}

public struct MessageGroupInfo: Equatable, Sendable {
    public let position: BubbleGroupPosition
    public let samePrev: Bool
    public let sameNext: Bool
}

public enum MessageGrouping {
    public static func compute(for messages: [ChatMessage]) -> [MessageGroupInfo] {
        guard !messages.isEmpty else { return [] }

        var resolvedSenders = Array(repeating: "", count: messages.count)
        var lastIncomingSender = ""
        for idx in messages.indices {
            let msg = messages[idx]
            if msg.isOutgoing {
                lastIncomingSender = ""
                resolvedSenders[idx] = "__self__"
            } else if !msg.senderName.isEmpty {
                lastIncomingSender = msg.senderName
                resolvedSenders[idx] = msg.senderName
            } else if idx > 0, !messages[idx - 1].isOutgoing, (msg.sectionTimestamp ?? "").isEmpty {
                resolvedSenders[idx] = lastIncomingSender
            } else {
                lastIncomingSender = ""
                resolvedSenders[idx] = ""
            }
        }

        return messages.indices.map { idx in
            let samePrev = idx > 0 && canGroup(
                messages[idx - 1],
                messages[idx],
                firstSender: resolvedSenders[idx - 1],
                secondSender: resolvedSenders[idx]
            )
            let sameNext = idx + 1 < messages.count && canGroup(
                messages[idx],
                messages[idx + 1],
                firstSender: resolvedSenders[idx],
                secondSender: resolvedSenders[idx + 1]
            )
            let pos: BubbleGroupPosition = switch (samePrev, sameNext) {
            case (false, false): .single
            case (false, true): .top
            case (true, true): .middle
            case (true, false): .bottom
            }
            return MessageGroupInfo(position: pos, samePrev: samePrev, sameNext: sameNext)
        }
    }

    private static func canGroup(
        _ first: ChatMessage,
        _ second: ChatMessage,
        firstSender: String,
        secondSender: String
    ) -> Bool {
        guard first.isOutgoing == second.isOutgoing else { return false }
        guard (second.sectionTimestamp ?? "").isEmpty else { return false }
        if let a = first.senderID, let b = second.senderID, a != b { return false }
        guard firstSender == secondSender else { return false }
        guard first.seenByAvatars.isEmpty else { return false }
        guard first.reactions.isEmpty && second.reactions.isEmpty else { return false }
        guard (first.deliveryStatus ?? "").isEmpty else { return false }
        guard second.replyTo == nil else { return false }
        guard !first.isStandaloneBigEmoji && !second.isStandaloneBigEmoji else { return false }
        return true
    }
}

struct MessageBubbleView: View, @MainActor Equatable {
    let message: ChatMessage
    let groupPosition: BubbleGroupPosition
    let showSenderLabel: Bool
    var topSpacing: CGFloat = 2
    var maxBubbleWidth: CGFloat = 420
    let incomingAvatarURL: String?
    let incomingTitle: String
    let accentColor: Color
    let fontSize: Double
    let cornerRadius: Double
    let isCompact: Bool
    let l10n: L10n
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onPreviewImage: (String) -> Void
    var onRetry: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil
    var onShowReactionDetails: (() -> Void)? = nil

    static func == (lhs: MessageBubbleView, rhs: MessageBubbleView) -> Bool {
        lhs.message == rhs.message &&
        lhs.groupPosition == rhs.groupPosition &&
        lhs.showSenderLabel == rhs.showSenderLabel &&
        lhs.topSpacing == rhs.topSpacing &&
        lhs.maxBubbleWidth == rhs.maxBubbleWidth &&
        lhs.incomingAvatarURL == rhs.incomingAvatarURL &&
        lhs.incomingTitle == rhs.incomingTitle &&
        lhs.accentColor == rhs.accentColor &&
        lhs.fontSize == rhs.fontSize &&
        lhs.cornerRadius == rhs.cornerRadius &&
        lhs.isCompact == rhs.isCompact &&
        lhs.l10n.isVietnamese == rhs.l10n.isVietnamese &&
        (lhs.onRetry != nil) == (rhs.onRetry != nil) &&
        (lhs.onDelete != nil) == (rhs.onDelete != nil)
    }

    @State private var isHovering = false
    @State private var isHoveringToolbar = false
    @State private var showReactionPicker = false
    @State private var showFullEmojiPicker = false
    @State private var hoveredReactionEmoji: String?
    @State private var isHoveringReactionBar = false
    @State private var reactionDismissMonitor: Any?
    @State private var showReactionDetails = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private let quickEmojis = ["❤️", "😆", "😮", "😢", "😠", "👍"]

    private var actionButtonSize: CGFloat {
        isCompact ? 30 : 34
    }

    private var bubbleShape: UnevenRoundedRectangle {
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

    @Environment(\.chatMoving) private var chatMoving
    private var showHoverToolbar: Bool {
        !chatMoving &&
        !message.isOptimistic && !message.id.hasPrefix("failed_") && (isHovering || isHoveringToolbar || showReactionPicker)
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
                        CachedAvatarView(
                            urlString: message.senderAvatarURL ?? incomingAvatarURL,
                            title: message.senderName.isEmpty ? incomingTitle : message.senderName,
                            size: 26
                        )
                    } else {
                        Color.clear.frame(width: 26, height: 1)
                    }
                } else {
                    Spacer(minLength: 0)
                }

                VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                    if let reply = message.replyTo {
                        CappedWidthLayout(maxWidth: maxBubbleWidth) {
                            replyPreview(reply)
                        }
                        .padding(.bottom, -3)
                    }

                    HStack(alignment: .center, spacing: 8) {
                        if message.isOutgoing {
                            hoverToolbarSlot
                        }

                        CappedWidthLayout(maxWidth: maxBubbleWidth) {
                            messageBodyContent
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if !message.reactions.isEmpty {
                                reactionBadgePill
                                    .offset(x: -2, y: 14)
                            }
                        }
                        .padding(.bottom, message.reactions.isEmpty ? 0 : 15)
                        .contextMenu {
                                if !message.text.isEmpty {
                                    Button {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(message.text, forType: .string)
                                    } label: {
                                        Label { Text(l10n.copyText) } icon: { SolarIcon(name: .clipboardCopy, size: 14) }
                                    }
                                }
                                Button(action: onReply) {
                                    Label { Text(l10n.reply) } icon: { SolarIcon(name: .reply, size: 14) }
                                }
                                Menu(l10n.react) {
                                    ForEach(quickEmojis, id: \.self) { emoji in
                                        Button(emoji) { onReact(emoji) }
                                    }
                                }
                            }

                        if !message.isOutgoing {
                            hoverToolbarSlot
                        }
                    }

                    // Delivery status / Failed retry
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
                        .padding(.top, 2)
                    } else if let status = message.deliveryStatus, !status.isEmpty {
                        Text(message.isOptimistic ? l10n.sendingStatus : status)
                            .font(.googleSans(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.top, 1)
                    }

                    // Seen-by receipt avatars
                    if message.isOutgoing && !message.seenByAvatars.isEmpty {
                        HStack(spacing: -4) {
                            ForEach(message.seenByAvatars, id: \.self) { avatarURL in
                                CachedAvatarView(
                                    urlString: avatarURL,
                                    title: incomingTitle,
                                    size: 14
                                )
                                .overlay {
                                    if liquidGlassEnabled {
                                        Circle()
                                            .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1)
                                    }
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }

                if !message.isOutgoing {
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: message.isOutgoing ? .trailing : .leading)
        }
        .padding(.top, topSpacing)
        .frame(maxWidth: .infinity)
        .zIndex(showReactionPicker ? 100 : 0)
        .contentShape(Rectangle())
        .onHover { hovering in
            guard !chatMoving || !hovering else { return }
            isHovering = hovering
        }
    }

    private var hoverToolbarSlot: some View {
        hoverActions
            .opacity(showHoverToolbar ? 1 : 0)
            .allowsHitTesting(showHoverToolbar)
            .onHover { hovering in
                isHoveringToolbar = hovering
            }
    }

    @State private var replyOverlap: CGFloat = 0

    private func replyPreview(_ reply: ReplyPreview) -> some View {
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
            HStack(spacing: 4) {
                SolarIcon(name: .reply, size: 13)
                Text(reply.senderName)
                    .font(.googleSans(size: 12, weight: .regular))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)

            Text(reply.snippet)
                .font(.googleSans(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background {
                    UnevenRoundedRectangle(
                        topLeadingRadius: 18,
                        bottomLeadingRadius: message.isOutgoing ? 16 : 0,
                        bottomTrailingRadius: message.isOutgoing ? 0 : 16,
                        topTrailingRadius: 18,
                        style: .continuous
                    )
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.05))
                    .padding(.bottom, -replyOverlap)
                }
        }
    }

    private var messageBodyContent: some View {
        let grouped = partitionAttachments(message.attachments)
        return VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
            ForEach(grouped.images) { attachment in
                CachedPhotoView(
                    urlString: attachment.url,
                    maxWidth: min(280, maxBubbleWidth),
                    ratio: attachment.aspectRatio.map { CGFloat($0) },
                    cornerRadius: 16
                ) {
                    onPreviewImage(attachment.url)
                }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            }

            ForEach(grouped.stickers) { attachment in
                CachedPhotoView(
                    urlString: attachment.url,
                    maxWidth: 96,
                    ratio: attachment.aspectRatio.map { CGFloat($0) },
                    cornerRadius: 0
                ) {}
            }

            if !message.text.isEmpty {
                if message.isStandaloneBigEmoji {
                    Text(message.text)
                        .font(.googleSans(size: 38, weight: .regular))
                        .padding(.vertical, 2)
                        .opacity(message.isOptimistic ? 0.7 : 1.0)
                } else {
                    textBubble
                }
            }

            ForEach(grouped.files) { file in
                if let url = URL(string: file.url) {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            SolarIcon(name: .fileSend, size: 13)
                            Text(file.title ?? l10n.attachmentLabel)
                                .lineLimit(1)
                        }
                        .font(.googleSans(size: 12, weight: .medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            liquidGlassEnabled
                                ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.06)
                                : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay {
                            if liquidGlassEnabled {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.42), lineWidth: 0.75)
                            }
                        }
                    }
                }
            }

            ForEach(grouped.links) { link in
                if let url = URL(string: link.url) {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            SolarIcon(name: .link, size: 13)
                            Text(link.title ?? link.url)
                                .lineLimit(1)
                        }
                        .font(.googleSans(size: 12, weight: .medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            liquidGlassEnabled
                                ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.06)
                                : Color(nsColor: .controlBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay {
                            if liquidGlassEnabled {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.42), lineWidth: 0.75)
                            }
                        }
                    }
                }
            }
        }
    }

    private func partitionAttachments(_ attachments: [MessageAttachment]) -> (images: [MessageAttachment], stickers: [MessageAttachment], files: [MessageAttachment], links: [MessageAttachment]) {
        guard !attachments.isEmpty else { return ([], [], [], []) }
        var images: [MessageAttachment] = []
        var stickers: [MessageAttachment] = []
        var files: [MessageAttachment] = []
        var links: [MessageAttachment] = []
        for item in attachments {
            switch item.kind {
            case "image": images.append(item)
            case "sticker": stickers.append(item)
            case "file": files.append(item)
            case "link": links.append(item)
            default: break
            }
        }
        return (images, stickers, files, links)
    }

    private var incomingBubbleColor: Color {
        Color(.sRGB, white: colorScheme == .dark ? 0.30 : 0.91, opacity: 1)
    }

    private var textBubble: some View {
        Text(message.text)
            .font(.googleSans(size: fontSize, weight: .regular))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .foregroundStyle(message.isOutgoing ? Color.white : Color.primary)
            .opacity(message.isOptimistic ? 0.68 : 1)
            .padding(.horizontal, isCompact ? 12 : 14)
            .padding(.vertical, isCompact ? 7 : 9)
            .onGeometryChange(for: CGFloat.self) { geometry in
                message.replyTo != nil && message.attachments.isEmpty ? geometry.size.height / 2 : 0
            } action: { height in
                replyOverlap = height
            }
            .background {
                bubbleShape.fill(message.isOutgoing ? accentColor : incomingBubbleColor)
            }
            .overlay {
                if liquidGlassEnabled && message.isOutgoing {
                    bubbleShape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.45), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
                } else if liquidGlassEnabled {
                    bubbleShape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.24 : 0.60),
                                Color.white.opacity(colorScheme == .dark ? 0.06 : 0.18)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                }
            }
            .shadow(
                color: liquidGlassEnabled && message.isOutgoing
                    ? accentColor.opacity(colorScheme == .dark ? 0.24 : 0.18)
                    : (liquidGlassEnabled ? Color.black.opacity(colorScheme == .dark ? 0.16 : 0.05) : .clear),
                radius: message.isOutgoing ? 8 : 5,
                y: 2
            )
    }

    private var hoverActions: some View {
        HStack(spacing: 5) {
            if message.isOutgoing {
                moreActionButton
                replyActionButton
                reactActionButton
            } else {
                reactActionButton
                replyActionButton
                moreActionButton
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: actionButtonSize)
        .animation(.easeOut(duration: 0.12), value: showHoverToolbar)
    }

    private func hasReaction(_ emoji: String) -> Bool {
        let target = ReactionSummary.normalizeEmoji(emoji)
        return message.reactions.contains { ReactionSummary.normalizeEmoji($0.emoji) == target }
    }

    private var reactionBadgePill: some View {
        let summary = ReactionSummary.summarize(message.reactions)
        let isSingle = summary.displayedEmojis.count == 1 && summary.totalCount == 1
        let pillBackground = colorScheme == .dark ? Color(white: 0.19) : Color.white
        let cutoutBorder = colorScheme == .dark ? Color(red: 0.11, green: 0.11, blue: 0.12) : Color(white: 0.96)

        return Button {
            if let onShowReactionDetails {
                onShowReactionDetails()
            } else if message.reactions.count == 1, let only = message.reactions.first {
                onReact(only.emoji)
            } else {
                showReactionDetails.toggle()
            }
        } label: {
            HStack(spacing: 2) {
                ForEach(summary.displayedEmojis, id: \.self) { emoji in
                    Text(emoji)
                        .font(.system(size: 11))
                }
                if summary.totalCount > 1 {
                    Text("\(summary.totalCount)")
                        .font(.googleSans(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 1.5)
                }
            }
            .padding(.horizontal, isSingle ? 3 : 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(pillBackground, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(cutoutBorder, lineWidth: 1.5)
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 3, y: 1)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $showReactionDetails, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(message.reactions) { reaction in
                    Button {
                        onReact(reaction.emoji)
                        showReactionDetails = false
                    } label: {
                        HStack(spacing: 8) {
                            Text(reaction.emoji)
                                .font(.system(size: 16))
                            Spacer(minLength: 12)
                            Text("\(max(1, reaction.count))")
                                .font(.googleSans(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
            .frame(minWidth: 110)
        }
    }

    private var reactionPickerBar: some View {
        HStack(spacing: 2) {
            ForEach(quickEmojis, id: \.self) { emoji in
                let isSelected = hasReaction(emoji)
                let isHovered = hoveredReactionEmoji == emoji
                Button {
                    onReact(emoji)
                    showReactionPicker = false
                } label: {
                    Text(emoji)
                        .font(.system(size: 25))
                        .scaleEffect(isHovered ? 1.22 : 1.0)
                        .frame(width: 38, height: 38)
                        .background(
                            isSelected
                                ? Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.11)
                                : Color.clear,
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.7)) {
                        if hovering {
                            hoveredReactionEmoji = emoji
                        } else if hoveredReactionEmoji == emoji {
                            hoveredReactionEmoji = nil
                        }
                    }
                }
            }

            Button {
                showReactionPicker = false
                showFullEmojiPicker = true
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 4)
            .help(l10n.react)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .fixedSize(horizontal: true, vertical: false)
        .background(
            colorScheme == .dark ? Color(white: 0.16) : Color.white,
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.36 : 0.14), radius: 12, y: 4)
        .onHover { isHoveringReactionBar = $0 }
    }

    private var actionButtonBackground: Color {
        colorScheme == .dark ? Color(white: 0.25) : Color(white: 0.90)
    }

    private var moreActionButton: some View {
        Menu {
            if !message.text.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                } label: {
                    Label { Text(l10n.copyText) } icon: { SolarIcon(name: .clipboardCopy, size: 14) }
                }
            }
            Button(action: onReply) {
                Label { Text(l10n.reply) } icon: { SolarIcon(name: .reply, size: 14) }
            }
        } label: {
            SolarIcon(name: .menuDots, size: 15)
                .foregroundStyle(.primary.opacity(0.88))
                .frame(width: actionButtonSize, height: actionButtonSize)
                .background(actionButtonBackground, in: Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(.primary)
        .frame(width: actionButtonSize, height: actionButtonSize)
        .help(l10n.more)
        .accessibilityLabel(l10n.more)
    }

    private var replyActionButton: some View {
        Button(action: onReply) {
            SolarIcon(name: .reply, size: 16.5)
                .foregroundStyle(.primary.opacity(0.88))
                .frame(width: actionButtonSize, height: actionButtonSize)
                .background(actionButtonBackground, in: Circle())
        }
        .buttonStyle(.plain)
        .help(l10n.reply)
        .accessibilityLabel(l10n.reply)
    }

    private var reactActionButton: some View {
        Button {
            showReactionPicker.toggle()
        } label: {
            SolarIcon(name: .smileCircle, size: 17)
                .foregroundStyle(.primary.opacity(0.88))
                .frame(width: actionButtonSize, height: actionButtonSize)
                .background(actionButtonBackground, in: Circle())
        }
        .buttonStyle(.plain)
        .help(l10n.react)
        .accessibilityLabel(l10n.react)
        .overlay(alignment: .top) {
            if showReactionPicker {
                reactionPickerBar
                    .offset(y: -56)
                    .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: showReactionPicker)
        .popover(isPresented: $showFullEmojiPicker, arrowEdge: .top) {
            EmojiPickerView { emoji in
                onReact(emoji)
                showFullEmojiPicker = false
            }
        }
        .onChange(of: showReactionPicker) { _, presented in
            if presented {
                installReactionDismissMonitor()
            } else {
                removeReactionDismissMonitor()
                hoveredReactionEmoji = nil
                isHoveringReactionBar = false
            }
        }
        .onDisappear {
            removeReactionDismissMonitor()
        }
    }

    private func installReactionDismissMonitor() {
        removeReactionDismissMonitor()
        reactionDismissMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            if showReactionPicker && !isHoveringReactionBar && !isHoveringToolbar {
                DispatchQueue.main.async {
                    showReactionPicker = false
                }
            }
            return event
        }
    }

    private func removeReactionDismissMonitor() {
        if let monitor = reactionDismissMonitor {
            NSEvent.removeMonitor(monitor)
            reactionDismissMonitor = nil
        }
    }
}

private struct CappedWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let cappedWidth = min(proposal.width ?? maxWidth, maxWidth)
        return subview.sizeThatFits(ProposedViewSize(width: cappedWidth, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: bounds.height))
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(size)
        )
    }
}

struct ReactionSummary: Equatable {
    let displayedEmojis: [String]
    let totalCount: Int

    static func summarize(_ reactions: [MessageReaction]) -> ReactionSummary {
        let sorted = reactions.sorted { $0.count > $1.count }
        var seen = Set<String>()
        var emojis: [String] = []
        for reaction in sorted {
            let norm = normalizeEmoji(reaction.emoji)
            if seen.insert(norm).inserted {
                emojis.append(reaction.emoji)
                if emojis.count == 3 { break }
            }
        }
        let total = reactions.reduce(0) { $0 + max(1, $1.count) }
        return ReactionSummary(displayedEmojis: emojis, totalCount: total)
    }

    static func normalizeEmoji(_ emoji: String) -> String {
        emoji.replacingOccurrences(of: "\u{FE0F}", with: "")
    }
}

private struct ChatMovingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var chatMoving: Bool {
        get { self[ChatMovingKey.self] }
        set { self[ChatMovingKey.self] = newValue }
    }
}
