import AppKit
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

enum ReactionBadgeStyle {
    static let height: CGFloat = 22
    static let cornerRadius: CGFloat = 11
    static let minSingleWidth: CGFloat = 22
    static let singleHorizontalPadding: CGFloat = 4
    static let multiHorizontalPadding: CGFloat = 6
    static let emojiFontSize: CGFloat = 12
    static let countFontSize: CGFloat = 11
    static let bubbleOverlap: CGFloat = 10
    static let bottomProtrusion: CGFloat = height - bubbleOverlap
    static let trailingOffset: CGFloat = 2
    static let borderWidth: CGFloat = 2

    struct Colors {
        let background: NSColor
        let cutoutBorder: NSColor
        let countText: NSColor
        let shadowOpacity: Float
    }

    static func nsColors(isDark: Bool) -> Colors {
        if isDark {
            return Colors(
                background: NSColor(srgbRed: 0.18, green: 0.18, blue: 0.19, alpha: 1),
                cutoutBorder: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1),
                countText: NSColor(white: 0.80, alpha: 1),
                shadowOpacity: 0.40
            )
        } else {
            return Colors(
                background: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                cutoutBorder: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1),
                countText: NSColor(white: 0.35, alpha: 1),
                shadowOpacity: 0.14
            )
        }
    }

    static func swiftUIBackground(isDark: Bool) -> Color {
        isDark ? Color(.sRGB, red: 0.18, green: 0.18, blue: 0.19, opacity: 1) : .white
    }

    static func swiftUICutoutBorder(isDark: Bool) -> Color {
        isDark
            ? Color(.sRGB, red: 0.11, green: 0.11, blue: 0.12, opacity: 1)
            : Color(.sRGB, white: 0.96, opacity: 1)
    }

    static func swiftUICountColor(isDark: Bool) -> Color {
        isDark ? Color(white: 0.80) : Color(white: 0.35)
    }

    static func frame(
        bubbleFrame: CGRect,
        isOutgoing: Bool,
        badgeWidth: CGFloat,
        containerWidth: CGFloat,
        sideInset: CGFloat = 16
    ) -> CGRect {
        let idealX = bubbleFrame.maxX - badgeWidth + trailingOffset
        let x: CGFloat
        if isOutgoing {
            x = min(containerWidth - sideInset - badgeWidth, idealX)
        } else {
            x = max(bubbleFrame.minX, idealX)
        }
        let y = bubbleFrame.maxY - bubbleOverlap
        return CGRect(x: x, y: y, width: badgeWidth, height: height)
    }
}

private struct ChatMovingKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var chatMoving: Bool {
        get { self[ChatMovingKey.self] }
        set { self[ChatMovingKey.self] = newValue }
    }
}
