import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Bindable var store: MessengerStore
    @State private var composerHeight: CGFloat = 34

    private var accent: Color {
        store.accentTheme.color
    }

    var body: some View {
        VStack(spacing: 8) {
            // Floating Liquid Glass Reply Banner (14pt squircle)
            if let reply = store.replyingToMessage {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(accent)
                        .frame(width: 3, height: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Replying to \(reply.isOutgoing ? "yourself" : (reply.senderName.isEmpty ? "message" : reply.senderName))")
                            .font(.caption.weight(.semibold))
                        Text(reply.text.isEmpty ? "Attachment" : reply.text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        store.cancelReply()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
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

            // Floating Liquid Glass Composer Dock (20pt squircle)
            HStack(alignment: .bottom, spacing: 10) {
                // Attach file button
                Button {
                    pickAndSendFile()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 21))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .help("Attach image or file")
                .padding(.bottom, 5)

                // Native macOS text input (full Telex/VNI IME + Enter to send + Shift+Enter newline + auto-focus)
                ZStack(alignment: .leading) {
                    if store.currentDraft.isEmpty {
                        Text("Message…")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.tertiary)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }

                    NativeComposerTextView(
                        text: Binding(
                            get: { store.currentDraft },
                            set: { store.currentDraft = $0 }
                        ),
                        dynamicHeight: $composerHeight,
                        placeholder: "Aa",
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
                            store.engine.sendFile(data: data, filename: "pasted-\(Int(Date().timeIntervalSince1970)).png", mimeType: "image/png")
                        }
                    )
                    .frame(height: composerHeight)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .liquidGlassInputContainer(cornerRadius: 14, accent: accent)

                // Send or Quick Like button
                if store.currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button {
                        store.sendQuickReaction()
                    } label: {
                        Image(systemName: "hand.thumbsup.fill")
                            .font(.system(size: 19))
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .help("Send quick reaction")
                    .padding(.bottom, 6)
                } else {
                    Button {
                        store.sendCurrentDraft()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 23))
                            .foregroundStyle(accent)
                            .shadow(color: accent.opacity(0.35), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help("Send (Return)")
                    .padding(.bottom, 4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .liquidGlassSurface(cornerRadius: 20, shadowRadius: 14, shadowY: 6)
        }
        .animation(.easeOut(duration: 0.18), value: store.replyingToMessage?.id)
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
        textView.font = .systemFont(ofSize: 13.5)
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
            let clamped = min(max(ceil((used > 0 ? used : 20) + 12), 34), 110)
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
