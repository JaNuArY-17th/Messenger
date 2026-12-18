import SwiftUI

struct ConversationAvatarView: View {
    let urlString: String?
    let title: String
    let members: [ConversationAvatarMember]?
    let size: CGFloat

    var body: some View {
        let selected = Array((members ?? []).prefix(3))
        if (urlString == nil || urlString == ""), !selected.isEmpty {
            if selected.count == 1 {
                CachedAvatarView(urlString: selected[0].avatarURL, title: selected[0].name, size: size)
            } else {
                let diameter = size * 0.62
                ZStack {
                    ForEach(Array(selected.enumerated()), id: \.element.id) { index, member in
                        let point = position(index, count: selected.count)
                        CachedAvatarView(urlString: member.avatarURL, title: member.name, size: diameter)
                            .overlay { Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1) }
                            .position(x: size * point.x, y: size * point.y)
                    }
                }
                .frame(width: size, height: size)
            }
        } else {
            CachedAvatarView(urlString: urlString, title: title, size: size)
        }
    }

    private func position(_ index: Int, count: Int) -> CGPoint {
        if count == 2 { return index == 0 ? CGPoint(x: 0.34, y: 0.34) : CGPoint(x: 0.66, y: 0.66) }
        return [CGPoint(x: 0.5, y: 0.31), CGPoint(x: 0.30, y: 0.69), CGPoint(x: 0.70, y: 0.69)][index]
    }
}
