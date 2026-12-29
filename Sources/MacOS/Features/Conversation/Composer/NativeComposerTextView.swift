import AppKit
import SwiftUI

struct MentionQueryContext: Equatable, Sendable {
    let range: NSRange
    let query: String
    let caretX: CGFloat
}

struct PendingMentionInsert: Equatable {
    let id: UUID
    let queryRange: NSRange
    let candidate: MentionCandidate
}

/// Native AppKit NSTextView for rock-solid Vietnamese IME, Shift+Enter newlines, Return to send, and image paste.
struct NativeComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var mentions: [ComposerMention]
    @Binding var dynamicHeight: CGFloat
    let placeholder: String
    let focusTrigger: Int
    let fontID: String
    let isEditable: Bool
    let mentionsEnabled: Bool
    let isMentionPickerOpen: Bool
    let pendingMentionInsert: PendingMentionInsert?
    let onMentionQueryChange: (MentionQueryContext?) -> Void
    let onMentionMoveSelection: (Int) -> Void
    let onMentionConfirmSelection: () -> Void
    let onMentionDismiss: () -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onPasteImages: ([PastedChatImage]) -> Void
    var onPasteFiles: (([URL]) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let clipView = ComposerClipView()
        clipView.drawsBackground = false
        scrollView.contentView = clipView
        scrollView.hasVerticalScroller = false
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.verticalScrollElasticity = .none

        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.isEditable = isEditable
        textView.allowsUndo = true
        textView.drawsBackground = false
        let resolvedFont = GoogleSansFont.nsFont(size: 13.5, weight: .regular)
        textView.font = resolvedFont
        context.coordinator.applyLineStyle(to: textView, font: resolvedFont)
        textView.textContainerInset = NSSize(width: 0, height: 6)
        textView.minSize = NSSize(width: 0, height: 30)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.isMentionPickerOpen = isMentionPickerOpen
        textView.onMentionMoveSelection = onMentionMoveSelection
        textView.onMentionConfirmSelection = onMentionConfirmSelection
        textView.onMentionDismiss = onMentionDismiss
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onPasteImages = onPasteImages
        textView.onPasteFiles = onPasteFiles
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
            let resolvedFont = GoogleSansFont.nsFont(size: 13.5, weight: .regular)
            textView.font = resolvedFont
            context.coordinator.applyLineStyle(to: textView, font: resolvedFont)
            if !textView.hasMarkedText() {
                context.coordinator.applyMentionHighlights(to: textView, mentions: mentions)
            }
        }
        if !textView.hasMarkedText(), textView.string != text {
            textView.string = text
            context.coordinator.applyMentionHighlights(to: textView, mentions: mentions)
        }
        textView.isMentionPickerOpen = isMentionPickerOpen
        textView.onMentionMoveSelection = onMentionMoveSelection
        textView.onMentionConfirmSelection = onMentionConfirmSelection
        textView.onMentionDismiss = onMentionDismiss
        textView.onSubmit = onSubmit
        textView.onCancel = onCancel
        textView.onPasteImages = onPasteImages
        textView.onPasteFiles = onPasteFiles
        if let insert = pendingMentionInsert, context.coordinator.lastMentionInsertID != insert.id {
            context.coordinator.lastMentionInsertID = insert.id
            context.coordinator.insertMention(insert, into: textView)
        }
        context.coordinator.recalculateHeight(for: textView, in: scrollView)

        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            DispatchQueue.main.async { [weak textView] in
                textView?.window?.makeFirstResponder(textView)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NativeComposerTextView
        var lastFocusTrigger: Int = 0
        var lastFontID: String = ""
        var lastMentionInsertID: UUID?
        var isApplyingInternalChange = false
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
                MainActor.assumeIsolated {
                    guard let self, let tv = self.textView, tv.isEditable else { return }
                    tv.insertText(emoji, replacementRange: tv.selectedRange())
                    if !tv.hasMarkedText() {
                        self.applyMentionHighlights(to: tv, mentions: self.parent.mentions)
                    } else {
                        tv.typingAttributes = self.defaultTypingAttributes(for: tv)
                    }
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
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard !isApplyingInternalChange, let replacementString else { return true }
            let replacementLength = (replacementString as NSString).length
            let updated = MentionMatcher.adjustedMentions(
                parent.mentions,
                editingRange: affectedCharRange,
                replacementLength: replacementLength
            )
            if updated != parent.mentions {
                parent.mentions = updated
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
            if !tv.hasMarkedText() {
                applyMentionHighlights(to: tv, mentions: parent.mentions)
            }
            emitMentionQueryIfNeeded(for: tv)
            recalculateHeight(for: tv, in: tv.enclosingScrollView)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView, !isApplyingInternalChange else { return }
            emitMentionQueryIfNeeded(for: tv)
        }

        func insertMention(_ insert: PendingMentionInsert, into textView: NSTextView) {
            if textView.hasMarkedText() {
                textView.unmarkText()
            }
            let nsString = textView.string as NSString
            guard insert.queryRange.location >= 0,
                  insert.queryRange.location + insert.queryRange.length <= nsString.length else { return }
            let token = "@" + insert.candidate.insertDisplayName
            let inserted = token + " "
            let tokenLength = (token as NSString).length
            let insertedLength = (inserted as NSString).length

            isApplyingInternalChange = true
            let shifted = MentionMatcher.adjustedMentions(
                parent.mentions,
                editingRange: insert.queryRange,
                replacementLength: insertedLength
            )
            let newMention = ComposerMention(
                userID: insert.candidate.userID,
                kind: insert.candidate.kind,
                insertedText: token,
                utf16Range: NSRange(location: insert.queryRange.location, length: tokenLength)
            )
            let updatedMentions = (shifted + [newMention]).sorted { $0.utf16Range.location < $1.utf16Range.location }
            textView.replaceCharacters(in: insert.queryRange, with: inserted)
            let caretAfter = insert.queryRange.location + insertedLength
            textView.setSelectedRange(NSRange(location: caretAfter, length: 0))
            parent.mentions = updatedMentions
            parent.text = textView.string
            applyMentionHighlights(to: textView, mentions: updatedMentions)
            textView.typingAttributes = defaultTypingAttributes(for: textView)
            isApplyingInternalChange = false
            parent.onMentionQueryChange(nil)
            recalculateHeight(for: textView, in: textView.enclosingScrollView)
        }

        func applyMentionHighlights(to textView: NSTextView, mentions: [ComposerMention]) {
            guard let storage = textView.textStorage else { return }
            let fullRange = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.removeAttribute(.backgroundColor, range: fullRange)
            if fullRange.length > 0 {
                storage.addAttributes(defaultTypingAttributes(for: textView), range: fullRange)
            }
            let highlightColor = NSColor.systemBlue.withAlphaComponent(0.32)
            for mention in mentions {
                let r = mention.utf16Range
                if r.location >= 0, r.location + r.length <= storage.length, r.length > 0 {
                    storage.addAttribute(.backgroundColor, value: highlightColor, range: r)
                }
            }
            storage.endEditing()
            textView.typingAttributes = defaultTypingAttributes(for: textView)
        }

        func applyLineStyle(to textView: NSTextView, font: NSFont) {
            textView.defaultParagraphStyle = MetaEmojiText.fixedLineParagraphStyle(for: font)
            textView.typingAttributes = defaultTypingAttributes(for: textView)
        }

        private func defaultTypingAttributes(for textView: NSTextView) -> [NSAttributedString.Key: Any] {
            let font = textView.font ?? GoogleSansFont.nsFont(size: 13.5, weight: .regular)
            return [
                .font: font,
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: MetaEmojiText.fixedLineParagraphStyle(for: font)
            ]
        }

        private func emitMentionQueryIfNeeded(for textView: NSTextView) {
            guard parent.mentionsEnabled else {
                parent.onMentionQueryChange(nil)
                return
            }
            let selected = textView.selectedRange()
            guard selected.length == 0 else {
                parent.onMentionQueryChange(nil)
                return
            }
            let nsString = textView.string as NSString
            let cursor = selected.location
            guard cursor > 0, cursor <= nsString.length else {
                parent.onMentionQueryChange(nil)
                return
            }
            // Scan backwards from cursor to find '@' on the same line that isn't inside an existing mention.
            var scan = cursor - 1
            while scan >= 0 {
                let ch = nsString.character(at: scan)
                if ch == 10 || ch == 13 { // newline
                    parent.onMentionQueryChange(nil)
                    return
                }
                if ch == 64 { // '@'
                    let validBoundary: Bool
                    if scan == 0 {
                        validBoundary = true
                    } else {
                        let prev = nsString.character(at: scan - 1)
                        validBoundary = UnicodeScalar(prev).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
                    }
                    guard validBoundary else {
                        parent.onMentionQueryChange(nil)
                        return
                    }
                    let queryRange = NSRange(location: scan, length: cursor - scan)
                    let overlapsExisting = parent.mentions.contains { NSIntersectionRange($0.utf16Range, queryRange).length > 0 }
                    guard !overlapsExisting else {
                        parent.onMentionQueryChange(nil)
                        return
                    }
                    let query = nsString.substring(with: NSRange(location: scan + 1, length: cursor - scan - 1))
                    if query.count > 40 {
                        parent.onMentionQueryChange(nil)
                        return
                    }
                    let caretX = caretXPosition(in: textView, at: scan)
                    parent.onMentionQueryChange(MentionQueryContext(range: queryRange, query: query, caretX: caretX))
                    return
                }
                scan -= 1
            }
            parent.onMentionQueryChange(nil)
        }

        private func caretXPosition(in textView: NSTextView, at location: Int) -> CGFloat {
            guard let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else { return 0 }
            let glyphRange = layoutManager.glyphRange(forCharacterRange: NSRange(location: location, length: 0), actualCharacterRange: nil)
            let rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            return rect.minX + textView.textContainerInset.width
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
            let rawUsed = textView.layoutManager?.usedRect(for: textContainer).height ?? 0
            let used = rawUsed > 0 ? rawUsed : 18
            let targetInsetY: CGFloat = used <= 18 ? max(4, floor((30 - used) / 2)) : 6
            if abs(textView.textContainerInset.height - targetInsetY) > 0.5 {
                textView.textContainerInset = NSSize(width: 0, height: targetInsetY)
            }
            let clamped = min(max(ceil(used + targetInsetY * 2), 30), 110)
            let shouldScroll = clamped >= 110
            scrollView?.hasVerticalScroller = shouldScroll
            scrollView?.verticalScrollElasticity = shouldScroll ? .allowed : .none
            if let clipView = scrollView?.contentView as? ComposerClipView {
                clipView.isVerticalScrollLocked = !shouldScroll
                if !shouldScroll && abs(clipView.bounds.origin.y) > 0.5 {
                    clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: 0))
                    scrollView?.reflectScrolledClipView(clipView)
                }
            }
            if abs(parent.dynamicHeight - clamped) > 0.5 {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if abs(self.parent.dynamicHeight - clamped) > 0.5 {
                            self.parent.dynamicHeight = clamped
                        }
                    }
                }
            }
        }
    }
}

final class ComposerClipView: NSClipView {
    var isVerticalScrollLocked = true

    nonisolated override var isFlipped: Bool { true }

    @objc dynamic override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var constrained = super.constrainBoundsRect(proposedBounds)
        if isVerticalScrollLocked {
            constrained.origin.y = 0
        }
        return constrained
    }

    @objc dynamic override func setBoundsOrigin(_ newOrigin: NSPoint) {
        var target = newOrigin
        if isVerticalScrollLocked {
            target.y = 0
        }
        super.setBoundsOrigin(target)
    }
}

final class ComposerNSTextView: NSTextView {
    var isMentionPickerOpen = false
    var onMentionMoveSelection: ((Int) -> Void)?
    var onMentionConfirmSelection: (() -> Void)?
    var onMentionDismiss: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onPasteImages: (([PastedChatImage]) -> Void)?
    var onPasteFiles: (([URL]) -> Void)?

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
        if isMentionPickerOpen {
            if event.keyCode == 126 { // Up arrow
                onMentionMoveSelection?(-1)
                return
            }
            if event.keyCode == 125 { // Down arrow
                onMentionMoveSelection?(1)
                return
            }
            if event.keyCode == 53 { // Escape
                onMentionDismiss?()
                return
            }
            if event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 48 { // Return / Tab
                onMentionConfirmSelection?()
                return
            }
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

    override func doCommand(by selector: Selector) {
        if isMentionPickerOpen {
            if selector == #selector(moveUp(_:)) {
                onMentionMoveSelection?(-1)
                return
            }
            if selector == #selector(moveDown(_:)) {
                onMentionMoveSelection?(1)
                return
            }
            if selector == #selector(cancelOperation(_:)) {
                onMentionDismiss?()
                return
            }
            if selector == #selector(insertNewline(_:)) || selector == #selector(insertTab(_:)) {
                onMentionConfirmSelection?()
                return
            }
        }
        super.doCommand(by: selector)
    }

    override func paste(_ sender: Any?) {
        if handleImagePaste(from: .general) { return }
        super.paste(sender)
    }

    @discardableResult
    func handleImagePaste(from pasteboard: NSPasteboard) -> Bool {
        if isEditable, let onPasteFiles,
           let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            var pastedImages: [PastedChatImage] = []
            var otherURLs: [URL] = []
            for url in urls {
                if let image = ComposerImageClipboard.image(from: url) {
                    pastedImages.append(image)
                } else {
                    otherURLs.append(url)
                }
            }
            if !pastedImages.isEmpty, let onPasteImages {
                onPasteImages(pastedImages)
            }
            if !otherURLs.isEmpty {
                onPasteFiles(otherURLs)
            }
            if !pastedImages.isEmpty || !otherURLs.isEmpty {
                return true
            }
        }
        guard isEditable, let onPasteImages else { return false }
        let images = ComposerImageClipboard.images(from: pasteboard)
        guard !images.isEmpty else { return false }
        onPasteImages(images)
        return true
    }
}
