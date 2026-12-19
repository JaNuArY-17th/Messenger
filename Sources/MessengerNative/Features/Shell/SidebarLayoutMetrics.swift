import AppKit
import Foundation

/// Computes responsive minimum and maximum widths for the chat list sidebar
/// so the header title + chevron never wrap onto a second line on any platform,
/// folder, language, or custom font.
@MainActor
enum SidebarLayoutMetrics {
    static let defaultFloorWidth: CGFloat = 220
    static let defaultMaxWidth: CGFloat = 420
    static let minimumChatPaneWidth: CGFloat = 340

    static func minimumWidth(
        title: String,
        showsChevron: Bool,
        trailingButtonCount: Int,
        font: NSFont? = nil
    ) -> CGFloat {
        let resolvedFont = font ?? GoogleSansFont.nsFont(size: 20, weight: .bold)
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: resolvedFont]).width)
        let horizontalPadding: CGFloat = 28 // 14pt leading + 14pt trailing
        let chevronWidth: CGFloat = showsChevron ? 17 : 0 // 5pt spacing + ~12pt chevron.down
        let buttons = max(0, trailingButtonCount)
        let buttonsWidth = CGFloat(buttons) * 34 + CGFloat(max(0, buttons - 1)) * 6
        let minGapAndSafety: CGFloat = 16 // 12pt breathing room + 4pt kerning/subpixel safety
        return max(defaultFloorWidth, ceil(horizontalPadding + titleWidth + chevronWidth + buttonsWidth + minGapAndSafety))
    }

    static func maximumWidth(
        availableWidth: CGFloat,
        railWidth: CGFloat,
        infoWidth: CGFloat,
        minWidth: CGFloat
    ) -> CGFloat {
        let totalGaps: CGFloat = 24 + 12 + 12 + (infoWidth > 0 ? 12 : 0)
        let budget = availableWidth - railWidth - infoWidth - totalGaps - minimumChatPaneWidth
        return max(minWidth, min(defaultMaxWidth, budget))
    }
}
