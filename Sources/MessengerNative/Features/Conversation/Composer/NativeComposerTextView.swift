import AppKit
import SwiftUI

/// Native AppKit NSTextView for rock-solid Vietnamese IME, Shift+Enter newlines, Return to send, and image paste.
struct NativeComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var dynamicHeight: CGFloat
    let placeholder: String
    let focusTrigger: Int
    let fontID: String
    let isEditable: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onPasteImages: ([PastedChatImage]) -> Void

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
        textView.isEditable = isEditable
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
        textView.onPasteImages = onPasteImages
        context.coordinator.textView = textView

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ComposerNSTextView else { return }
        context.coordinator.textView = textView
        textView.isEditable = isEditable
        if context.coordinator.lastFontID != fontID {
            context.coordinator.lastFontID = fontID
            textView.font = GoogleSansFont.nsFont(size: 13.5, weight: .regular)
        }
        if !textView.hasMarkedText(), textView.string != text {
            textView.string = text
        }
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onPasteImages = onPasteImages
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
    var onPasteImages: (([PastedChatImage]) -> Void)?

    private func isPasteShortcut(_ event: NSEvent) -> Bool {
        event.charactersIgnoringModifiers?.lowercased() == "v" &&
        event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, isEditable, isPasteShortcut(event) {
            paste(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if isEditable, isPasteShortcut(event) {
            paste(nil)
            return
        }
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
        if handleImagePaste(from: .general) { return }
        super.paste(sender)
    }

    @discardableResult
    func handleImagePaste(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, let onPasteImages else { return false }
        let images = ComposerImageClipboard.images(from: pasteboard)
        guard !images.isEmpty else { return false }
        onPasteImages(images)
        return true
    }
}
