import Foundation

extension InstagramStore {
    private func loadStickerSections(force: Bool = false) async throws -> [InstagramStickerSection] {
        if !force, !stickerSections.isEmpty { return stickerSections }
        guard let api else { throw BackendAPIError.notReady }
        let sections = try await api.stickers()
        stickerSections = sections
        return sections
    }
    func fetchStickerPacks() async throws -> [StickerPack] {
        try await loadStickerSections().map { StickerPack(id: $0.id, name: $0.name) }
    }
    func fetchStickerPack(_ id: String) async throws -> [PackSticker] {
        try await loadStickerSections().first { $0.id == id }?.items ?? []
    }
    func searchPackStickers(_ query: String) async throws -> StickerSearchResult {
        let items = try await loadStickerSections().flatMap(\.items).filter {
            $0.label.localizedCaseInsensitiveContains(query) || $0.packID.localizedCaseInsensitiveContains(query)
        }
        return StickerSearchResult(items: items, partial: false)
    }
    func loadStickerCatalog(force: Bool) {
        Task {
            guard let sections = try? await loadStickerSections(force: force) else { return }
            stickerCatalog = sections.flatMap(\.items).prefix(24).map {
                StickerItem(stickerID: $0.stickerID, attachmentID: $0.url, mimeType: "image/webp",
                    width: Int64($0.width), height: Int64($0.height), updatedAt: nil)
            }
        }
    }
    func sendPackSticker(_ item: PackSticker) { sendInstagramSticker(item.stickerID) }
    func sendSticker(_ item: StickerItem) { sendInstagramSticker(item.stickerID) }
    private func sendInstagramSticker(_ sticker: String) {
        guard !isSendingPickerMedia else { return }
        guard let id = selectedThreadID, !id.hasPrefix("new-"), activeThread?.folder != "pending", let api else {
            fileSendErrorMessage = "Open an accepted conversation before sending a sticker."
            return
        }
        let reply = replyingToMessage
        let current = generation
        isSendingPickerMedia = true
        Task {
            defer { if generation == current { isSendingPickerMedia = false } }
            do {
                let state = try await api.sendSticker(sticker, thread: id, requestID: UUID().uuidString, replyTo: reply?.id)
                guard state == "sent" else { throw InstagramError.uncertainSend }
                guard generation == current else { return }
                if selectedThreadID == id, replyingToMessage?.id == reply?.id { replyingToMessage = nil }
                await loadMessages(id, refresh: true)
                await refreshInbox()
            } catch {
                guard generation == current else { return }
                fileSendErrorMessage = error.localizedDescription
                await refreshOutbox()
            }
        }
    }
}
