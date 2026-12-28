import Foundation

@MainActor
protocol MediaSession: AnyObject {
    var gifCatalog: [RecentGIF] { get set }
    var gifCatalogErrorMessage: String? { get set }
    var isLoadingGifs: Bool { get set }
    var stickerCatalog: [StickerItem] { get set }
    func fetchStickerPack(_ id: String) async throws -> [PackSticker]
    func fetchStickerPacks() async throws -> [StickerPack]
    func isGiphyEnabled() async -> Bool
    func loadGifCatalog(force: Bool)
    func loadStickerCatalog(force: Bool)
    func searchGiphy(_ query: String) async throws -> [RemoteGIF]
    func searchPackStickers(_ query: String) async throws -> StickerSearchResult
    func sendGif(_ item: RecentGIF)
    func sendGiphy(_ item: RemoteGIF)
    func sendPackSticker(_ item: PackSticker)
    func sendSticker(_ item: StickerItem)
    func sendCustomSticker(fileURL: URL, width: Int, height: Int, sticker: CustomSticker)
}

extension MediaSession {
    func sendCustomSticker(fileURL: URL, width: Int, height: Int, sticker: CustomSticker) {
        if let composer = self as? any ComposerSession {
            composer.sendFile(at: fileURL)
        }
    }
}
