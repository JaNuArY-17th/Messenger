import Foundation

struct PastedChatImage: Identifiable, Sendable {
    enum State: Sendable { case ready, sending, uncertain }
    let id: UUID
    let data: Data
    let mimeType: String
    let filename: String
    var state: State = .ready
    var requestID = UUID()

    init(data: Data, mimeType: String, filename: String) {
        self.id = UUID()
        self.data = data
        self.mimeType = mimeType
        self.filename = filename
    }
}
