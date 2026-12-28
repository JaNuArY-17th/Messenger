import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ComposerView: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var composerHeight: CGFloat = 30
    @State private var isEmojiPickerPresented = false
    @State private var isStickerPickerPresented = false
    @State private var isGifPickerPresented = false
    @State private var isPollComposerPresented = false
    @State private var showZaloQuickMessages = false
    @State private var showZaloContacts = false
    @State private var zaloQuickMessages: [ZaloQuickMessage] = []
    @State private var zaloLocalSlashSuggestions: [ZaloLocalQuickReply] = []
    @State private var zaloStickerSuggestions: [PackSticker] = []
    @State private var zaloSlashSuggestions: [ZaloQuickMessage] = []
    @State private var selectedZaloSlashIndex: Int = 0
    @State private var isZaloSlashDismissed: Bool = false
    @State private var editingZaloQuickReply: ZaloLocalQuickReply? = nil
    @State private var zaloSlashReloadToken: Int = 0
    private var zaloSlashQuery: String? {
        guard store.activeProviderID == .zalo,
              let word = store.currentDraft.split(whereSeparator: \.isWhitespace).last,
              word.first == "/", store.currentDraft.last?.isWhitespace == false else { return nil }
        return String(word.dropFirst())
    }
    private var zaloSlashItems: [ZaloSlashCommandItem] {
        guard zaloSlashQuery != nil else { return [] }
        return zaloLocalSlashSuggestions.map(ZaloSlashCommandItem.local) +
            zaloSlashSuggestions.map(ZaloSlashCommandItem.remote)
    }
    private var isZaloSlashPickerOpen: Bool {
        guard store.activeProviderID == .zalo,
              store.zaloSession?.api != nil,
              mentionCandidates.isEmpty,
              !isZaloSlashDismissed,
              zaloSlashQuery != nil else { return false }
        return true
    }
    private struct ZaloSlashReloadKey: Equatable {
        let query: String?
        let token: Int
    }
    private var zaloSlashReloadKey: ZaloSlashReloadKey {
        ZaloSlashReloadKey(query: zaloSlashQuery, token: zaloSlashReloadToken)
    }
    private var zaloSuggestionQuery: String {
        guard store.activeProviderID == .zalo,
              let word = store.currentDraft.split(whereSeparator: \.isWhitespace).last,
              word.first == ":", word.count >= 3,
              store.currentDraft.last?.isWhitespace == false else { return "" }
        return String(word.dropFirst())
    }
    @State private var composerMentions: [ComposerMention] = []
    @State private var mentionQuery: MentionQueryContext? = nil
    @State private var selectedMentionIndex: Int = 0
    @State private var pendingMentionInsert: PendingMentionInsert? = nil

    private let composerRowHeight: CGFloat = 36
    private var visiblePastedImages: [PastedChatImage] {
        store.editingMessageID == nil ? store.pastedImages : []
    }
    private var visibleZaloFiles: [ZaloPendingFile] {
        store.activeProviderID == .zalo && store.editingMessageID == nil ? (store.zaloSession?.pendingFiles ?? []) : []
    }

    private var theme: ConversationTheme? {
        let nativeTheme = store.activeHeader?.threadId == store.selectedThreadID ? store.activeHeader?.theme : nil
        if store.activeProviderID == .zalo, let palette = store.zaloSession?.zaloThemePalette {
            return palette.conversationTheme(darkMode: colorScheme == .dark) ?? nativeTheme
        }
        return nativeTheme
    }

    private var accent: Color {
        theme?.color(theme?.controls) ?? theme?.color(theme?.outgoing) ?? store.accentTheme.color
    }

    private var quickEmoji: String? {
        guard store.activeHeader?.threadId == store.selectedThreadID,
              let emoji = store.activeHeader?.customEmoji?.trimmingCharacters(in: .whitespacesAndNewlines),
              !emoji.isEmpty, emoji != "👍" else { return nil }
        return emoji
    }

    private var canMentionInActiveThread: Bool {
        guard store.editingMessageID == nil,
              store.capabilities.contains(.mentions),
              store.selectedThreadID != nil else { return false }
        if store.activeProviderID == .zalo && !store.activeThreadIsGroup {
            return false
        }
        return true
    }

    private var mentionCandidates: [MentionCandidate] {
        guard canMentionInActiveThread, let mentionQuery else { return [] }
        return MentionMatcher.candidates(
            participants: store.threadParticipants,
            isGroup: store.activeThreadIsGroup,
            query: mentionQuery.query,
            everyoneTitle: store.l10n.chat.mentionEveryoneTitle,
            everyoneSubtitle: store.l10n.chat.mentionEveryoneSubtitle
        )
    }

    private func selectMention(_ candidate: MentionCandidate) {
        guard let mentionQuery else { return }
        pendingMentionInsert = PendingMentionInsert(
            id: UUID(),
            queryRange: mentionQuery.range,
            candidate: candidate
        )
        self.mentionQuery = nil
        selectedMentionIndex = 0
    }

    private func submitCurrentDraft() {
        store.pendingDraftMentions = composerMentions.map(\.payload)
        composerMentions = []
        mentionQuery = nil
        selectedMentionIndex = 0
        store.sendCurrentDraft()
    }

    @ViewBuilder private var quickEmojiLabel: some View {
        if let emoji = quickEmoji {
            if let raw = store.activeHeader?.customEmojiImageURL,
               let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host != nil {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFit()
                } placeholder: {
                    MetaEmojiView(emoji: emoji, size: 22)
                }
                .frame(width: 23, height: 23)
            } else {
                MetaEmojiView(emoji: emoji, size: 22)
            }
        } else {
            SolarIcon(name: .like, size: 19)
                .foregroundStyle(accent)
        }
    }

    private func selectZaloSlashItem(_ item: ZaloSlashCommandItem) {
        if let query = zaloSlashQuery,
           let range = store.currentDraft.range(of: "/" + query, options: .backwards),
           range.upperBound == store.currentDraft.endIndex {
            switch item {
            case let .local(local):
                store.currentDraft.replaceSubrange(range, with: local.text)
            case let .remote(remote):
                store.currentDraft.replaceSubrange(range, with: remote.type == 0 ? remote.message.title : "")
                if remote.type == 1 {
                    store.zaloSession?.sendQuickMedia(remote)
                }
            }
        }
        zaloLocalSlashSuggestions = []
        zaloSlashSuggestions = []
        selectedZaloSlashIndex = 0
        isZaloSlashDismissed = false
    }

    private func openNewZaloQuickReply(prefillQuery: String? = nil) {
        let initialShortcut: String
        if let query = prefillQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
           !query.isEmpty,
           !query.contains(where: \.isWhitespace),
           !query.contains("/") {
            initialShortcut = query
        } else {
            initialShortcut = ""
        }
        showZaloQuickMessages = false
        editingZaloQuickReply = ZaloLocalQuickReply(
            id: UUID().uuidString,
            shortcut: initialShortcut,
            text: ""
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            if !zaloSuggestionQuery.isEmpty, !zaloStickerSuggestions.isEmpty, let zalo = store.zaloSession {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(zaloStickerSuggestions.prefix(8)) { item in
                            Button {
                                if let range = store.currentDraft.range(of: ":" + zaloSuggestionQuery, options: .backwards),
                                   range.upperBound == store.currentDraft.endIndex {
                                    store.currentDraft.removeSubrange(range)
                                }
                                zaloStickerSuggestions = []
                                zalo.sendPackSticker(item)
                            } label: {
                                Text(item.label.isEmpty ? item.stickerID : item.label)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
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
                    if store.capabilities.contains(.outboxResolution) {
                        Button(store.l10n.chat.checkedNotSent) {
                            store.resolveUncertainSendAsNotSent(uncertainSend)
                        }
                        .font(.googleSans(size: 10.5, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(accent)
                    }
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

                        if let attachment = ReplyPreview(message: reply).attachment, !attachment.url.isEmpty {
                            ReplyMediaThumbnail(attachment: attachment, size: CGSize(width: 36, height: 36), animate: false)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.l10n.replyingTo(reply.isOutgoing ? store.l10n.yourself : (reply.senderName.isEmpty ? store.l10n.messageWord : reply.senderName)))
                                .font(.googleSans(size: 12, weight: .semibold))
                            if ReplyPreview(message: reply).attachment == nil {
                                Text(ReplyPreview(message: reply).snippet)
                                    .font(.googleSans(size: 12))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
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
                        .help(store.l10n.chat.cancelReplyHelp)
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
                    .help(store.l10n.chat.cancelEditHelp)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .liquidGlassSurface(cornerRadius: 14, shadowRadius: 8, shadowY: 3)
                .padding(.horizontal, 10)
            }

            // Web-Matched Liquid Glass Composer Bar
            HStack(alignment: .bottom, spacing: 10) {
                HStack(spacing: 8) {
                    if store.activeProviderID == .zalo, let api = store.zaloSession?.api {
                        Button { showZaloQuickMessages.toggle() } label: {
                            SolarIcon(name: .chatRoundDots, size: 18)
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                        .help(store.l10n.chat.quickMessages)
                        .accessibilityLabel(store.l10n.chat.quickMessages)
                        .appPopover(isPresented: $showZaloQuickMessages, arrowEdge: .bottom) {
                            ZaloQuickMessagesPicker(api: api, accent: accent) { item in
                                if item.type == 1 {
                                    store.zaloSession?.sendQuickMedia(item)
                                } else {
                                    store.currentDraft += item.message.title
                                }
                                showZaloQuickMessages = false
                            } onSelectLocal: { item in
                                store.currentDraft += item.text
                                showZaloQuickMessages = false
                            } onAdd: {
                                openNewZaloQuickReply()
                            }
                        }
                    }
                    if store.capabilities.contains(.attachments) {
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

                    }

                    if store.activeProviderID == .zalo, let zalo = store.zaloSession, let api = zalo.api {
                        Button { showZaloContacts.toggle() } label: {
                            SolarIcon(name: .userID, size: 18)
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                        .help(store.l10n.chat.sendZaloCard)
                        .accessibilityLabel(store.l10n.chat.sendZaloCard)
                        .disabled(zalo.isSendingFile || store.selectedThreadID == nil)
                        .appPopover(isPresented: $showZaloContacts, arrowEdge: .bottom) {
                            ZaloContactPicker(api: api) { contact in
                                showZaloContacts = false
                                zalo.sendContactCard(contact)
                            }
                        }
                    }

                    if store.capabilities.contains(.stickers) {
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
                        .appPopover(isPresented: $isStickerPickerPresented, arrowEdge: .bottom) {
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

                    }

                    if store.capabilities.contains(.gifs) {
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
                        .appPopover(isPresented: $isGifPickerPresented, arrowEdge: .bottom) {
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

                    }

                    if store.capabilities.contains(.polls) && store.canCreatePollInActiveThread {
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
                        .appPopover(isPresented: $isPollComposerPresented, arrowEdge: .bottom) {
                            if store.activeProviderID == .whatsapp, let wa = store.session as? WhatsAppStore {
                                WhatsAppPollCreatorView(store: wa, onClose: { isPollComposerPresented = false })
                            } else {
                                PollCreationView(store: store, onClose: { isPollComposerPresented = false })
                            }
                        }
                    }
                }
                .frame(height: composerRowHeight)
                .disabled(store.isSendingPastedImages)
                .onChange(of: store.selectedThreadID) {
                    isStickerPickerPresented = false
                    isGifPickerPresented = false
                    isPollComposerPresented = false
                    composerMentions = []
                    mentionQuery = nil
                    selectedMentionIndex = 0
                    selectedZaloSlashIndex = 0
                    isZaloSlashDismissed = false
                    store.pendingDraftMentions = []
                }
                .onChange(of: composerMentions) { _, newValue in
                    store.pendingDraftMentions = newValue.map(\.payload)
                }
                .onChange(of: mentionCandidates.map(\.id)) { _, _ in
                    selectedMentionIndex = 0
                }

                // Native macOS text input (full Telex/VNI IME + Enter to send + Shift+Enter newline + auto-focus)
                VStack(alignment: .leading, spacing: 0) {
                    if !visibleZaloFiles.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 8) {
                                ForEach(visibleZaloFiles) { file in
                                    HStack {
                                        Image(systemName: "doc")
                                        Text(file.name).lineLimit(1)
                                        if file.uncertain {
                                            Button(store.l10n.chat.statusDeliveredShort) { store.zaloSession?.removePendingFile(file.id, delivered: true) }
                                            Button(store.l10n.chat.statusNotSentShort) { store.zaloSession?.confirmPendingFileNotSent(file.id) }
                                        } else {
                                            Button { store.zaloSession?.removePendingFile(file.id) } label: {
                                                Image(systemName: "xmark.circle.fill")
                                            }.buttonStyle(.plain)
                                        }
                                    }
                                    .font(.caption)
                                    .padding(7)
                                    .background(.quaternary, in: Capsule())
                                }
                            }.padding(.horizontal, 12).padding(.vertical, 4)
                        }.scrollIndicators(.hidden)
                    }
                    if !visiblePastedImages.isEmpty {
                        ScrollView(.horizontal) {
                            HStack(spacing: 0) {
                                ForEach(visiblePastedImages) { image in
                                    PastedImageThumbnail(image: image, canRemove: !store.isSendingPastedImages,
                                        removeLabel: store.l10n.chat.removeImage) {
                                        store.removePastedImage(image.id)
                                    }
                                    if store.activeProviderID == .zalo && image.state == .uncertain {
                                        VStack {
                                            Button(store.l10n.chat.statusDeliveredShort) { store.removePastedImage(image.id) }
                                            Button(store.l10n.chat.statusNotSentShort) { store.zaloSession?.confirmPastedImageNotSent(image.id) }
                                        }.font(.caption)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.top, 3)
                            .padding(.bottom, 3)
                        }
                        .scrollIndicators(.hidden)
                    }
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
                                set: { if !store.isSendingPastedImages { store.currentDraft = $0 } }
                            ),
                            mentions: $composerMentions,
                            dynamicHeight: $composerHeight,
                            placeholder: store.l10n.messagePlaceholder,
                            focusTrigger: store.composerFocusTrigger,
                            fontID: AppFontManager.shared.activeFontID,
                            isEditable: !store.isSendingPastedImages,
                            mentionsEnabled: canMentionInActiveThread,
                            isMentionPickerOpen: !mentionCandidates.isEmpty || (isZaloSlashPickerOpen && !zaloSlashItems.isEmpty),
                            pendingMentionInsert: pendingMentionInsert,
                            onMentionQueryChange: { query in
                                if mentionQuery?.query != query?.query || (query == nil) != (mentionQuery == nil) {
                                    selectedMentionIndex = 0
                                }
                                mentionQuery = query
                            },
                            onMentionMoveSelection: { delta in
                                if !mentionCandidates.isEmpty {
                                    let count = mentionCandidates.count
                                    selectedMentionIndex = (selectedMentionIndex + delta + count) % count
                                } else if isZaloSlashPickerOpen, !zaloSlashItems.isEmpty {
                                    let count = zaloSlashItems.count
                                    selectedZaloSlashIndex = (selectedZaloSlashIndex + delta + count) % count
                                }
                            },
                            onMentionConfirmSelection: {
                                if !mentionCandidates.isEmpty {
                                    let candidates = mentionCandidates
                                    let idx = min(max(0, selectedMentionIndex), candidates.count - 1)
                                    selectMention(candidates[idx])
                                } else if isZaloSlashPickerOpen, !zaloSlashItems.isEmpty {
                                    let items = zaloSlashItems
                                    let idx = min(max(0, selectedZaloSlashIndex), items.count - 1)
                                    selectZaloSlashItem(items[idx])
                                }
                            },
                            onMentionDismiss: {
                                if !mentionCandidates.isEmpty {
                                    mentionQuery = nil
                                    selectedMentionIndex = 0
                                } else if isZaloSlashPickerOpen {
                                    isZaloSlashDismissed = true
                                }
                            },
                            onSubmit: {
                                submitCurrentDraft()
                            },
                            onCancel: {
                                if store.replyingToMessage != nil {
                                    store.cancelReply()
                                }
                            },
                            onPasteImages: { images in store.addPastedImages(images) },
                            onPasteFiles: store.activeProviderID == .zalo ? { urls in store.zaloSession?.stageFiles(urls) } : nil
                        )
                        .frame(height: composerHeight)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 3)
                    .padding(.trailing, 34)
                    .frame(minHeight: composerRowHeight)
                    .allowsHitTesting(!store.isSendingPastedImages)
                }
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
                    .disabled(store.isSendingPastedImages)
                    .help(store.l10n.insertEmoji)
                    .accessibilityLabel(store.l10n.insertEmoji)
                    .appPopover(isPresented: $isEmojiPickerPresented, arrowEdge: .bottom) {
                        emojiPicker
                    }
                }
                .liquidGlassInputContainer(cornerRadius: 18, accent: accent)
                .background {
                    if let color = theme?.color(theme?.input) {
                        RoundedRectangle(cornerRadius: 18, style: .continuous).fill(color)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if !mentionCandidates.isEmpty {
                        let panelHeight = ComposerMentionPickerView.panelHeight(for: mentionCandidates.count)
                        ComposerMentionPickerView(
                            candidates: mentionCandidates,
                            selectedIndex: $selectedMentionIndex,
                            accent: accent,
                            onSelect: { selectMention($0) }
                        )
                        .offset(x: min(max(0, mentionQuery?.caretX ?? 0), 220), y: -(panelHeight + 8))
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    } else if isZaloSlashPickerOpen {
                        let items = zaloSlashItems
                        let panelHeight = ZaloSlashCommandPickerView.panelHeight(for: items.count)
                        ZaloSlashCommandPickerView(
                            items: items,
                            selectedIndex: $selectedZaloSlashIndex,
                            accent: accent,
                            emptyMessage: (zaloSlashQuery?.isEmpty == false)
                                ? "Không tìm thấy lệnh phù hợp"
                                : "Chưa có lệnh nào",
                            onSelect: { selectZaloSlashItem($0) },
                            onAdd: { openNewZaloQuickReply(prefillQuery: zaloSlashQuery) }
                        )
                        .offset(x: 0, y: -(panelHeight + 8))
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }

                // Send or Quick Reaction button
                if store.currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && visiblePastedImages.isEmpty && visibleZaloFiles.isEmpty {
                    Button {
                        store.sendQuickReaction()
                    } label: {
                        quickEmojiLabel
                    }
                    .buttonStyle(.plain)
                    .help(store.l10n.sendQuickReaction)
                    .accessibilityLabel(store.l10n.sendQuickReaction)
                    .frame(width: composerRowHeight, height: composerRowHeight)
                } else {
                    Button {
                        submitCurrentDraft()
                    } label: {
                        SolarIcon(name: .send, size: 21)
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isSendingPastedImages || visibleZaloFiles.contains(where: { $0.uncertain }) || (!visiblePastedImages.isEmpty &&
                        (!store.hasSendablePastedImages || store.isSendingFile || store.isSendingPickerMedia)))
                    .help(store.l10n.sendShortcut)
                    .accessibilityLabel(store.l10n.sendShortcut)
                    .frame(width: composerRowHeight, height: composerRowHeight)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background {
                if let color = theme?.color(theme?.composer) { color }
            }
        }
        .task(id: zaloSuggestionQuery) {
            let query = zaloSuggestionQuery
            zaloStickerSuggestions = []
            guard !query.isEmpty, let api = store.zaloSession?.api else { return }
            do {
                try await Task.sleep(for: .milliseconds(350))
                let result = try await api.searchStickers(query)
                guard !Task.isCancelled, zaloSuggestionQuery == query else { return }
                zaloStickerSuggestions = result.items
            } catch {}
        }
        .task(id: zaloSlashReloadKey) {
            selectedZaloSlashIndex = 0
            isZaloSlashDismissed = false
            zaloSlashSuggestions = []
            zaloLocalSlashSuggestions = []
            guard let query = zaloSlashQuery, let api = store.zaloSession?.api else { return }
            async let local = try? api.localQuickReplies()
            async let remote = try? api.quickMessages()
            let (localItems, remoteItems) = await (local, remote)
            guard !Task.isCancelled, zaloSlashQuery == query else { return }
            zaloLocalSlashSuggestions = (localItems ?? []).filter {
                query.isEmpty || $0.shortcut.localizedCaseInsensitiveContains(query)
            }
            zaloSlashSuggestions = (remoteItems ?? []).filter {
                ($0.type == 0 || $0.type == 1) && (query.isEmpty || $0.keyword.localizedCaseInsensitiveContains(query))
            }
        }
        .sheet(item: $editingZaloQuickReply) { item in
            if let api = store.zaloSession?.api {
                ZaloQuickReplyEditor(item: item, accent: accent) { value in
                    _ = try await api.saveLocalQuickReply(value)
                    zaloSlashReloadToken += 1
                }
            }
        }
        .animation(.easeOut(duration: 0.14), value: isZaloSlashPickerOpen)
        .animation(.easeOut(duration: 0.18), value: store.replyingToMessage?.id)
    }

    private var emojiPicker: some View {
        EmojiPickerView { emoji in
            NotificationCenter.default.post(name: .composerInsertEmoji, object: emoji)
        }
    }

    private func pickAndSendFile() {
        let panel = NSOpenPanel()
        let provider = store.activeProviderID
        panel.allowsMultipleSelection = provider == .zalo
        panel.canChooseDirectories = false
        panel.allowedContentTypes = provider == .instagram ? [.image, .movie, .audio] : [.image, .pdf, .data]
        panel.begin { response in
            guard response == .OK else { return }
            if provider == .zalo { store.zaloSession?.stageFiles(panel.urls) }
            else if let url = panel.url { store.sendFile(at: url) }
        }
    }
}
