import Foundation
import Observation

@MainActor
@Observable
final class MediaService {
    var isSendingFile = false
    var fileSendErrorMessage: String?
    var stickerCatalog: [StickerItem] = []
    var gifCatalog: [RecentGIF] = []
    var isLoadingStickers = false
    var isLoadingGifs = false
    var stickerCatalogErrorMessage: String?
    var gifCatalogErrorMessage: String?
    var isSendingPickerMedia = false
    var activePickerSendCount = 0
    var stickerCatalogRequest: UUID?
    var gifCatalogRequest: UUID?
    var pendingFileQueue: [PendingFileSend] = []
    var failedMediaPayloadsByMessageID: [String: FailedMediaSendPayload] = [:]
    var pastedImagesByDraft: [String: [PastedChatImage]] = [:]
    var pastedBatchTasks: [String: Task<Void, Never>] = [:]
}
