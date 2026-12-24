import SwiftUI

struct ZaloAccountBar: View {
    @Bindable var adapter: ZaloAdapter
    @Environment(\.colorScheme) private var colorScheme
    private var store: ZaloStore { adapter.store }
    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 9) {
                ForEach(store.accountSlots) { slot in
                    let selected = slot.id == store.selectedAccountSlot
                    Button {
                        if !selected { Task { await adapter.selectSlot(slot.id) } }
                    } label: {
                        CachedAvatarView(urlString: slot.avatarURL, title: slot.name, size: 30)
                            .padding(2)
                            .overlay(Circle().stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
                            .overlay(alignment: .topTrailing) {
                                if let count = store.inactiveUnreadCounts[slot.id], count > 0 {
                                    Text("\(count)").font(.googleSans(size: 9, weight: .bold).monospacedDigit())
                                        .foregroundStyle(.white).padding(3)
                                        .background(.red, in: Capsule()).offset(x: 4, y: -3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(slot.name)
                }
                Button { Task { await adapter.addAccount() } } label: {
                    SolarIcon(name: .addCircle, size: 20)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Thêm tài khoản Zalo")
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.hidden)
    }
}
