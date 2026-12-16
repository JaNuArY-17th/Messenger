import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Bindable var store: MessengerStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.conversationTheme) private var theme
    @State private var showVoiceRecorder = false
    @State private var composerHeight: CGFloat = 30
    @State private var isEmojiPickerPresented = false

    private let composerRowHeight: CGFloat = 36

    private var accent: Color {
        Color.chatColor(theme?.controls) ?? (store.accentTheme == .messengerBlue
            ? MessengerDesktop(scheme: colorScheme).brand : store.accentTheme.color)
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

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

            // Floating Liquid Glass Reply Banner (14pt squircle)
            if let reply = store.replyingToMessage {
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
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .liquidGlassSurface(cornerRadius: 14, tint: accent, shadowRadius: 8, shadowY: 3)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(alignment: .bottom, spacing: 8) {
                HStack(spacing: 0) {
                    attachmentButton(store.l10n.text("Ghi âm", "Record audio"), icon: .microphone) {
                        showVoiceRecorder = true
                    }
                    attachmentButton(store.l10n.attachFile, icon: .file) {
                        pickAndSendFile(types: [.data])
                    }
                    attachmentButton(store.l10n.text("Chọn nhãn dán từ máy", "Choose sticker file"), icon: .sticker) {
                        pickAndSendFile(types: [.png, .webP])
                    }
                    attachmentButton(store.l10n.text("Chọn file GIF", "Choose GIF file"), icon: .gif) {
                        pickAndSendFile(types: [.gif])
                    }
                }
                .buttonStyle(.plain)
                .disabled(store.isSendingFile || store.selectedThreadID == nil ||
                          store.selectedThreadID != store.activeHeader?.threadId)
                .foregroundStyle(accent)

                // Native macOS text input (full Telex/VNI IME + Enter to send + Shift+Enter newline + auto-focus)
                ZStack(alignment: .leading) {
                    if store.currentDraft.isEmpty {
                        Text("Aa")
                            .font(.system(size: 15))
                            .foregroundStyle(Color.chatColor(theme?.subtitle) ?? MessengerDesktop(scheme: colorScheme).secondary)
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
                        inputColor: Color.chatColor(theme?.input),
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
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .padding(.trailing, 34)
                .frame(minHeight: composerRowHeight)
                .overlay(alignment: .bottomTrailing) {
                    Button {
                        isEmojiPickerPresented.toggle()
                    } label: {
                        smileIcon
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
                .background(Color.chatColor(theme?.input) ?? MessengerDesktop(scheme: colorScheme).field, in: RoundedRectangle(cornerRadius: 18))

                // Send or Quick Reaction button
                if store.currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        store.sendQuickReaction()
                    } label: {
                        Image(systemName: "hand.thumbsup.fill")
                            .resizable().scaledToFit()
                            .frame(width: 17, height: 18)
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
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help(store.l10n.sendShortcut)
                    .accessibilityLabel(store.l10n.sendShortcut)
                    .frame(width: composerRowHeight, height: composerRowHeight)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 12)
        }
        .sheet(isPresented: $showVoiceRecorder) {
            VoiceAttachmentView(store: store)
        }
        .animation(.easeOut(duration: 0.18), value: store.replyingToMessage?.id)
    }

    private var emojiPicker: some View {
        EmojiPickerView { emoji in
            NotificationCenter.default.post(name: .composerInsertEmoji, object: emoji)
        }
    }

    private enum AttachmentIcon { case microphone, file, sticker, gif }

    private func attachmentButton(_ title: String, icon: AttachmentIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                switch icon {
                case .microphone:
                    Image(systemName: "mic.fill")
                        .resizable().scaledToFit()
                        .frame(width: 14, height: 20)
                case .file: photoIcon
                case .sticker: stickerIcon
                case .gif:
                    Text("GIF").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.chatColor(theme?.composer) ?? MessengerDesktop(scheme: colorScheme).canvas)
                        .frame(width: 22, height: 18)
                        .background(accent, in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .frame(width: composerRowHeight, height: composerRowHeight)
            .contentShape(Rectangle())
        }
        .help(title)
        .accessibilityLabel(title)
    }

    private var smileIcon: some View {
        Canvas { context, _ in
            context.fill(Path(ellipseIn: CGRect(x: 0, y: 0, width: 18, height: 18)), with: .color(accent))
            context.blendMode = .destinationOut
            for x: CGFloat in [5.5, 10.5] {
                context.fill(Path(ellipseIn: CGRect(x: x, y: 5.5, width: 2, height: 2.6)), with: .color(.black))
            }
            var smile = Path()
            smile.move(to: CGPoint(x: 6, y: 11))
            smile.addQuadCurve(to: CGPoint(x: 12, y: 11), control: CGPoint(x: 9, y: 14))
            context.stroke(smile, with: .color(.black), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        }
        .frame(width: 18, height: 18)
    }

    private var photoIcon: some View {
        Canvas { context, _ in
            let frame = CGRect(x: 0, y: 0, width: 21, height: 17)
            context.fill(Path(roundedRect: frame, cornerRadius: 2.5), with: .color(accent))
            context.blendMode = .destinationOut
            context.fill(Path(ellipseIn: CGRect(x: 4.5, y: 4, width: 4.5, height: 4.5)), with: .color(.black))
            var mountains = Path()
            mountains.move(to: CGPoint(x: 2, y: 13))
            mountains.addLine(to: CGPoint(x: 5.5, y: 10))
            mountains.addQuadCurve(to: CGPoint(x: 7, y: 10), control: CGPoint(x: 6.25, y: 9.4))
            mountains.addLine(to: CGPoint(x: 8.5, y: 11.5))
            mountains.addLine(to: CGPoint(x: 12.5, y: 7.5))
            mountains.addQuadCurve(to: CGPoint(x: 14, y: 7.5), control: CGPoint(x: 13.25, y: 6.8))
            mountains.addLine(to: CGPoint(x: 19, y: 12))
            mountains.addLine(to: CGPoint(x: 19, y: 15))
            mountains.addLine(to: CGPoint(x: 2, y: 15))
            mountains.closeSubpath()
            context.fill(mountains, with: .color(.black))
        }
        .frame(width: 21, height: 17)
    }

    private var stickerIcon: some View {
        Canvas { context, _ in
            // Folded lower corner and a smile cut out of the sticker.
            var shape = Path(roundedRect: CGRect(x: 0, y: 0, width: 20, height: 20), cornerRadius: 5)
            context.fill(shape, with: .color(accent))
            context.blendMode = .destinationOut
            shape = Path(roundedRect: CGRect(x: 12, y: 12, width: 14, height: 14), cornerRadius: 5)
            context.fill(shape, with: .color(.black))
            var smile = Path()
            smile.move(to: CGPoint(x: 5, y: 8))
            smile.addQuadCurve(to: CGPoint(x: 15, y: 8), control: CGPoint(x: 10, y: 14))
            context.stroke(smile, with: .color(.black), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            context.blendMode = .normal
            var fold = Path()
            fold.move(to: CGPoint(x: 13.5, y: 20))
            fold.addQuadCurve(to: CGPoint(x: 20, y: 13.5), control: CGPoint(x: 13, y: 13))
            fold.closeSubpath()
            context.fill(fold, with: .color(accent))
        }
        .frame(width: 20, height: 20)
    }

    private func pickAndSendFile(types: [UTType]) {
        guard let threadID = store.selectedThreadID else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = types
        panel.prompt = store.l10n.text("Gửi", "Send")
        if panel.runModal() == .OK, let url = panel.url, store.selectedThreadID == threadID,
           store.activeHeader?.threadId == threadID {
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
    let inputColor: Color?
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onPasteImage: (Data) -> Void

    private var composerFont: NSFont {
        fontID == AppFontManager.defaultFontID ? .systemFont(ofSize: 15) : GoogleSansFont.nsFont(size: 15)
    }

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
        textView.setAccessibilityLabel(placeholder)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = composerFont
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
        // Messenger's theme can be dark even when the Mac uses light mode.
        let background = inputColor.flatMap { NSColor($0).usingColorSpace(.sRGB) }
        let ink: NSColor = background.map {
            0.299 * $0.redComponent + 0.587 * $0.greenComponent + 0.114 * $0.blueComponent > 0.55 ? .black : .white
        } ?? .labelColor
        if textView.textColor != ink && !textView.hasMarkedText() {
            textView.textColor = ink
            textView.insertionPointColor = ink
        }
        if context.coordinator.lastFontID != fontID {
            context.coordinator.lastFontID = fontID
            textView.font = composerFont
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
