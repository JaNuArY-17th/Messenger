import SwiftUI

struct ZaloAccountBar: View {
    let store: ZaloStore
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 9) {
                ForEach(store.accountSlots) { slot in
                    let selected = slot.id == store.selectedAccountSlot
                    Button {
                        if !selected { Task { await store.switchAccountSlot(slot.id) } }
                    } label: {
                        CachedAvatarView(urlString: slot.avatarURL, title: slot.name, size: 30)
                            .padding(2)
                            .overlay(Circle().stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
                            .overlay(alignment: .topTrailing) {
                                if let count = store.inactiveUnreadCounts[slot.id], count > 0 {
                                    Text("\(count)").font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.white).padding(3)
                                        .background(.red, in: Capsule()).offset(x: 4, y: -3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(slot.name)
                }
                Button { Task { await store.switchAccountSlot() } } label: {
                    Image(systemName: "plus.circle").font(.system(size: 22)).frame(width: 34, height: 34)
                }
                .buttonStyle(LiquidGlassCompactButtonStyle())
                .help("Thêm tài khoản Zalo")
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }
}
