import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var composerHeight: CGFloat = 30
    @State private var isEmojiPickerPresented = false
    @State private var isStickerPickerPresented = false
    @State private var isGifPickerPresented = false
    @State private var isPollComposerPresented = false

    private let composerRowHeight: CGFloat = 36

    private var theme: ConversationTheme? {
        store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
    }

    private var accent: Color {
        theme?.color(theme?.controls) ?? theme?.color(theme?.outgoing) ?? store.accentTheme.color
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

            if let threadID = store.selectedThreadID,
               let uncertainSend = store.uncertainSends.first(where: { $0.threadID == threadID }) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text(store.l10n.uncertainSendWarning)
                        .font(.googleSans(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(store.l10n.confirmSendDelivered) {
                        store.confirmUncertainSendWasDelivered(uncertainSend)
                    }
                    .font(.googleSans(size: 10.5, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(accent)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .padding(.horizontal, 10)
            }

            // Transparent reply preview
            if let reply = store.replyingToMessage {
                VStack(spacing: 6) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.16))
                        .frame(height: 0.5)
                        .padding(.horizontal, 16)

                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(accent)
                            .frame(width: 3, height: 28)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.l10n.replyingTo(reply.isOutgoing ? store.l10n.yourself : (reply.senderName.isEmpty ? store.l10n.messageWord : reply.senderName)))
                                .font(.googleSans(size: 12, weight: .semibold))
                            Text(reply.text.isEmpty ? store.l10n.attachmentLabel : reply.text)
                                .font(.googleSans(size: 12))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let failure = store.replyFailureMessage {
                                Text(failure)
                                    .font(.googleSans(size: 11, weight: .medium))
                                    .foregroundStyle(.orange)
                                    .lineLimit(2)
                            }
                        }

                        Spacer()

                        if store.preparingReply {
                            ProgressView().controlSize(.small)
                        } else if store.replyFailed {
                            Button(store.l10n.retry) { store.startReply(to: reply) }
                        }
                        Button {
                            store.cancelReply()
                        } label: {
                            SolarIcon(name: .closeCircle, size: 15)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Cancel Reply (Esc)")
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 2)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Edit banner (mirrors the reply banner layout)
            if store.editingMessageID != nil {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(accent)
                        .frame(width: 3, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.l10n.editingBanner)
                            .font(.googleSans(size: 12, weight: .semibold))
                        Text(store.currentDraft)
                            .font(.googleSans(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button {
                        store.cancelEditing()
                    } label: {
                        SolarIcon(name: .closeCircle, size: 15)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel Edit (Esc)")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .liquidGlassSurface(cornerRadius: 14, tint: accent, shadowRadius: 8, shadowY: 3)
                .padding(.horizontal, 10)
            }

            if let pollError = store.pollSendErrorMessage, store.editingMessageID == nil {
                Text(pollError)
                    .font(.googleSans(size: 12, weight: .medium))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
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
                    .help(store.l10n.attachFile)
                    .accessibilityLabel(store.l10n.attachFile)
                    .disabled(store.isSendingFile)

                    Button {
                        pickAndSendFile()
                    } label: {
                        SolarIcon(name: .gallery, size: 17)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help(store.l10n.sendPhoto)
                    .accessibilityLabel(store.l10n.sendPhoto)
                    .disabled(store.isSendingFile)

                    Button {
                        isStickerPickerPresented.toggle()
                        if isStickerPickerPresented {
                            store.loadStickerCatalog()
                        }
                    } label: {
                        SolarIcon(name: .sticker, size: 19)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help(store.l10n.sendSticker)
                    .accessibilityLabel(store.l10n.sendSticker)
                    .disabled(store.isSendingFile || store.isSendingPickerMedia || store.selectedThreadID == nil)
                    .popover(isPresented: $isStickerPickerPresented, arrowEdge: .bottom) {
                        StickerPickerView(
                            store: store,
                            onSelect: { item in
                                store.sendSticker(item)
                                isStickerPickerPresented = false
                            },
                            onSelectPack: { item in
                                store.sendPackSticker(item)
                                isStickerPickerPresented = false
                            },
                            onClose: { isStickerPickerPresented = false }
                        )
                    }

                    Button {
                        isGifPickerPresented.toggle()
                        if isGifPickerPresented {
                            store.loadGifCatalog()
                        }
                    } label: {
                        SolarIcon(name: .gif, size: 19)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help(store.l10n.sendGif)
                    .accessibilityLabel(store.l10n.sendGif)
                    .disabled(store.isSendingFile || store.isSendingPickerMedia || store.selectedThreadID == nil)
                    .popover(isPresented: $isGifPickerPresented, arrowEdge: .bottom) {
                        GifPickerView(
                            store: store,
                            onSelect: { item in
                                store.sendGif(item)
                                isGifPickerPresented = false
                            },
                            onSelectGiphy: { item in
                                store.sendGiphy(item)
                                isGifPickerPresented = false
                            },
                            onClose: { isGifPickerPresented = false }
                        )
                    }

                    if store.canCreatePollInActiveThread {
                        Button {
                            isPollComposerPresented.toggle()
                        } label: {
                            SolarIcon(name: .layersMinimalistic, size: 19)
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                        .help(store.l10n.createPoll)
                        .accessibilityLabel(store.l10n.createPoll)
                        .disabled(store.isSendingFile || store.isSendingPickerMedia)
                        .popover(isPresented: $isPollComposerPresented, arrowEdge: .bottom) {
                            PollCreationView(store: store, onClose: { isPollComposerPresented = false })
                        }
                    }
                }
                .frame(height: composerRowHeight)
                .onChange(of: store.selectedThreadID) {
                    isStickerPickerPresented = false
                    isGifPickerPresented = false
                    isPollComposerPresented = false
                }

                // Native macOS text input (full Telex/VNI IME + Enter to send + Shift+Enter newline + auto-focus)
                ZStack(alignment: .leading) {
                    if store.currentDraft.isEmpty {
                        Text(store.l10n.messagePlaceholder)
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
                        placeholder: store.l10n.messagePlaceholder,
                        focusTrigger: store.composerFocusTrigger,
                        fontID: AppFontManager.shared.activeFontID,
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
                    .help(store.l10n.insertEmoji)
                    .accessibilityLabel(store.l10n.insertEmoji)
                    .popover(isPresented: $isEmojiPickerPresented, arrowEdge: .bottom) {
                        emojiPicker
                    }
                }
                .liquidGlassInputContainer(cornerRadius: 18, accent: accent)
                .background {
                    if let color = theme?.color(theme?.input) {
                        RoundedRectangle(cornerRadius: 18, style: .continuous).fill(color)
                    }
                }

                // Send or Quick Reaction button
                if store.currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        store.sendQuickReaction()
                    } label: {
                        SolarIcon(name: .like, size: 19)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help(store.l10n.sendQuickReaction)
                    .accessibilityLabel(store.l10n.sendQuickReaction)
                    .frame(width: composerRowHeight, height: composerRowHeight)
                } else {
                    Button {
                        store.sendCurrentDraft()
                    } label: {
                        SolarIcon(name: .send, size: 21)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help(store.l10n.sendShortcut)
                    .accessibilityLabel(store.l10n.sendShortcut)
                    .frame(width: composerRowHeight, height: composerRowHeight)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                if let color = theme?.color(theme?.composer) { color }
                else if liquidGlassEnabled { Rectangle().fill(.ultraThinMaterial) }
            }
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
            NotificationCenter.default.post(name: .composerInsertEmoji, object: emoji)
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
    let fontID: String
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
        textView.font = GoogleSansFont.nsFont(size: 13.5, weight: .regular)
        textView.textContainerInset = NSSize(width: 0, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onPasteImage = onPasteImage
        context.coordinator.textView = textView

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        context.coordinator.textView = textView
        if context.coordinator.lastFontID != fontID {
            context.coordinator.lastFontID = fontID
            textView.font = GoogleSansFont.nsFont(size: 13.5, weight: .regular)
        }
        if !textView.hasMarkedText(), textView.string != text {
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
        var lastFontID: String = ""
        weak var textView: ComposerNSTextView?
        nonisolated(unsafe) private var emojiObserver: NSObjectProtocol?

        init(_ parent: NativeComposerTextView) {
            self.parent = parent
            super.init()
            emojiObserver = NotificationCenter.default.addObserver(
                forName: .composerInsertEmoji,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let emoji = notification.object as? String else { return }
                Task { @MainActor in
                    guard let self, let tv = self.textView else { return }
                    tv.insertText(emoji, replacementRange: tv.selectedRange())
                    self.parent.text = tv.string
                    self.recalculateHeight(for: tv, in: tv.enclosingScrollView)
                }
            }
        }

        deinit {
            if let emojiObserver {
                NotificationCenter.default.removeObserver(emojiObserver)
            }
        }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            recalculateHeight(for: tv, in: tv.enclosingScrollView)
        }

        private var measuredText: String?
        private var measuredWidth: CGFloat = 0
        private var measuredFont: NSFont?
        func recalculateHeight(for textView: NSTextView, in scrollView: NSScrollView?) {
            guard let textContainer = textView.textContainer else { return }
            guard measuredWidth != textView.bounds.width || measuredText != textView.string ||
                  measuredFont != textView.font else { return }
            measuredWidth = textView.bounds.width
            measuredText = textView.string
            measuredFont = textView.font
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
        if let img = NSImage(pasteboard: pb), let tiff = img.tiffRepresentation {
            Task { @MainActor [weak self] in
                let png = await Task.detached(priority: .userInitiated) { () -> Data? in
                    guard let rep = NSBitmapImageRep(data: tiff) else { return nil }
                    return rep.representation(using: .png, properties: [:])
                }.value
                if let png {
                    self?.onPasteImage?(png)
                }
            }
            return
        }
        super.paste(sender)
    }
}

private extension Notification.Name {
    static let composerInsertEmoji = Notification.Name("MessengerNative.ComposerInsertEmoji")
}
