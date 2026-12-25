import Foundation

struct PendingFileSend: Sendable {
    enum Source: Sendable {
        case file(URL)
        case data(Data, filename: String, mimeType: String)
    }

    let source: Source
    let threadID: String
    let requestID: String
    let optimisticID: String

    init(source: Source, threadID: String, requestID: String = UUID().uuidString, optimisticID: String? = nil) {
        self.source = source
        self.threadID = threadID
        self.requestID = requestID
        self.optimisticID = optimisticID ?? "opt_media_\(requestID)"
    }
}

enum FailedMediaSendPayload: Sendable {
    case file(url: URL, threadID: String)
    case data(data: Data, filename: String, mimeType: String, threadID: String)
    case sticker(item: StickerItem, threadID: String, reply: Message? = nil)
    case packSticker(item: PackSticker, threadID: String, reply: Message? = nil)
    case gif(item: RecentGIF, threadID: String)
    case giphy(item: RemoteGIF, threadID: String)
}
