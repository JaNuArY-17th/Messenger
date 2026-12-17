extension InboxFolder {
    var icon: SolarIconName {
        switch self {
        case .chats: return .chatRound
        case .marketplace: return .shop
        case .requests: return .inboxIn
        case .archive: return .inboxArchive
        }
    }
}
