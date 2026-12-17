import Foundation

extension WorkspaceStore {
    var gifCatalog: [RecentGIF] {
        get { session.gifCatalog }
        set { session.gifCatalog = newValue }
    }
    var gifCatalogErrorMessage: String? {
        get { session.gifCatalogErrorMessage }
        set { session.gifCatalogErrorMessage = newValue }
    }
    var isLoadingGifs: Bool {
        get { session.isLoadingGifs }
        set { session.isLoadingGifs = newValue }
    }
    var stickerCatalog: [StickerItem] {
        get { session.stickerCatalog }
        set { session.stickerCatalog = newValue }
    }
    func fetchStickerPack(_ id: String) async throws -> [PackSticker] {
        try await session.fetchStickerPack(id)
    }
    func fetchStickerPacks() async throws -> [StickerPack] {
        try await session.fetchStickerPacks()
    }
    func isGiphyEnabled() async -> Bool {
        await session.isGiphyEnabled()
    }
    func loadGifCatalog(force: Bool = false) {
        session.loadGifCatalog(force: force)
    }
    func loadStickerCatalog(force: Bool = false) {
        session.loadStickerCatalog(force: force)
    }
    func searchGiphy(_ query: String) async throws -> [RemoteGIF] {
        try await session.searchGiphy(query)
    }
    func searchPackStickers(_ query: String) async throws -> StickerSearchResult {
        try await session.searchPackStickers(query)
    }
    func sendGif(_ item: RecentGIF) {
        session.sendGif(item)
    }
    func sendGiphy(_ item: RemoteGIF) {
        session.sendGiphy(item)
    }
    func sendPackSticker(_ item: PackSticker) {
        session.sendPackSticker(item)
    }
    func sendSticker(_ item: StickerItem) {
        session.sendSticker(item)
    }
}
