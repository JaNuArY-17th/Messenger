import SwiftUI

struct NavigationRailView: View {
    @Bindable var store: MessengerStore
    @Binding var isChatListCollapsed: Bool
    let expanded: Bool
    let canExpand: Bool
    let toggleRail: () -> Void
    @State private var hoveredFolder: InboxFolder?
    @State private var showAccount = false
    let onOpenSettings: () -> Void
    @Environment(\.colorScheme) private var scheme
    private var palette: MessengerDesktop { MessengerDesktop(scheme: scheme) }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        VStack(spacing: 0) {
            ForEach(InboxFolder.allCases) { folder in
                let selected = store.selectedFolder == folder
                let title = store.l10n.folderTitle(folder)
                Button { selectFolder(folder) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: symbol(for: folder))
                            .frame(width: MessengerDesktop.railWidth, height: 52)
                            .overlay(alignment: .topTrailing) {
                                if folder == .chats && store.unreadTotalCount > 0 {
                                    Circle().fill(.red).frame(width: 10, height: 10)
                                        .padding(.top, 8).padding(.trailing, 7)
                                }
                            }
                        if expanded {
                            Text(title).font(.system(size: 14, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                    .foregroundStyle(selected ? Color.primary : palette.secondary)
                    .background(selected ? palette.selection : hoveredFolder == folder ? Color.primary.opacity(0.05) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .help(title)
                .accessibilityLabel(title)
                .accessibilityValue(folder == .chats ? store.l10n.filterUnread(store.unreadTotalCount) : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onHover { hovering in hoveredFolder = hovering ? folder : nil }
            }

            Spacer()
            Button { showAccount.toggle() } label: {
                CachedAvatarView(urlString: store.messengerProfile?.avatarURL,
                                 title: store.messengerProfile?.name ?? "Messenger", size: 32)
                    .frame(width: 44, height: 52)
                    .contentShape(Rectangle())
            }
            .popover(isPresented: $showAccount, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.messengerProfile?.name ?? "Messenger")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(8)
                    Divider().padding(.vertical, 4)
                    menuItem(store.l10n.settings, icon: "gearshape", action: onOpenSettings)
                    menuItem(store.l10n.text("Trợ giúp", "Help"), icon: "questionmark.circle") {
                        if let url = URL(string: "https://www.facebook.com/help/messenger-app/") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    menuItem(store.l10n.signOut, icon: "rectangle.portrait.and.arrow.right") {
                        store.signOut()
                    }
                }
                .padding(8)
                .frame(width: 228)
            }
            .help(store.l10n.account)
            .accessibilityLabel(store.l10n.account)
            if canExpand {
                let title = expanded ? store.l10n.text("Thu gọn", "Collapse navigation") : store.l10n.text("Mở rộng", "Expand navigation")
                Button(action: toggleRail) {
                    Image(systemName: expanded ? "sidebar.leading" : "sidebar.left")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 36, height: 36)
                        .background(palette.field, in: Circle())
                }
                .help(title)
                .accessibilityLabel(title)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 20, weight: .medium))
        .foregroundStyle(palette.secondary)
        .padding(.top, 16) // Keep the first icon below the macOS window controls.
        .frame(maxHeight: .infinity)
    }

    private func selectFolder(_ folder: InboxFolder) {
        isChatListCollapsed = false
        store.setUnreadFilter(false)
        store.searchQuery = ""
        store.remoteSearchResults = []
        if store.selectedFolder != folder { store.switchFolder(folder) }
    }

    private func menuItem(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            showAccount = false
            action()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18)
                Text(title)
                Spacer()
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary)
            .padding(9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func symbol(for folder: InboxFolder) -> String {
        switch folder {
        case .chats: "bubble.left.fill"
        case .marketplace: "storefront.fill"
        case .requests: "ellipsis.bubble.fill"
        case .archive: "archivebox.fill"
        }
    }
}
