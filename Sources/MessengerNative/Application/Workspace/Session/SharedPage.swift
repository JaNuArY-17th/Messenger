import Foundation

struct SharedCursor: Hashable {
    var timestamp: Int64?
    var id: String?
    var token: String?
}

struct SharedPage {
    let messages: [Message]
    let next: SharedCursor?
    var restore = false

    init(_ messages: [Message], more: Bool, token: String? = nil, restore: Bool = false) {
        self.messages = messages
        self.restore = restore
        next =
            more
            ? SharedCursor(timestamp: messages.first?.timestampMs, id: messages.first?.id, token: token)
            : nil
    }
}
