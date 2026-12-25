import Foundation

enum QuickChatEmoji {
    static func resolve(_ value: String?) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "👍" : trimmed
    }
}
