import SwiftUI

struct ConversationAvatarView: View {
    let urlString: String?
    let title: String
    let members: [ConversationAvatarMember]?
    let size: CGFloat
    var memberCount: Int? = nil
    var fallbackColor: Color? = nil
    @State private var failedGroupURL: String?

    var body: some View {
        let selected = Array((members ?? []).prefix(4))
        let totalCount = max(memberCount ?? 0, selected.count)
        let showCountBadge = totalCount > 4
        let hasGroupURL = (urlString != nil && urlString != "") && failedGroupURL != urlString
        if !hasGroupURL, !selected.isEmpty {
            let maxAvatarTiles = showCountBadge ? min(3, selected.count) : selected.count
            let tileCount = showCountBadge ? maxAvatarTiles + 1 : maxAvatarTiles
            if tileCount == 1 && !showCountBadge {
                CachedAvatarView(urlString: selected[0].avatarURL, title: selected[0].name, size: size, fallbackColor: fallbackColor)
            } else {
                let diameter = tileCount >= 4 ? size * 0.54 : size * 0.62
                ZStack {
                    ForEach(0..<tileCount, id: \.self) { index in
                        let point = position(index, count: tileCount)
                        Group {
                            if showCountBadge && index == tileCount - 1 {
                                memberCountBadge(count: totalCount, diameter: diameter)
                            } else {
                                CachedAvatarView(urlString: selected[index].avatarURL, title: selected[index].name, size: diameter, fallbackColor: fallbackColor)
                            }
                        }
                        .overlay { Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1) }
                        .position(x: size * point.x, y: size * point.y)
                        .zIndex(Double(index))
                    }
                }
                .frame(width: size, height: size)
            }
        } else {
            CachedAvatarView(urlString: urlString, title: title, size: size, fallbackColor: fallbackColor, onLoadFailure: {
                if let urlString, !urlString.isEmpty {
                    failedGroupURL = urlString
                }
            })
        }
    }

    private func memberCountBadge(count: Int, diameter: CGFloat) -> some View {
        let label = count > 999 ? "999+" : "\(count)"
        let fontRatio: CGFloat = label.count >= 4 ? 0.32 : (label.count == 3 ? 0.36 : 0.42)
        return Circle()
            .fill(Color(nsColor: .tertiaryLabelColor).opacity(0.28))
            .frame(width: diameter, height: diameter)
            .overlay {
                Text(label)
                    .font(.system(size: diameter * fontRatio, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
    }

    private func position(_ index: Int, count: Int) -> CGPoint {
        if count == 2 {
            // Top-right (#0) lies beneath bottom-left (#1).
            return index == 0 ? CGPoint(x: 0.66, y: 0.34) : CGPoint(x: 0.34, y: 0.66)
        }
        if count == 3 {
            return [CGPoint(x: 0.5, y: 0.31), CGPoint(x: 0.30, y: 0.69), CGPoint(x: 0.70, y: 0.69)][index]
        }
        // Z-order lowest -> highest: bottom-left -> top-left -> top-right -> bottom-right.
        return [
            CGPoint(x: 0.30, y: 0.70),
            CGPoint(x: 0.30, y: 0.30),
            CGPoint(x: 0.70, y: 0.30),
            CGPoint(x: 0.70, y: 0.70),
        ][min(index, 3)]
    }
}
