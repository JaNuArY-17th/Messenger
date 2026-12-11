import AppKit
import SwiftUI

enum BubbleGroupPosition {
    case single
    case top
    case middle
    case bottom
}

struct MessageBubbleView: View {
    let message: ChatMessage
    let groupPosition: BubbleGroupPosition
    let showSenderLabel: Bool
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
    @State private var showReactionPicker = false
    @Environment(\.colorScheme) private var colorScheme

    private let quickEmojis = ["❤️", "😆", "😮", "😢", "😠", "👍"]

    private var isStandaloneBigEmoji: Bool {
        let trimmed = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 3, message.attachments.isEmpty, message.replyTo == nil else {
            return false
        }
        return trimmed.allSatisfy { ch in
            ch.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.properties.isEmoji })
                && !ch.isASCII
        }
    }

    private var bubbleShape: UnevenRoundedRectangle {
        let full = max(cornerRadius, 16)
        let tight: CGFloat = 6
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
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }

            if showSenderLabel && !message.isOutgoing && !message.senderName.isEmpty {
                Text(message.senderName)
                    .font(.caption2.weight(.medium))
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
                } else {
                    Spacer(minLength: 64)
                    if isHovering || showReactionPicker {
                        hoverActions
                    }
                }

                VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                    // Reply quote squircle card
                    if let reply = message.replyTo {
                        VStack(alignment: .leading, spacing: 2) {
                            Label {
                                Text(reply.senderName)
                            } icon: {
                                SolarIcon(name: .reply, size: 11)
                            }
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(reply.snippet)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    Color.white.opacity(colorScheme == .dark ? 0.16 : 0.45),
                                    lineWidth: 0.75
                                )
                        }
                    }

                    // Photo attachments
                    ForEach(message.attachments.filter { $0.kind == "image" }) { att in
                        CachedPhotoView(urlString: att.url, maxWidth: 280) {
                            onPreviewImage(att.url)
                        }
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    }

                    // Sticker attachments
                    ForEach(message.attachments.filter { $0.kind == "sticker" }) { att in
                        CachedPhotoView(urlString: att.url, maxWidth: 96) {}
                    }

                    // Text bubble or big standalone emoji
                    if !message.text.isEmpty {
                        if isStandaloneBigEmoji {
                            Text(message.text)
                                .font(.system(size: 38))
                                .padding(.vertical, 2)
                                .opacity(message.isOptimistic ? 0.7 : 1.0)
                        } else {
                            textBubble
                        }
                    }

                    // Link attachments
                    ForEach(message.attachments.filter { $0.kind == "link" }) { link in
                        if let url = URL(string: link.url) {
                            Link(destination: url) {
                                HStack(spacing: 6) {
                                    SolarIcon(name: .link, size: 13)
                                    Text(link.title ?? link.url)
                                        .lineLimit(1)
                                }
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(Color.white.opacity(colorScheme == .dark ? 0.16 : 0.42), lineWidth: 0.75)
                                }
                            }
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
                                            .font(.system(size: 12))
                                        if reaction.count > 1 {
                                            Text("\(reaction.count)")
                                                .font(.caption2.weight(.semibold))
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
                            .font(.system(size: 10.5, weight: .medium))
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
                                    Circle()
                                        .strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1)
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
                    if isHovering || showReactionPicker {
                        hoverActions
                    }
                    Spacer(minLength: 64)
                }
            }
        }
        .padding(.top, (groupPosition == .single || groupPosition == .top) ? (isCompact ? 4 : 8) : 1.5)
        .onHover { hovering in
            isHovering = hovering
            if !hovering {
                showReactionPicker = false
            }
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
            .font(.system(size: fontSize))
            .textSelection(.enabled)
            .foregroundStyle(message.isOutgoing ? outgoingTextColor : incomingTextColor)
            .padding(.horizontal, isCompact ? 12 : 14)
            .padding(.vertical, isCompact ? 7 : 9)
            .background {
                if message.isOutgoing {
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
                if message.isOutgoing {
                    bubbleShape.strokeBorder(
                        LinearGradient(
                            colors: [Color.white.opacity(0.45), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
                } else {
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
                color: message.isOutgoing
                    ? accentColor.opacity(colorScheme == .dark ? 0.24 : 0.18)
                    : Color.black.opacity(colorScheme == .dark ? 0.16 : 0.05),
                radius: message.isOutgoing ? 8 : 5,
                y: 2
            )
            .opacity(message.isOptimistic ? 0.68 : 1.0)
    }

    private var hoverActions: some View {
        HStack(spacing: 4) {
            if showReactionPicker {
                HStack(spacing: 6) {
                    ForEach(quickEmojis, id: \.self) { emoji in
                        Button {
                            onReact(emoji)
                            showReactionPicker = false
                        } label: {
                            Text(emoji)
                                .font(.system(size: 16))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .liquidGlassPill(accent: accentColor)
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            }

            HStack(spacing: 2) {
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
                    SolarIcon(name: .menuDots, size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 24)
                .help("More")

                Button(action: onReply) {
                    SolarIcon(name: .reply, size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("Reply")

                Button {
                    showReactionPicker.toggle()
                } label: {
                    SolarIcon(name: .smileCircle, size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("React")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .liquidGlassPill(accent: accentColor)
        }
        .transition(.opacity)
    }
}
