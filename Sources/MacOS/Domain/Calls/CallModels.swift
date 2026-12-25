import Foundation

enum CallKind: String, Sendable {
    case audio, video
}

struct CallDestination: Equatable, Sendable {
    let account: MessagingAccountID
    let threadID: String
    let title: String
    let url: URL
    let avatarURL: String?
}

enum CallPhase: Equatable {
    case preparing, signIn, listening, opening, incoming, inCall, unconfirmed, failed(String)
}
