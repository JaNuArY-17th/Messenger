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
    public static func indexByMessageID(for messages: [ChatMessage]) -> [String: MessageGroupInfo] {
        let groups = compute(for: messages)
        var result: [String: MessageGroupInfo] = [:]
        result.reserveCapacity(messages.count)
        for index in messages.indices where index < groups.count {
            result[messages[index].id] = groups[index]
        }
        return result
    }

    public static func compute(for messages: [ChatMessage]) -> [MessageGroupInfo] {
        guard !messages.isEmpty else { return [] }

        var sameAsPrevious = Array(repeating: false, count: messages.count)
        var lastIncomingSender = ""
        var previousResolvedSender = ""
        for idx in messages.indices {
            let msg = messages[idx]
            let resolvedSender: String
            if msg.isOutgoing {
                lastIncomingSender = ""
                resolvedSender = "__self__"
            } else if !msg.senderName.isEmpty {
                lastIncomingSender = msg.senderName
                resolvedSender = msg.senderName
            } else if idx > 0, !messages[idx - 1].isOutgoing, (msg.sectionTimestamp ?? "").isEmpty {
                resolvedSender = lastIncomingSender
            } else {
                lastIncomingSender = ""
                resolvedSender = ""
            }
            if idx > 0 {
                sameAsPrevious[idx] = canGroup(
                    messages[idx - 1],
                    msg,
                    firstSender: previousResolvedSender,
                    secondSender: resolvedSender
                )
            }
            previousResolvedSender = resolvedSender
        }

        return messages.indices.map { idx in
            let samePrev = sameAsPrevious[idx]
            let sameNext = idx + 1 < messages.count && sameAsPrevious[idx + 1]
            let pos: BubbleGroupPosition = switch (samePrev, sameNext) {
            case (false, false): .single
            case (false, true): .top
            case (true, true): .middle
            case (true, false): .bottom
            }
            return MessageGroupInfo(position: pos, samePrev: samePrev, sameNext: sameNext)
        }
    }

    /// Computes the grouping records for a newly prepended cursor page and the one
    /// existing row whose previous neighbor changed. Returns nil when the page cannot
    /// be safely evaluated without the full history (for example an empty sender at
    /// its leading edge or duplicate IDs inside the fetched page). The caller checks
    /// page-to-window overlap using the count returned by the page merger.
    static func prependedPageUpdates(
        _ older: [ChatMessage],
        existing: [ChatMessage],
        existingFirstGrouping: MessageGroupInfo?
    ) -> [String: MessageGroupInfo]? {
        guard !older.isEmpty,
              !existing.isEmpty,
              let existingFirstGrouping,
              let olderFirst = older.first,
              olderFirst.isOutgoing || !olderFirst.senderName.isEmpty else { return nil }

        let olderIDs = Set(older.map(\.id))
        guard olderIDs.count == older.count else { return nil }

        let boundaryWindow = older + [existing[0]]
        let boundaryGroupings = compute(for: boundaryWindow)
        guard boundaryGroupings.count == boundaryWindow.count,
              let updatedExistingFirst = boundaryGroupings.last else { return nil }

        var updates: [String: MessageGroupInfo] = [:]
        updates.reserveCapacity(older.count + 1)
        for index in older.indices {
            updates[older[index].id] = boundaryGroupings[index]
        }
        updates[existing[0].id] = MessageGroupInfo(
            position: position(samePrev: updatedExistingFirst.samePrev, sameNext: existingFirstGrouping.sameNext),
            samePrev: updatedExistingFirst.samePrev,
            sameNext: existingFirstGrouping.sameNext
        )
        return updates
    }

    private static func position(samePrev: Bool, sameNext: Bool) -> BubbleGroupPosition {
        switch (samePrev, sameNext) {
        case (false, false): .single
        case (false, true): .top
        case (true, true): .middle
        case (true, false): .bottom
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
        guard firstSender == secondSender else { return false }
        guard first.seenByAvatars.isEmpty else { return false }
        guard first.reactions.isEmpty && second.reactions.isEmpty else { return false }
        guard (first.deliveryStatus ?? "").isEmpty else { return false }
        guard second.replyTo == nil else { return false }
        guard !first.isStandaloneBigEmoji && !second.isStandaloneBigEmoji else { return false }
        return true
    }
}

struct MessageBubbleView: View {
    let message: ChatMessage
    let groupPosition: BubbleGroupPosition
    let showSenderLabel: Bool
    var topSpacing: CGFloat = 2
    var maxBubbleWidth: CGFloat = 420
    let incomingAvatarURL: String?
    let incomingTitle: String
    let accentColor: Color
    var chatTheme: ChatTheme? = nil
    let fontSize: Double
    let cornerRadius: Double
    let isCompact: Bool
    let l10n: L10n
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onPreviewImage: (String) -> Void
    let onOpenAttachment: (MessageAttachment) -> Void
    var onRetry: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    @State private var isHovering = false
    @State private var isHoveringToolbar = false
    @State private var showReactionPicker = false
    @State private var hoverResetTask: Task<Void, Never>?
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

    private var showHoverToolbar: Bool {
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
                    }

                    HStack(alignment: .center, spacing: 8) {
                        if message.isOutgoing {
                            hoverToolbarSlot
                        }

                        CappedWidthLayout(maxWidth: maxBubbleWidth) {
                            messageBodyContent
                        }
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

                    // Liquid Glass reactions chips
                    if !message.reactions.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(message.reactions) { reaction in
                                Button {
                                    onReact(reaction.emoji)
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(reaction.emoji)
                                            .font(.googleSans(size: 12, weight: .regular))
                                        if reaction.count > 1 {
                                            Text("\(reaction.count)")
                                                .font(.googleSans(size: 11, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(
                                        Capsule().fill(
                                            liquidGlassEnabled
                                                ? Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08)
                                                : Color(nsColor: .controlBackgroundColor)
                                        )
                                    )
                                    .overlay {
                                        if liquidGlassEnabled {
                                            Capsule().strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45), lineWidth: 0.7)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .offset(y: -4)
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
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                hoverResetTask?.cancel()
            } else {
                scheduleHoverReset()
            }
        }
    }

    private var hoverToolbarSlot: some View {
        hoverActions
            .opacity(showHoverToolbar ? 1 : 0)
            .allowsHitTesting(showHoverToolbar)
            .onHover { hovering in
                isHoveringToolbar = hovering
                if hovering {
                    hoverResetTask?.cancel()
                } else {
                    scheduleHoverReset()
                }
            }
    }

    private func replyPreview(_ reply: ReplyPreview) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                SolarIcon(name: .reply, size: 13)
                Text(reply.senderName)
                    .lineLimit(1)
            }
            .font(.googleSans(size: 12, weight: .semibold))
            .foregroundStyle(.primary)

            Text(reply.snippet)
                .font(.googleSans(size: 13, weight: .regular))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .padding(.leading, 19)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 8)
        .background(
            liquidGlassEnabled
                ? Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.06)
                : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            if liquidGlassEnabled {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45), lineWidth: 0.75)
            }
        }
    }

    private var messageBodyContent: some View {
        VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
            ForEach(message.attachments.filter { $0.kind == "image" }) { attachment in
                CachedPhotoView(urlString: attachment.url, maxWidth: min(280, maxBubbleWidth)) {
                    onPreviewImage(attachment.url)
                }
                .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            }

            ForEach(message.attachments.filter { $0.kind == "sticker" }) { attachment in
                CachedPhotoView(urlString: attachment.url, maxWidth: 96) {}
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

            ForEach(message.attachments.filter { ["file", "video", "audio"].contains($0.kind) }) { file in
                if file.url.hasPrefix("messengernative-media://") {
                    Button { onOpenAttachment(file) } label: {
                        HStack(spacing: 6) {
                            SolarIcon(name: file.kind == "video" ? .videoCamera : .fileSend, size: 13)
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
                    .buttonStyle(.plain)
                } else if let url = URL(string: file.url) {
                    Link(destination: url) {
                        HStack(spacing: 6) {
                            SolarIcon(name: .fileSend, size: 13)
                            Text(file.title ?? l10n.attachmentLabel).lineLimit(1)
                        }
                        .font(.googleSans(size: 12, weight: .medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                    }
                }
            }

            ForEach(message.attachments.filter { $0.kind == "link" }) { link in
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

    private func scheduleHoverReset() {
        hoverResetTask?.cancel()
        hoverResetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    private var outgoingColors: [Color] {
        let scraped = chatTheme?.resolvedOutgoingBubbleColors ?? []
        if scraped.count >= 2 {
            return scraped
        }
        if let single = scraped.first {
            return [single, single]
        }
        return [accentColor.opacity(0.92), accentColor]
    }

    private var outgoingTextColor: Color {
        if chatTheme?.resolvedOutgoingBubbleColors.isEmpty == false,
           let text = chatTheme?.resolvedOutgoingTextColor {
            return text
        }
        return .white
    }

    private var incomingTextColor: Color {
        if chatTheme?.resolvedIncomingBubbleColor != nil,
           let text = chatTheme?.resolvedIncomingTextColor {
            return text
        }
        return .primary
    }

    private var textBubble: some View {
        Text(message.text)
            .font(.googleSans(size: fontSize, weight: .regular))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .foregroundStyle(message.isOutgoing ? outgoingTextColor : incomingTextColor)
            .padding(.horizontal, isCompact ? 12 : 14)
            .padding(.vertical, isCompact ? 7 : 9)
            .background {
                if !liquidGlassEnabled {
                    if message.isOutgoing {
                        bubbleShape.fill(outgoingColors.first ?? accentColor)
                    } else {
                        bubbleShape.fill(chatTheme?.resolvedIncomingBubbleColor ?? Color(nsColor: .controlBackgroundColor))
                    }
                } else if message.isOutgoing {
                    bubbleShape
                        .fill(
                            LinearGradient(
                                colors: outgoingColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                } else {
                    if let incomingColor = chatTheme?.resolvedIncomingBubbleColor {
                        bubbleShape.fill(incomingColor.opacity(0.88))
                    } else {
                        bubbleShape.fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.065))
                    }
                }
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
            .opacity(message.isOptimistic ? 0.68 : 1.0)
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

    private var reactionPickerBar: some View {
        HStack(spacing: 6) {
            ForEach(quickEmojis, id: \.self) { emoji in
                Button {
                    onReact(emoji)
                    showReactionPicker = false
                } label: {
                    Text(emoji)
                        .font(.googleSans(size: 16, weight: .regular))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: actionButtonSize)
        .fixedSize(horizontal: true, vertical: false)
        .liquidGlassPill(accent: accentColor)
        .shadow(color: liquidGlassEnabled ? .black.opacity(0.14) : .clear, radius: 8, y: 3)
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
        .popover(isPresented: $showReactionPicker, arrowEdge: .top) {
            reactionPickerBar
                .padding(6)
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
