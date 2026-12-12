import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var composerHeight: CGFloat = 30
    @State private var isEmojiPickerPresented = false

    private let composerRowHeight: CGFloat = 36

    private var accent: Color {
        store.activeChatTheme?.resolvedAccentColor ?? store.accentTheme.color
    }

    private var quickReactionEmoji: String? {
        guard let emoji = store.activeChatTheme?.quickReactionEmoji?.trimmingCharacters(in: .whitespacesAndNewlines),
              !emoji.isEmpty else { return nil }
        return emoji
    }

    var body: some View {
        VStack(spacing: 8) {
            if let error = store.fileSendErrorMessage {
                Text(error)
                    .font(.googleSans(size: 12, weight: .medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
            }

            // Floating Liquid Glass Reply Banner (14pt squircle)
            if let reply = store.replyingToMessage {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(accent)
                        .frame(width: 3, height: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Replying to \(reply.isOutgoing ? "yourself" : (reply.senderName.isEmpty ? "message" : reply.senderName))")
                            .font(.googleSans(size: 12, weight: .semibold))
                        Text(reply.text.isEmpty ? "Attachment" : reply.text)
                            .font(.googleSans(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        store.cancelReply()
                    } label: {
                        SolarIcon(name: .closeCircle, size: 15)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel Reply (Esc)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .liquidGlassSurface(cornerRadius: 14, tint: accent, shadowRadius: 8, shadowY: 3)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Web-Matched Liquid Glass Composer Bar
            HStack(alignment: .bottom, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        pickAndSendFile()
                    } label: {
                        SolarIcon(name: .addCircle, size: 19)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help("Đính kèm tệp")
                    .disabled(store.isSendingFile)

                    Button {
                        pickAndSendFile()
                    } label: {
                        SolarIcon(name: .gallery, size: 17)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help("Gửi ảnh")
                    .disabled(store.isSendingFile)
                }
                .frame(height: composerRowHeight)

                // Native macOS text input (full Telex/VNI IME + Enter to send + Shift+Enter newline + auto-focus)
                ZStack(alignment: .leading) {
                    if store.currentDraft.isEmpty {
                        Text("Tin nhắn")
                            .font(.googleSans(size: 13.5, weight: .regular))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 6)
                            .allowsHitTesting(false)
                    }

                    NativeComposerTextView(
                        text: Binding(
                            get: { store.currentDraft },
                            set: { store.currentDraft = $0 }
                        ),
                        dynamicHeight: $composerHeight,
                        placeholder: "Tin nhắn",
                        focusTrigger: store.composerFocusTrigger,
                        onSubmit: {
                            store.sendCurrentDraft()
                        },
                        onCancel: {
                            if store.replyingToMessage != nil {
                                store.cancelReply()
                            }
                        },
                        onPasteImage: { data in
                            store.sendFile(data: data, filename: "pasted-\(Int(Date().timeIntervalSince1970)).png", mimeType: "image/png")
                        }
                    )
                    .frame(height: composerHeight)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .padding(.trailing, 34)
                .frame(minHeight: composerRowHeight)
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        isEmojiPickerPresented.toggle()
                    } label: {
                        SolarIcon(name: .smileCircle, size: 19)
                            .foregroundStyle(accent)
                            .frame(width: composerRowHeight, height: composerRowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Insert emoji")
                    .accessibilityLabel("Insert emoji")
                    .popover(isPresented: $isEmojiPickerPresented, arrowEdge: .bottom) {
                        emojiPicker
                    }
                }
                .liquidGlassInputContainer(cornerRadius: 18, accent: accent)

                // Send or Quick Reaction button
                if store.currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        store.sendQuickReaction()
                    } label: {
                        if let emoji = quickReactionEmoji {
                            Text(emoji)
                                .font(.googleSans(size: 20, weight: .regular))
                        } else {
                            SolarIcon(name: .like, size: 19)
                                .foregroundStyle(accent)
                        }
                    }
                    .buttonStyle(.plain)
                    .help("Gửi cảm xúc nhanh")
                    .frame(width: composerRowHeight, height: composerRowHeight)
                } else {
                    Button {
                        store.sendCurrentDraft()
                    } label: {
                        SolarIcon(name: .send, size: 21)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help("Gửi (Return)")
                    .frame(width: composerRowHeight, height: composerRowHeight)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(liquidGlassEnabled ? AnyShapeStyle(.ultraThinMaterial) : AnyShapeStyle(Color.clear))
            .overlay(alignment: .top) {
                if liquidGlassEnabled {
                    Rectangle()
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 0.5)
                }
            }
        }
        .animation(.easeOut(duration: 0.18), value: store.replyingToMessage?.id)
    }

    private var emojiPicker: some View {
        EmojiPickerView { emoji in
            store.currentDraft += emoji
        }
    }

    private func pickAndSendFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image, .pdf, .data]
        if panel.runModal() == .OK, let url = panel.url {
            store.sendFile(at: url)
        }
    }
}

/// Native AppKit NSTextView for rock-solid Vietnamese IME, Shift+Enter newlines, Return to send, and image paste.
struct NativeComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var dynamicHeight: CGFloat
    let placeholder: String
    let focusTrigger: Int
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onPasteImage: (Data) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = NSFont(name: "GoogleSansText-Regular", size: 13.5) ?? .systemFont(ofSize: 13.5)
        textView.textContainerInset = NSSize(width: 0, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onPasteImage = onPasteImage

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        if textView.string != text {
            textView.string = text
        }
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onPasteImage = onPasteImage
        context.coordinator.recalculateHeight(for: textView, in: scrollView)

        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeComposerTextView
        var lastFocusTrigger: Int = 0
        init(_ parent: NativeComposerTextView) {
            self.parent = parent
        }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            recalculateHeight(for: tv, in: tv.enclosingScrollView)
        }

        func recalculateHeight(for textView: NSTextView, in scrollView: NSScrollView?) {
            guard let textContainer = textView.textContainer else { return }
            textView.layoutManager?.ensureLayout(for: textContainer)
            let used = textView.layoutManager?.usedRect(for: textContainer).height ?? 20
            let clamped = min(max(ceil((used > 0 ? used : 20) + 12), 30), 110)
            scrollView?.hasVerticalScroller = clamped >= 110
            if abs(parent.dynamicHeight - clamped) > 1 {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if abs(self.parent.dynamicHeight - clamped) > 1 {
                            self.parent.dynamicHeight = clamped
                        }
                    }
                }
            }
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onPasteImage: ((Data) -> Void)?

    override func keyDown(with event: NSEvent) {
        // Escape cancels active reply
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        // Respect IME composition (e.g., Vietnamese Telex/VNI marked text) before intercepting Return
        if !hasMarkedText(), (event.keyCode == 36 || event.keyCode == 76) {
            if event.modifierFlags.contains(.shift) {
                insertNewline(nil)
            } else {
                onSubmit?()
            }
            return
        }
        super.keyDown(with: event)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard: pb),
           let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            onPasteImage?(png)
            return
        }
        super.paste(sender)
    }
}
