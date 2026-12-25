import Foundation

extension MessengerStore {
    public internal(set) var isSendingFile: Bool {
        get { mediaService.isSendingFile }
        set { mediaService.isSendingFile = newValue }
        _modify { yield &mediaService.isSendingFile }
    }
    public var fileSendErrorMessage: String? {
        get { mediaService.fileSendErrorMessage }
        set { mediaService.fileSendErrorMessage = newValue }
        _modify { yield &mediaService.fileSendErrorMessage }
    }
    public internal(set) var stickerCatalog: [StickerItem] {
        get { mediaService.stickerCatalog }
        set { mediaService.stickerCatalog = newValue }
        _modify { yield &mediaService.stickerCatalog }
    }
    public internal(set) var gifCatalog: [RecentGIF] {
        get { mediaService.gifCatalog }
        set { mediaService.gifCatalog = newValue }
        _modify { yield &mediaService.gifCatalog }
    }
    public internal(set) var isLoadingStickers: Bool {
        get { mediaService.isLoadingStickers }
        set { mediaService.isLoadingStickers = newValue }
        _modify { yield &mediaService.isLoadingStickers }
    }
    public internal(set) var isLoadingGifs: Bool {
        get { mediaService.isLoadingGifs }
        set { mediaService.isLoadingGifs = newValue }
        _modify { yield &mediaService.isLoadingGifs }
    }
    public var stickerCatalogErrorMessage: String? {
        get { mediaService.stickerCatalogErrorMessage }
        set { mediaService.stickerCatalogErrorMessage = newValue }
        _modify { yield &mediaService.stickerCatalogErrorMessage }
    }
    public var gifCatalogErrorMessage: String? {
        get { mediaService.gifCatalogErrorMessage }
        set { mediaService.gifCatalogErrorMessage = newValue }
        _modify { yield &mediaService.gifCatalogErrorMessage }
    }
    public internal(set) var isSendingPickerMedia: Bool {
        get { mediaService.isSendingPickerMedia }
        set { mediaService.isSendingPickerMedia = newValue }
        _modify { yield &mediaService.isSendingPickerMedia }
    }
    var activePickerSendCount: Int {
        get { mediaService.activePickerSendCount }
        set { mediaService.activePickerSendCount = newValue }
        _modify { yield &mediaService.activePickerSendCount }
    }
    var stickerCatalogRequest: UUID? {
        get { mediaService.stickerCatalogRequest }
        set { mediaService.stickerCatalogRequest = newValue }
        _modify { yield &mediaService.stickerCatalogRequest }
    }
    var gifCatalogRequest: UUID? {
        get { mediaService.gifCatalogRequest }
        set { mediaService.gifCatalogRequest = newValue }
        _modify { yield &mediaService.gifCatalogRequest }
    }
    var pendingFileQueue: [PendingFileSend] {
        get { mediaService.pendingFileQueue }
        set { mediaService.pendingFileQueue = newValue }
        _modify { yield &mediaService.pendingFileQueue }
    }
    var failedMediaPayloadsByMessageID: [String: FailedMediaSendPayload] {
        get { mediaService.failedMediaPayloadsByMessageID }
        set { mediaService.failedMediaPayloadsByMessageID = newValue }
        _modify { yield &mediaService.failedMediaPayloadsByMessageID }
    }
    var pastedImagesByDraft: [String: [PastedChatImage]] {
        get { mediaService.pastedImagesByDraft }
        set { mediaService.pastedImagesByDraft = newValue }
        _modify { yield &mediaService.pastedImagesByDraft }
    }
    var pastedBatchTasks: [String: Task<Void, Never>] {
        get { mediaService.pastedBatchTasks }
        set { mediaService.pastedBatchTasks = newValue }
        _modify { yield &mediaService.pastedBatchTasks }
    }
}
