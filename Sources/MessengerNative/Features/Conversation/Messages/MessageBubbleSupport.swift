import SwiftUI

struct CappedWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let cappedWidth = min(proposal.width ?? maxWidth, maxWidth)
        return subview.sizeThatFits(ProposedViewSize(width: cappedWidth, height: proposal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: bounds.height))
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(size)
        )
    }
}

struct ReactionSummary: Equatable {
    let displayedEmojis: [String]
    let totalCount: Int

    static func summarize(_ reactions: [MessageReaction]) -> ReactionSummary {
        let sorted = reactions.sorted { $0.count > $1.count }
        var seen = Set<String>()
        var emojis: [String] = []
        for reaction in sorted {
            let norm = normalizeEmoji(reaction.emoji)
            if seen.insert(norm).inserted {
                emojis.append(reaction.emoji)
                if emojis.count == 3 { break }
            }
        }
        let total = reactions.reduce(0) { $0 + max(1, $1.count) }
        return ReactionSummary(displayedEmojis: emojis, totalCount: total)
    }

    static func normalizeEmoji(_ emoji: String) -> String {
        emoji.replacingOccurrences(of: "\u{FE0F}", with: "")
    }
}

private struct ChatMovingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var chatMoving: Bool {
        get { self[ChatMovingKey.self] }
        set { self[ChatMovingKey.self] = newValue }
    }
}
