import SwiftUI

struct ProviderMark: View {
    let provider: MessagingProviderID
    var size: CGFloat = 18

    var body: some View {
        Group {
            switch provider {
            case .messenger:
                MessengerBubbleLogo(size: size)
            case .instagram:
                InstagramBrandMark(size: size)
            case .zalo:
                brandImage("provider-zalo")
                    .frame(width: size, height: size)
                    .background(Color(red: 0, green: 0.38, blue: 1), in: RoundedRectangle(cornerRadius: size * 0.25))
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func brandImage(_ name: String) -> some View {
        if let image = NativeResourceLoader.loadImage(named: name, ext: "svg") {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white)
                .frame(width: size * 0.74, height: size * 0.74)
        }
    }
}

struct InboxFolderTitle: View {
    let store: WorkspaceStore
    @Environment(AppActionMenuController.self) private var menu
    @State private var anchor = CGRect.zero

    var body: some View {
        Button {
            let actions = InboxFolder.allCases.filter { $0 != .marketplace && (store.capabilities.contains(.conversationManagement) || $0 == .chats || ($0 == .requests && store.capabilities.contains(.messageRequests))) }.map { folder in
                AppMenuAction(title: store.l10n.folderTitle(folder), icon: folder.icon,
                              isSelected: store.selectedFolder == folder) {
                    store.switchFolder(folder)
                }
            }
            menu.show(at: CGPoint(x: anchor.minX, y: anchor.maxY + 5), actions: actions, width: 180)
        } label: {
            HStack(spacing: 5) {
                Text(store.l10n.folderTitle(store.selectedFolder))
                    .font(.googleSans(size: 20, weight: .bold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            GeometryReader { geometry in
                let frame = geometry.frame(in: .global)
                Color.clear
                    .onAppear { anchor = frame }
                    .onChange(of: frame) { _, value in anchor = value }
            }
            .allowsHitTesting(false)
        }
        .accessibilityHint(store.l10n.text("Chọn thư mục", "Choose folder"))
    }
}

struct InboxFilterPill: View {
    let title: String
    let isSelected: Bool
    let accent: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.googleSans(size: 11.5, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? accent : .secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .liquidGlassPill(selected: isSelected, accent: accent)
        }
        .buttonStyle(.plain)
    }
}

struct InboxCollapseButton: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary.opacity(0.85))
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08), in: Circle())
                .overlay {
                    if liquidGlassEnabled {
                        Circle().fill(.ultraThinMaterial).opacity(0.28)
                    }
                }
        }
        .buttonStyle(.plain)
        .help("Hide chat list")
        .accessibilityLabel("Hide chat list")
    }
}

struct InstagramBrandMark: View {
    let size: CGFloat
    @MainActor private static let glyph = NativeResourceLoader.loadImage(named: "instagram-glyph", ext: "png")
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.32, green: 0.22, blue: 0.83), .purple, .pink, .orange, .yellow],
                                     startPoint: .topTrailing, endPoint: .bottomLeading))
            if let image = Self.glyph {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: size * 0.76, height: size * 0.76)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
