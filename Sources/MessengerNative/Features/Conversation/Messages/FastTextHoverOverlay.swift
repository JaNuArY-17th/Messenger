import AppKit
import SwiftUI

@MainActor @Observable
final class FastTextHoverController {
    var activeMessageID: String?
    var isHoveringBubble = false
    var showTimestamp = false
    var showReactionPicker = false
    var showFullEmojiPicker = false
    var isHoveringOverlay = false
    var isHoveringReactionBar = false

    @ObservationIgnored private var timestampTask: Task<Void, Never>?

    var isInteractiveOpen: Bool {
        showReactionPicker || showFullEmojiPicker || isHoveringOverlay
    }

    func activate(messageID: String) {
        if activeMessageID != messageID {
            timestampTask?.cancel()
            timestampTask = nil
            isHoveringBubble = false
            showTimestamp = false
            showReactionPicker = false
            showFullEmojiPicker = false
            isHoveringReactionBar = false
        }
        activeMessageID = messageID
    }

    /// Timestamp only starts its 0.5s delay when the pointer is directly over the message bubble.
    func setHoveringBubble(_ hovering: Bool) {
        guard isHoveringBubble != hovering else { return }
        isHoveringBubble = hovering
        timestampTask?.cancel()
        timestampTask = nil
        if !hovering {
            showTimestamp = false
            return
        }
        guard let targetID = activeMessageID else { return }
        timestampTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, self.activeMessageID == targetID, self.isHoveringBubble else { return }
            withAnimation(.easeOut(duration: 0.14)) {
                self.showTimestamp = true
            }
        }
    }

    func deactivate() {
        timestampTask?.cancel()
        timestampTask = nil
        activeMessageID = nil
        isHoveringBubble = false
        showTimestamp = false
        showReactionPicker = false
        showFullEmojiPicker = false
        isHoveringOverlay = false
        isHoveringReactionBar = false
    }
}

/// Floating hover toolbar + delayed timestamp rendered next to a `FastTextMessageCellView`
/// without mutating or replacing the underlying message bubble frame.
struct FastTextHoverOverlay: View {
    let message: Message
    let config: ChatTableRenderConfig
    let actions: ChatTableActions
    let actionMenu: AppActionMenuController
    @Bindable var controller: FastTextHoverController
    var containerWidth: CGFloat = 0
    var overlayOriginX: CGFloat = 0
    let onHoveringOverlay: (Bool) -> Void

    @State private var hoveredEmoji: String?
    @State private var dismissMonitor: Any?
    @State private var reactButtonMidXInOverlay: CGFloat = 0
    private let quickEmojis = ["❤️", "😆", "😮", "😢", "😠", "👍"]

    private var reactionBarHorizontalShift: CGFloat {
        guard containerWidth > 0, reactButtonMidXInOverlay > 0 else { return 0 }
        let centerInContainer = overlayOriginX + reactButtonMidXInOverlay
        let estimatedHalfWidth: CGFloat = 148
        let margin: CGFloat = 8
        let leftEdge = centerInContainer - estimatedHalfWidth
        let rightEdge = centerInContainer + estimatedHalfWidth
        if leftEdge < margin {
            return margin - leftEdge
        }
        if rightEdge > containerWidth - margin {
            return (containerWidth - margin) - rightEdge
        }
        return 0
    }

    private var actionButtonSize: CGFloat { config.isCompact ? 30 : 34 }
    private var buttonBg: Color { config.colorScheme == .dark ? Color(white: 0.25) : Color(white: 0.90) }
    private var canReply: Bool {
        config.capabilities.contains(.replies) && (!config.capabilities.contains(.textRepliesOnly) || (!message.text.isEmpty && message.attachments.isEmpty))
    }

    private var moreActions: [AppMenuAction] {
        var list: [AppMenuAction] = []
        if !message.text.isEmpty {
            list.append(AppMenuAction(title: actions.l10n.copyText, icon: .clipboardCopy) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            })
        }
        if !message.isOptimistic && message.deliveryStatus != "sending" && !message.id.hasPrefix("failed_") && !message.id.hasPrefix("uncertain_") {
            if message.isOutgoing {
                if config.capabilities.contains(.editing) && !message.text.isEmpty {
                    list.append(AppMenuAction(title: actions.l10n.editMessage, icon: .penNewSquare) { actions.onEdit(message) })
                }
                if config.capabilities.contains(.unsending) {
                    list.append(AppMenuAction(title: actions.l10n.unsend, icon: .trash, destructive: true) { actions.onUnsend(message) })
                }
            }
            if config.capabilities.contains(.forwarding) && message.canForward {
                list.append(AppMenuAction(title: actions.l10n.forwardMessage, icon: .arrowToTopRight) { actions.onForward(message) })
            }
        }
        return list
    }

    var body: some View {
        ZStack(alignment: message.isOutgoing ? .bottomTrailing : .bottomLeading) {
            Color.clear
            HStack(spacing: 5) {
                if config.capabilities.contains(.reactions) {
                    Button {
                        controller.showReactionPicker.toggle()
                    } label: {
                        SolarIcon(name: .smileCircle, size: 17)
                            .foregroundStyle(.primary.opacity(0.88))
                            .frame(width: actionButtonSize, height: actionButtonSize)
                            .background(buttonBg, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(actions.l10n.react)
                    .onGeometryChange(for: CGFloat.self) { geo in
                        geo.frame(in: .named("fast_hover_overlay")).midX
                    } action: { midX in
                        reactButtonMidXInOverlay = midX
                    }
                    .overlay(alignment: .top) {
                        if controller.showReactionPicker {
                            reactionPickerBar
                                .offset(x: reactionBarHorizontalShift, y: -54)
                                .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
                        }
                    }
                }
                if canReply {
                    Button { actions.onReply(message) } label: {
                        SolarIcon(name: .reply, size: 16.5)
                            .foregroundStyle(.primary.opacity(0.88))
                            .frame(width: actionButtonSize, height: actionButtonSize)
                            .background(buttonBg, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help(actions.l10n.reply)
                }
                if !moreActions.isEmpty {
                    GeometryReader { geo in
                        Button {
                            let frame = geo.frame(in: .global)
                            let menuWidth: CGFloat = 184
                            let anchorX = message.isOutgoing ? (frame.maxX - menuWidth) : frame.minX
                            actionMenu.show(at: CGPoint(x: anchorX, y: frame.maxY + 4), actions: moreActions, ownerMessageID: message.id, width: menuWidth)
                        } label: {
                            SolarIcon(name: .menuDots, size: 15)
                                .foregroundStyle(.primary.opacity(0.88))
                                .frame(width: actionButtonSize, height: actionButtonSize)
                                .background(buttonBg, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help(actions.l10n.more)
                    }
                    .frame(width: actionButtonSize, height: actionButtonSize)
                }
            }
            .fixedSize()
            .popover(isPresented: $controller.showFullEmojiPicker, arrowEdge: .top) {
                EmojiPickerView { emoji in
                    actions.onReact(message, emoji)
                    controller.showFullEmojiPicker = false
                }
            }
            .overlay(alignment: message.isOutgoing ? .trailing : .leading) {
                if controller.showTimestamp,
                   let ts = MessageBubbleView.formatHoverTimestamp(
                       timestampMs: message.timestampMs,
                       fallbackText: message.timestampText,
                       isVietnamese: config.isVietnamese
                   ),
                   !ts.isEmpty {
                    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
                    Text(ts)
                        .font(.googleSans(size: 11, weight: .medium))
                        .foregroundStyle(
                            config.liquidGlassEnabled
                                ? Color.primary.opacity(0.92)
                                : (config.colorScheme == .dark ? Color.white.opacity(0.92) : Color.primary.opacity(0.88))
                        )
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .frame(height: ceil(config.fontSize * 1.25) + (config.isCompact ? 14 : 18))
                        .messengerFloatingPanel(
                            shape,
                            shadowRadius: config.liquidGlassEnabled ? 6 : 3,
                            shadowY: 1
                        )
                        .fixedSize()
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .onHover { hovering in
                controller.isHoveringOverlay = hovering
                if hovering {
                    controller.setHoveringBubble(false)
                }
                onHoveringOverlay(hovering)
            }
            .padding(.bottom, 6)
        }
        .coordinateSpace(name: "fast_hover_overlay")
        .environment(\.colorScheme, config.colorScheme)
        .environment(\.liquidGlassEnabled, config.liquidGlassEnabled)
        .onChange(of: controller.showReactionPicker) { _, open in
            if open { installDismissMonitor() } else { removeDismissMonitor() }
        }
        .onDisappear { removeDismissMonitor() }
    }

    private func installDismissMonitor() {
        removeDismissMonitor()
        dismissMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 && controller.showReactionPicker {
                    DispatchQueue.main.async {
                        controller.showReactionPicker = false
                    }
                    return nil
                }
                return event
            }
            if controller.showReactionPicker && !controller.isHoveringReactionBar {
                DispatchQueue.main.async {
                    controller.showReactionPicker = false
                }
            }
            return event
        }
    }

    private func removeDismissMonitor() {
        if let monitor = dismissMonitor {
            NSEvent.removeMonitor(monitor)
            dismissMonitor = nil
        }
    }

    private var reactionPickerBar: some View {
        HStack(spacing: 2) {
            ForEach(quickEmojis, id: \.self) { emoji in
                Button {
                    actions.onReact(message, emoji)
                    controller.showReactionPicker = false
                } label: {
                    Text(emoji)
                        .font(.system(size: 24))
                        .scaleEffect(hoveredEmoji == emoji ? 1.2 : 1.0)
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.plain)
                .onHover { hoveredEmoji = $0 ? emoji : (hoveredEmoji == emoji ? nil : hoveredEmoji) }
            }
            Button {
                controller.showReactionPicker = false
                DispatchQueue.main.async {
                    controller.showFullEmojiPicker = true
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.primary.opacity(config.colorScheme == .dark ? 0.14 : 0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .fixedSize()
        .messengerFloatingPanel(Capsule(), shadowRadius: 12, shadowY: 4)
        .onHover { controller.isHoveringReactionBar = $0 }
    }
}
