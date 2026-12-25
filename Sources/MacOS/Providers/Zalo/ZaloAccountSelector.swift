import SwiftUI

struct ZaloAccountOption {
    let id: String
    let name: String
    var avatarURL: String? = nil
}

extension ZaloAdapter {
    var connectedAccountOptions: [ZaloAccountOption] {
        connectedStores.compactMap { store in
            guard let id = store.account else { return nil }
            let slot = store.accountSlots.first { $0.accountID == id }
            let avatar = store.profile?.avatarURL.flatMap { $0.isEmpty ? nil : $0 } ?? slot?.avatarURL
            return ZaloAccountOption(id: id, name: store.profile?.name ?? slot?.name ?? id, avatarURL: avatar)
        }
    }
}

/// An account selector using the same menu surface as the inbox controls.
struct ZaloAccountSelector: View {
    let title: String
    let allTitle: String?
    let options: [ZaloAccountOption]
    @Binding var selection: String?
    let accent: Color
    @Environment(AppActionMenuController.self) private var menu
    @State private var anchor = CGRect.zero

    private var selectedTitle: String {
        options.first(where: { $0.id == selection })?.name ?? allTitle ?? title
    }

    var body: some View {
        Button {
            var actions: [AppMenuAction] = []
            if let allTitle {
                actions.append(AppMenuAction(title: allTitle, icon: .usersGroupRounded,
                                             isSelected: selection == nil, showsCheckmark: selection == nil) {
                    selection = nil
                })
            }
            actions += options.map { option in
                AppMenuAction(title: option.name, icon: .userCircle,
                              isSelected: selection == option.id, showsCheckmark: selection == option.id) {
                    selection = option.id
                }
            }
            menu.show(at: CGPoint(x: anchor.minX, y: anchor.maxY + 5), actions: actions, width: max(200, min(anchor.width, 300)))
        } label: {
            HStack(spacing: 6) {
                SolarIcon(name: .userCircle, size: 13)
                Text(selectedTitle).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .font(.googleSans(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .liquidGlassPill(accent: accent)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                Color.clear.onAppear { anchor = frame }
                    .onChange(of: frame) { _, value in anchor = value }
            }.allowsHitTesting(false)
        }
        .accessibilityLabel(title)
        .accessibilityValue(selectedTitle)
    }
}
