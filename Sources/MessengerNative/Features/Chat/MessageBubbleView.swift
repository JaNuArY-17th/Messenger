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
    let incomingAvatarURL: String?
    let incomingTitle: String
    let accentColor: Color
    var chatTheme: ChatTheme? = nil
    let fontSize: Double
    let cornerRadius: Double
    let isCompact: Bool
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onPreviewImage: (String) -> Void

    @State private var isHovering = false
    @State private var isHoveringToolbar = false
    @State private var showReactionPicker = false
    @State private var hoverActionsWidth: CGFloat = 112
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
                    .padding(.leading, 38)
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
                }

                if message.isOutgoing {
                    Spacer(minLength: 48)
                }

                VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                    if let reply = message.replyTo {
                        replyPreview(reply)
                    }

                    messageBodyContent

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
                                    .liquidGlassPill(accent: accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .offset(y: -4)
                    }

                    // Delivery status
                    if let status = message.deliveryStatus, !status.isEmpty {
                        Text(status)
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
                .contextMenu {
                    if !message.text.isEmpty {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.text, forType: .string)
                        } label: {
                            Label { Text("Copy Text") } icon: { SolarIcon(name: .clipboardCopy, size: 14) }
                        }
                    }
                    Button(action: onReply) {
                        Label { Text("Reply") } icon: { SolarIcon(name: .reply, size: 14) }
                    }
                    Menu("React") {
                        ForEach(quickEmojis, id: \.self) { emoji in
                            Button(emoji) { onReact(emoji) }
                        }
                    }
                }

                if !message.isOutgoing {
                    Spacer(minLength: 48)
                }
            }
        }
        .padding(.top, topSpacing)
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                hoverResetTask?.cancel()
            } else {
                scheduleHoverReset()
            }
        }
        .onPreferenceChange(HoverActionsWidthPreferenceKey.self) { width in
            if width > 0, abs(hoverActionsWidth - width) > 1 {
                hoverActionsWidth = width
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
        .background(liquidGlassEnabled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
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
                CachedPhotoView(urlString: attachment.url, maxWidth: 280) {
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
                        .background(liquidGlassEnabled ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        .overlay(alignment: message.isOutgoing ? .bottomLeading : .bottomTrailing) {
            if isHovering || isHoveringToolbar || showReactionPicker {
                hoverActions
                    .offset(x: message.isOutgoing ? -(hoverActionsWidth + 8) : (hoverActionsWidth + 8), y: -3)
                    .onHover { hovering in
                        isHoveringToolbar = hovering
                        if hovering {
                            hoverResetTask?.cancel()
                        } else {
                            scheduleHoverReset()
                        }
                    }
            }
        }
    }

    private func scheduleHoverReset() {
        hoverResetTask?.cancel()
        hoverResetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, !isHovering, !isHoveringToolbar else { return }
            showReactionPicker = false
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
                    ZStack {
                        bubbleShape.fill(.thinMaterial)
                        if let incomingColor = chatTheme?.resolvedIncomingBubbleColor {
                            bubbleShape.fill(incomingColor.opacity(0.78))
                        } else {
                            bubbleShape.fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.03))
                        }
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
                if showReactionPicker {
                    reactionPickerBar
                }
                moreActionButton
                replyActionButton
                reactActionButton
            } else {
                reactActionButton
                replyActionButton
                moreActionButton
                if showReactionPicker {
                    reactionPickerBar
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: actionButtonSize)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: HoverActionsWidthPreferenceKey.self, value: geometry.size.width)
            }
        }
        .transition(.opacity)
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

    private var moreActionButton: some View {
        Menu {
            if !message.text.isEmpty {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(message.text, forType: .string)
                } label: {
                    Label { Text("Copy Text") } icon: { SolarIcon(name: .clipboardCopy, size: 14) }
                }
            }
            Button(action: onReply) {
                Label { Text("Reply") } icon: { SolarIcon(name: .reply, size: 14) }
            }
        } label: {
            SolarIcon(name: .menuDots, size: 13)
                .foregroundStyle(.secondary)
                .frame(width: actionButtonSize, height: actionButtonSize)
                .background(liquidGlassEnabled ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: Circle())
                .overlay {
                    if liquidGlassEnabled {
                        Circle()
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.45), lineWidth: 0.75)
                    }
                }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .tint(.secondary)
        .frame(width: actionButtonSize, height: actionButtonSize)
        .help("More")
    }

    private var replyActionButton: some View {
        Button(action: onReply) {
            SolarIcon(name: .reply, size: 13)
                .foregroundStyle(.secondary)
                .frame(width: actionButtonSize, height: actionButtonSize)
                .background(liquidGlassEnabled ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: Circle())
                .overlay {
                    if liquidGlassEnabled {
                        Circle()
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.45), lineWidth: 0.75)
                    }
                }
        }
        .buttonStyle(.plain)
        .help("Reply")
    }

    private var reactActionButton: some View {
        Button {
            showReactionPicker.toggle()
        } label: {
            SolarIcon(name: .smileCircle, size: 13.5)
                .foregroundStyle(.secondary)
                .frame(width: actionButtonSize, height: actionButtonSize)
                .background(liquidGlassEnabled ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)), in: Circle())
                .overlay {
                    if liquidGlassEnabled {
                        Circle()
                            .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.18 : 0.45), lineWidth: 0.75)
                    }
                }
        }
        .buttonStyle(.plain)
        .help("React")
    }
}

private struct HoverActionsWidthPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
