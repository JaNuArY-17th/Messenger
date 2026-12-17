import Foundation

struct PendingFileSend: Sendable {
    enum Source: Sendable {
        case file(URL)
        case data(Data, filename: String, mimeType: String)
    }

    let source: Source
    let threadID: String
}
