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
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .liquidGlassPill(accent: accentColor)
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
                            Label(reply.senderName, systemImage: "arrowshape.turn.up.left.fill")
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
                                    Image(systemName: "link")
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
                        Button("Copy Text", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.text, forType: .string)
                        }
                    }
                    Button("Reply", systemImage: "arrowshape.turn.up.left", action: onReply)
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

    private var textBubble: some View {
        Text(message.text)
            .font(.system(size: fontSize))
            .textSelection(.enabled)
            .foregroundStyle(message.isOutgoing ? Color.white : Color.primary)
            .padding(.horizontal, isCompact ? 12 : 14)
            .padding(.vertical, isCompact ? 7 : 9)
            .background {
                if message.isOutgoing {
                    bubbleShape
                        .fill(
                            LinearGradient(
                                colors: [
                                    accentColor.opacity(0.92),
                                    accentColor
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                } else {
                    ZStack {
                        bubbleShape.fill(.thinMaterial)
                        bubbleShape.fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.025))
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
                Button {
                    showReactionPicker.toggle()
                } label: {
                    Image(systemName: "face.smiling")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("React")

                Button(action: onReply) {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("Reply")
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .liquidGlassPill(accent: accentColor)
        }
        .transition(.opacity)
    }
}
