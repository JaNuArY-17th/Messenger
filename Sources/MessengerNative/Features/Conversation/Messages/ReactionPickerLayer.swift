import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class ReactionPickerController {
    static let standardEmojis = ["❤️", "😆", "😮", "😢", "😠", "👍"]
    static let zaloEmojis = ["❤️", "👍", "😂", "😮", "😢", "😡"]

    var presentation: Presentation?

    struct Presentation {
        let ownerMessageID: String
        let anchorFrameInGlobal: CGRect
        let selectedEmojis: Set<String>
        let insertEmojiLabel: String
        let emojis: [String]
        let showFullPickerButton: Bool
        let onReact: (String) -> Void
        let onOpenFullPicker: () -> Void
    }

    func toggle(
        ownerMessageID: String,
        anchorFrameInGlobal: CGRect,
        selectedEmojis: Set<String>,
        insertEmojiLabel: String,
        emojis: [String] = ReactionPickerController.standardEmojis,
        showFullPickerButton: Bool = true,
        onReact: @escaping (String) -> Void,
        onOpenFullPicker: @escaping () -> Void
    ) {
        if presentation?.ownerMessageID == ownerMessageID {
            presentation = nil
            return
        }
        presentation = Presentation(
            ownerMessageID: ownerMessageID,
            anchorFrameInGlobal: anchorFrameInGlobal,
            selectedEmojis: selectedEmojis,
            insertEmojiLabel: insertEmojiLabel,
            emojis: emojis,
            showFullPickerButton: showFullPickerButton,
            onReact: onReact,
            onOpenFullPicker: onOpenFullPicker
        )
    }

    func dismiss() {
        presentation = nil
    }
}

/// Window-level overlay that renders the quick-reaction bar above all message rows and toolbars.
struct ReactionPickerLayer: View {
    let controller: ReactionPickerController
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredEmoji: String?
    @State private var pickerSize: CGSize = CGSize(width: 292, height: 48)
    @State private var pickerGlobalFrame: CGRect = .zero
    @State private var monitor: Any?

    var body: some View {
        GeometryReader { geometry in
            if let presentation = controller.presentation {
                let containerFrame = geometry.frame(in: .global)
                let margin: CGFloat = 8
                let maxX = max(margin, geometry.size.width - pickerSize.width - margin)
                let x = min(
                    max(presentation.anchorFrameInGlobal.midX - containerFrame.minX - pickerSize.width / 2, margin),
                    maxX
                )
                let preferredY = (presentation.anchorFrameInGlobal.minY - containerFrame.minY) - pickerSize.height - 8
                let fallbackY = (presentation.anchorFrameInGlobal.maxY - containerFrame.minY) + 8
                let maxY = max(margin, geometry.size.height - pickerSize.height - margin)
                let y = preferredY >= margin ? min(preferredY, maxY) : min(fallbackY, maxY)

                ZStack(alignment: .topLeading) {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { controller.dismiss() }

                    reactionPickerBar(for: presentation)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { pickerSize = $0 }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                            pickerGlobalFrame = $0
                            OverlayOcclusionRegistry.shared.setPanelFrame($0, id: "reactionPicker")
                        }
                        .offset(x: x, y: y)
                        .transition(.scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
                }
                .onAppear { installMonitor() }
                .onDisappear {
                    removeMonitor()
                    hoveredEmoji = nil
                    pickerGlobalFrame = .zero
                    OverlayOcclusionRegistry.shared.setPanelFrame(nil, id: "reactionPicker")
                }
            }
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: controller.presentation?.ownerMessageID)
    }

    @ViewBuilder
    private func reactionPickerBar(for presentation: ReactionPickerController.Presentation) -> some View {
        HStack(spacing: 2) {
            ForEach(presentation.emojis, id: \.self) { emoji in
                let isSelected = presentation.selectedEmojis.contains(ReactionSummary.normalizeEmoji(emoji))
                let isHovered = hoveredEmoji == emoji
                Button {
                    controller.dismiss()
                    presentation.onReact(emoji)
                } label: {
                    MetaEmojiView(emoji: emoji, size: 28)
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
                            hoveredEmoji = emoji
                        } else if hoveredEmoji == emoji {
                            hoveredEmoji = nil
                        }
                    }
                }
            }

            if presentation.showFullPickerButton {
                Button {
                    controller.dismiss()
                    DispatchQueue.main.async {
                        presentation.onOpenFullPicker()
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
                .help(presentation.insertEmojiLabel)
                .accessibilityLabel(presentation.insertEmojiLabel)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .fixedSize()
        .messengerFloatingPanel(Capsule(), shadowRadius: 12, shadowY: 4)
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { event in
            if event.type == .keyDown {
                guard event.keyCode == 53 else { return event }
                controller.dismiss()
                return nil
            }
            if event.type == .leftMouseDown, let window = event.window, let contentView = window.contentView {
                let pointInWindow = event.locationInWindow
                let topLeftPoint = CGPoint(x: pointInWindow.x, y: contentView.bounds.height - pointInWindow.y)
                if pickerGlobalFrame != .zero && pickerGlobalFrame.contains(topLeftPoint) {
                    return event
                }
            }
            controller.dismiss()
            return event
        }
    }

    private func removeMonitor() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
