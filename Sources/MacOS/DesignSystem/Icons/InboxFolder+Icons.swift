extension InboxFolder {
    var icon: SolarIconName {
        switch self {
        case .chats: return .chatRound
        case .contacts: return .usersGroupRounded
        case .hidden: return .shieldLock
        case .marketplace: return .shop
        case .requests: return .inboxIn
        case .archive: return .inboxArchive
        }
    }
}
