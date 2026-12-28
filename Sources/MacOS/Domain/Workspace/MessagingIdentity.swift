import Foundation

enum MessagingProviderID: String, CaseIterable, Codable, Sendable, Identifiable {
    case messenger, instagram, zalo, telegram, whatsapp

    var id: Self { self }
    var title: String {
        switch self {
        case .messenger: "Messenger"
        case .instagram: "Instagram"
        case .zalo: "Zalo"
        case .telegram: "Telegram"
        case .whatsapp: "WhatsApp"
        }
    }
}

struct MessagingAccountID: Hashable, Codable, Sendable {
    let provider: MessagingProviderID
    let value: String
}

struct WorkspaceConversationID: Hashable, Codable, Sendable {
    let account: MessagingAccountID
    let value: String
    var storageKey: String { "\(account.provider.rawValue):\(account.value):\(value)" }
}

struct WorkspaceConversation: Identifiable, Hashable, Sendable {
    let id: WorkspaceConversationID
    let conversation: Conversation
}

struct ZaloAccountAvatar: Equatable {
    let account: MessagingAccountID
    let name: String
    let url: String?
}

enum WorkspaceRoute: Hashable, Sendable {
    case unified
    case provider(MessagingProviderID)

    func navigationIndex(in order: [MessagingProviderID]) -> Int {
        switch self {
        case .unified: 0
        case .provider(let provider): (order.firstIndex(of: provider) ?? 0) + 1
        }
    }

    var navigationIndex: Int {
        navigationIndex(in: MessagingProviderID.allCases)
    }
}

enum SidebarAction {
    case read, mute(Bool), archive, delete, block(Bool), profile
}

struct WorkspaceInbox {
    static func sorted(
        _ conversations: [WorkspaceConversation],
        query: String = "",
        unreadOnly: Bool = false,
        pinnedStorageKeys: [String] = [],
        zaloAccountID: String? = nil,
        zaloAccountIDs: Set<String> = []
    ) -> [WorkspaceConversation] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = conversations.filter {
            (!unreadOnly || $0.conversation.isUnread) &&
            ($0.id.account.provider != .zalo || zaloAccountID == nil || $0.id.account.value == zaloAccountID) &&
            ($0.id.account.provider != .zalo || zaloAccountIDs.isEmpty || zaloAccountIDs.contains($0.id.account.value)) &&
            (query.isEmpty || $0.conversation.title.localizedCaseInsensitiveContains(query) ||
             $0.conversation.snippet.localizedCaseInsensitiveContains(query))
        }
        let rank = Dictionary(pinnedStorageKeys.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        let pinned = filtered.filter { rank[$0.id.storageKey] != nil }.sorted {
            rank[$0.id.storageKey, default: 0] < rank[$1.id.storageKey, default: 0]
        }
        let unpinned = filtered.filter { rank[$0.id.storageKey] == nil }.sorted {
            let lhs = $0.conversation.lastActivityTimestampMs ?? 0
            let rhs = $1.conversation.lastActivityTimestampMs ?? 0
            if lhs != rhs { return lhs > rhs }
            if $0.id.account.provider != $1.id.account.provider {
                return $0.id.account.provider.rawValue < $1.id.account.provider.rawValue
            }
            if $0.id.account.value != $1.id.account.value { return $0.id.account.value < $1.id.account.value }
            return $0.id.value < $1.id.value
        }
        return pinned + unpinned
    }
}
