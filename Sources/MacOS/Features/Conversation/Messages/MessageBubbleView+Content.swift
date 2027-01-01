import AppKit
import SwiftUI

extension MessageBubbleView {
    func replyPreview(_ reply: ReplyPreview) -> some View {
        Button {
            if let targetID = reply.targetID, !targetID.isEmpty {
                onNavigateToReply?(targetID, reply.snippet == "[Message unsent]")
            }
        } label: {
            VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 4) {
                HStack(spacing: 4) {
                    SolarIcon(name: .reply, size: 13)
                    Text(reply.senderName == "You" ? l10n.yourself : (reply.senderName.isEmpty ? l10n.messageWord : reply.senderName))
                        .font(.googleSans(size: 12, weight: .regular))
                        .lineLimit(1)
                }
                .foregroundStyle(.primary)

                if let attachment = reply.attachment, let size = reply.mediaSize(maxWidth: 112) {
                    ReplyMediaThumbnail(attachment: attachment, size: size)
                } else {
                    MessageAttributedTextView(
                        text: replyPreviewText(reply.snippet),
                        fontSize: 13,
                        weight: .regular,
                        textColor: .secondaryLabelColor,
                        isSelectable: false,
                        maxLines: 2
                    )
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
                            .fill(Color(.sRGB, white: colorScheme == .dark ? 0.22 : 0.93, opacity: 1))
                            .padding(.bottom, -replyOverlap)
                        }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reply.targetID?.isEmpty != false)
        .accessibilityHint(l10n.chat.goToOriginalMessage)
    }

    func replyPreviewText(_ snippet: String) -> String {
        switch snippet {
        case "[Photo]": l10n.chat.mediaPhoto
        case "[Sticker]": l10n.chat.mediaSticker
        case "[Video]": l10n.chat.mediaVideo
        case "[GIF]": "GIF"
        case "[Audio]", "[Voice]": l10n.chat.mediaAudio
        case "[File]": l10n.chat.mediaFile
        case "[Message unsent]": l10n.chat.mediaUnsent
        case "": l10n.chat.quoteUnavailable
        default: snippet
        }
    }


    func pollCard(_ poll: PollContent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                SolarIcon(name: .chatRoundDots, size: 13)
                Text(poll.question.isEmpty ? message.text : poll.question)
                    .font(.googleSans(size: 13, weight: .semibold))
                    .multilineTextAlignment(.leading)
            }
            ForEach(poll.options) { option in
                Button {
                    onVotePoll?(option)
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 4) {
                                Text(option.text)
                                    .font(.googleSans(size: 12.5, weight: option.voted ? .semibold : .regular))
                                    .multilineTextAlignment(.leading)
                                if option.voted {
                                    Text("\u{2713}")
                                        .font(.googleSans(size: 11, weight: .bold))
                                        .foregroundStyle(accentColor)
                                }
                            }
                            GeometryReader { geo in
                                let total = poll.options.reduce(0) { $0 + $1.voteCount }
                                let fraction = total > 0 ? CGFloat(option.voteCount) / CGFloat(total) : 0
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .foregroundStyle(Color.primary.opacity(0.08))
                                    RoundedRectangle(cornerRadius: 3)
                                        .foregroundStyle(option.voted ? accentColor.opacity(0.55) : Color.primary.opacity(0.25))
                                        .frame(width: geo.size.width * fraction)
                                }
                            }
                            .frame(height: 5)
                        }
                        if option.voteCount > 0 {
                            Text("\(option.voteCount)")
                                .font(.googleSans(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        option.voted
                            ? accentColor.opacity(colorScheme == .dark ? 0.22 : 0.12)
                            : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: min(300, maxBubbleWidth), alignment: .leading)
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .opacity(message.isOptimistic ? 0.7 : 1.0)
    }

    var messageBodyContent: some View {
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
                .overlay {
                    if message.deliveryStatus?.lowercased() == "sending" || (message.isOptimistic && message.deliveryStatus == nil) {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.black.opacity(0.32))
                            .overlay {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            }
                            .allowsHitTesting(false)
                    }
                }
                .shadow(color: chatMoving ? .clear : .black.opacity(0.12), radius: chatMoving ? 0 : 8, y: chatMoving ? 0 : 3)
            }

            ForEach(grouped.stickers) { attachment in
                AnimatedStickerView(
                    urlString: attachment.url,
                    maxWidth: 96,
                    maxHeight: 112,
                    ratio: attachment.aspectRatio.map { CGFloat($0) },
                    cornerRadius: 0,
                    playOnlyOnHover: false,
                    pauseDuration: 0.5,
                    isPaused: chatMoving,
                    spriteURL: attachment.playableURL,
                    totalFrames: attachment.totalFrames,
                    frameDurationMs: attachment.durationMs
                ) {}
                .opacity((message.deliveryStatus?.lowercased() == "sending" || (message.isOptimistic && message.deliveryStatus == nil)) ? 0.72 : 1.0)
                .overlay {
                    if message.deliveryStatus?.lowercased() == "sending" || (message.isOptimistic && message.deliveryStatus == nil) {
                        ProgressView()
                            .controlSize(.small)
                            .allowsHitTesting(false)
                    }
                }
            }

            if message.isEffectivelyUnsent {
                unsentBubble
            } else if let poll = message.poll {
                pollCard(poll)
            }

            if !message.isEffectivelyUnsent, message.poll == nil, LinkPreviewTextPresentation.visibleText(message.text, attachments: message.attachments, hideMatchingURL: hideMatchingLinkText) != nil {
                if message.isStandaloneBigEmoji {
                    let chars = Array(message.text.trimmingCharacters(in: .whitespacesAndNewlines)).map(String.init)
                    HStack(spacing: 2) {
                        ForEach(chars.indices, id: \.self) { index in
                            MetaEmojiView(emoji: chars[index], size: 42)
                        }
                    }
                    .padding(.vertical, 2)
                    .opacity(message.isOptimistic ? 0.7 : 1.0)
                } else {
                    textBubble
                }
            }

            ForEach(grouped.files) { file in
                if file.kind == "video" {
                    VideoPreviewBubble(attachment: file, maxWidth: min(280, maxBubbleWidth)) {
                        onPreviewImage(file.url)
                    }
                } else if file.kind == "zalo_contact" {
                    ZaloContactCardView(attachment: file, onPreviewQR: { url in
                        onPreviewImage(url)
                    })
                } else if file.kind == "zalo_call" {
                    ZaloCallCardView(attachment: file, isOutgoing: message.isOutgoing,
                                     chatBackground: themeChatBackground, accent: accentColor)
                } else if file.kind == "file" && isZaloReactionStyle {
                    ZaloFileCardView(
                        attachment: file,
                        isOutgoing: message.isOutgoing,
                        timestampText: FastTextMessageCellView.shortTimeText(for: message),
                        maxWidth: min(300, maxBubbleWidth),
                        onOpen: { onOpenAttachment(file) }
                    )
                } else {
                let pillLabel = HStack(spacing: 6) {
                    SolarIcon(name: file.kind == "video" ? .videoCamera : .fileSend, size: 13)
                    Text(file.title ?? l10n.attachmentLabel)
                        .lineLimit(1)
                }
                .font(.googleSans(size: 12, weight: .medium))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(
                    Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )

                if file.url.hasPrefix("messengernative-media://") {
                    Button { onOpenAttachment(file) } label: {
                        pillLabel
                    }
                    .buttonStyle(.plain)
                } else if let url = URL(string: file.url) {
                    Link(destination: url) {
                        pillLabel
                    }
                }
                }
            }

            ForEach(grouped.links) { link in
                if link.kind == "location" {
                    ZaloLocationCardView(attachment: link, maxWidth: min(280, maxBubbleWidth))
                } else if link.kind == "board" || (link.playableURL?.contains("zinst-stc.zadn.vn") == true) {
                    ZaloBoardCardView(attachment: link, maxWidth: min(280, maxBubbleWidth))
                } else if link.compact == true {
                    ZaloCompactLinkCard(attachment: link, width: min(280, maxBubbleWidth))
                } else {
                    LinkPreviewCard(attachment: link, maxWidth: min(280, maxBubbleWidth))
                }
            }
        }
    }

    func partitionAttachments(_ attachments: [MessageAttachment]) -> (images: [MessageAttachment], stickers: [MessageAttachment], files: [MessageAttachment], links: [MessageAttachment]) {
        guard !attachments.isEmpty else { return ([], [], [], []) }
        var images: [MessageAttachment] = []
        var stickers: [MessageAttachment] = []
        var files: [MessageAttachment] = []
        var links: [MessageAttachment] = []
        for item in attachments {
            switch item.kind {
            case "image": images.append(item)
            case "sticker": stickers.append(item)
            case "file", "video", "audio", "zalo_contact", "zalo_call": files.append(item)
            case "link", "location", "board": links.append(item)
            default: break
            }
        }
        return (images, stickers, files, links)
    }

    var incomingBubbleColor: Color {
        themeIncoming ?? Color(.sRGB, white: colorScheme == .dark ? 0.30 : 0.91, opacity: 1)
    }

    var unsentBubble: some View {
        let sender = message.senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let labelText = message.isOutgoing || sender.isEmpty
            ? l10n.chat.messageUnsentByYou
            : l10n.chat.messageUnsentBySender(sender)
        return Text(labelText)
            .font(.googleSans(size: fontSize, weight: .regular))
            .italic()
            .foregroundStyle(message.isOutgoing ? Color.white.opacity(0.75) : Color.secondary)
            .padding(.horizontal, isCompact ? 12 : 14)
            .padding(.vertical, isCompact ? 7 : 9)
            .background {
                if message.isOutgoing {
                    bubbleShape.fill(accentColor.opacity(0.55))
                } else {
                    bubbleShape.fill(incomingBubbleColor.opacity(0.75))
                }
            }
            .overlay {
                bubbleShape.strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08), lineWidth: 0.75)
            }
    }

    var textBubble: some View {
        let resolvedTextColor = message.isOutgoing ? (themeOutgoingText ?? .white) : (themeIncomingText ?? .primary)
        let resolvedLinkColor = message.isOutgoing ? (themeOutgoingText ?? .white) : (themeIncomingText ?? accentColor)
        return VStack(alignment: .leading, spacing: 3) {
            MessageAttributedTextView(
                text: message.text,
                fontSize: fontSize,
                weight: .regular,
                textColor: NSColor(resolvedTextColor),
                mentions: message.mentions,
                isOutgoing: message.isOutgoing,
                includeLinks: true,
                mentionLinkScheme: capabilities.contains(.outboxResolution) ? "zalo-mention" : nil,
                searchQuery: zaloSearchQuery,
                linkColor: NSColor(resolvedLinkColor),
                mentionColor: NSColor(resolvedTextColor),
                isSelectable: true
            )
            if isZaloReactionStyle && (groupPosition == .single || groupPosition == .bottom) {
                let shortTime = FastTextMessageCellView.shortTimeText(for: message)
                if !shortTime.isEmpty {
                    Text(shortTime)
                        .font(.googleSans(size: 11))
                        .foregroundStyle(message.isOutgoing ? Color.white.opacity(0.72) : Color.secondary)
                }
            }
        }
            .opacity(message.isOptimistic ? 0.68 : 1)
            .padding(.horizontal, isCompact ? 12 : 14)
            .padding(.vertical, isCompact ? 7 : 9)
            .onGeometryChange(for: CGFloat.self) { geometry in
                message.replyTo != nil && message.attachments.isEmpty ? min(geometry.size.height / 2, 18) : 0
            } action: { height in
                replyOverlap = height
            }
            .background {
                if message.isOutgoing && themeGradient.count >= 2 {
                    bubbleShape.fill(LinearGradient(colors: themeGradient, startPoint: .leading, endPoint: .trailing))
                } else {
                    bubbleShape.fill(message.isOutgoing ? accentColor : incomingBubbleColor)
                }
            }
    }
}


/// The enclosing reply button owns clicks on the thumbnail.
struct ReplyMediaThumbnail: View {
    let attachment: MessageAttachment
    let size: CGSize
    var animate = true
    @State private var loaded = false
    @State private var failed = false

    var body: some View {
        Group {
            if loaded && attachment.kind == "sticker" && animate {
                AnimatedStickerView(urlString: attachment.url, maxWidth: size.width,
                                    ratio: attachment.aspectRatio.map { CGFloat($0) }, cornerRadius: 0,
                                    spriteURL: attachment.playableURL, totalFrames: attachment.totalFrames,
                                    onTap: {})
            } else if loaded {
                CachedPhotoView(urlString: attachment.url, maxWidth: size.width, cornerRadius: attachment.kind == "sticker" ? 0 : 8,
                                fixedFrame: size, onTap: {})
            } else if failed {
                Image(systemName: attachment.kind == "sticker" ? "face.smiling" : "photo")
                    .foregroundStyle(.secondary)
            } else {
                Color.clear
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .allowsHitTesting(false)
        .task(id: attachment.url) {
            loaded = false
            failed = false
            let image = await NativeMediaCache.shared.loadImage(from: attachment.url, maxPixelSize: max(size.width, size.height) * 2)
            guard !Task.isCancelled else { return }
            loaded = image != nil
            failed = image == nil
        }
    }
}
