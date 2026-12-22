import AppKit
import SwiftUI

extension MessageBubbleView {
    var hoverActions: some View {
        HStack(spacing: 5) {
            if capabilities.contains(.reactions) { reactActionButton }
            if canReplyToMessage { replyActionButton }
            if !moreActions.isEmpty { moreActionButton }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: actionButtonSize)
        .animation(.easeOut(duration: 0.12), value: showHoverToolbar)
    }

    var canReplyToMessage: Bool {
        capabilities.contains(.replies) && (!capabilities.contains(.textRepliesOnly) ||
            (!message.text.isEmpty && message.attachments.isEmpty))
    }

    func hasReaction(_ emoji: String) -> Bool {
        let target = ReactionSummary.normalizeEmoji(emoji)
        return message.reactions.contains { ReactionSummary.normalizeEmoji($0.emoji) == target }
    }

    var reactionBadgePill: some View {
        let summary = ReactionSummary.summarize(message.reactions)
        let isSingle = summary.displayedEmojis.count == 1 && summary.totalCount == 1
        let isDark = colorScheme == .dark
        let pillBackground = ReactionBadgeStyle.swiftUIBackground(isDark: isDark)
        let cutoutBorder = ReactionBadgeStyle.swiftUICutoutBorder(isDark: isDark)
        let countColor = ReactionBadgeStyle.swiftUICountColor(isDark: isDark)

        return Button {
            guard capabilities.contains(.reactions) else { return }
            if let onShowReactionDetails {
                onShowReactionDetails()
            } else if message.reactions.count == 1, let only = message.reactions.first {
                onReact(only.emoji)
            } else {
                showReactionDetails.toggle()
            }
        } label: {
            HStack(spacing: 1.5) {
                ForEach(summary.displayedEmojis, id: \.self) { emoji in
                    Text(emoji)
                        .font(.system(size: ReactionBadgeStyle.emojiFontSize))
                }
                if summary.totalCount > 1 {
                    Text("\(summary.totalCount)")
                        .font(.googleSans(size: ReactionBadgeStyle.countFontSize, weight: .semibold).monospacedDigit())
                        .foregroundStyle(countColor)
                        .padding(.leading, 1.5)
                }
            }
            .padding(.horizontal, isSingle ? ReactionBadgeStyle.singleHorizontalPadding : ReactionBadgeStyle.multiHorizontalPadding)
            .frame(minWidth: isSingle ? ReactionBadgeStyle.minSingleWidth : nil, minHeight: ReactionBadgeStyle.height)
            .frame(height: ReactionBadgeStyle.height)
            .background(pillBackground, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(cutoutBorder, lineWidth: ReactionBadgeStyle.borderWidth)
            }
            .shadow(color: .black.opacity(isDark ? 0.40 : 0.14), radius: isDark ? 4 : 3, y: isDark ? 1.5 : 1)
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

    var reactionPickerBar: some View {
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
                DispatchQueue.main.async {
                    showFullEmojiPicker = true
                }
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
            .help(l10n.insertEmoji)
            .accessibilityLabel(l10n.insertEmoji)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .fixedSize(horizontal: true, vertical: false)
        .messengerFloatingPanel(Capsule(), shadowRadius: 12, shadowY: 4)
        .onHover { isHoveringReactionBar = $0 }
    }

    var actionButtonBackground: Color {
        colorScheme == .dark ? Color(white: 0.25) : Color(white: 0.90)
    }

    var contextActions: [AppMenuAction] {
        var actions = moreActions
        if canReplyToMessage {
            actions.append(AppMenuAction(title: l10n.reply, icon: .reply, action: onReply))
        }
        if capabilities.contains(.reactions) {
            actions.append(AppMenuAction(title: l10n.react, icon: .smileCircle, children: quickEmojis.map { emoji in
                AppMenuAction(title: emoji, icon: .smileCircle) { onReact(emoji) }
            }))
        }
        return actions
    }

    var moreActions: [AppMenuAction] {
        var actions = basicActions
        if !message.isOptimistic && message.deliveryStatus != "sending" && !message.id.hasPrefix("failed_") && !message.id.hasPrefix("uncertain_") {
            if message.isOutgoing {
                if let onEdit, message.attachments.isEmpty {
                    actions.append(AppMenuAction(title: l10n.editMessage, icon: .penNewSquare, action: onEdit))
                }
                if let onUnsend {
                    actions.append(AppMenuAction(title: l10n.unsend, icon: .trash, destructive: true, action: onUnsend))
                }
            }
            if message.canForward, let onForward {
                actions.append(AppMenuAction(title: l10n.forwardMessage, icon: .arrowToTopRight, action: onForward))
            }
        }
        return actions
    }

    var basicActions: [AppMenuAction] {
        var actions: [AppMenuAction] = []
        if !message.text.isEmpty {
            actions.append(AppMenuAction(title: l10n.copyText, icon: .clipboardCopy) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            })
        }
        return actions
    }

    var moreActionButton: some View {
        GeometryReader { geometry in
            Button {
                let frame = geometry.frame(in: .global)
                let menuWidth: CGFloat = 184
                let anchorX = message.isOutgoing ? (frame.maxX - menuWidth) : frame.minX
                actionMenu.show(at: CGPoint(x: anchorX, y: frame.maxY + 4), actions: moreActions, ownerMessageID: message.id, width: menuWidth)
            } label: {
                SolarIcon(name: .menuDots, size: 15)
                    .foregroundStyle(.primary.opacity(0.88))
                    .frame(width: actionButtonSize, height: actionButtonSize)
                    .background(actionButtonBackground, in: Circle())
                    .contentShape(Circle())
                }
            .buttonStyle(.plain)
            .help(l10n.more)
            .accessibilityLabel(l10n.more)
        }
        .frame(width: actionButtonSize, height: actionButtonSize)
    }

    var replyActionButton: some View {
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

    var reactionBarHorizontalShift: CGFloat {
        guard containerWidth > 0, reactButtonMidXInContainer > 0 else { return 0 }
        let estimatedHalfWidth: CGFloat = 148
        let margin: CGFloat = 8
        let leftEdge = reactButtonMidXInContainer - estimatedHalfWidth
        let rightEdge = reactButtonMidXInContainer + estimatedHalfWidth
        if leftEdge < margin {
            return margin - leftEdge
        }
        if rightEdge > containerWidth - margin {
            return (containerWidth - margin) - rightEdge
        }
        return 0
    }

    var reactActionButton: some View {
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
        .onGeometryChange(for: CGFloat.self) { geo in
            geo.frame(in: .named("chat_container")).midX
        } action: { midX in
            reactButtonMidXInContainer = midX
        }
        .overlay(alignment: .top) {
            if showReactionPicker {
                reactionPickerBar
                    .offset(x: reactionBarHorizontalShift, y: -56)
                    .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: showReactionPicker)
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

    func installReactionDismissMonitor() {
        removeReactionDismissMonitor()
        reactionDismissMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 && showReactionPicker {
                    DispatchQueue.main.async {
                        showReactionPicker = false
                    }
                    return nil
                }
                return event
            }
            if showReactionPicker && !isHoveringReactionBar {
                DispatchQueue.main.async {
                    showReactionPicker = false
                }
            }
            return event
        }
    }

    func removeReactionDismissMonitor() {
        if let monitor = reactionDismissMonitor {
            NSEvent.removeMonitor(monitor)
            reactionDismissMonitor = nil
        }
    }
}
