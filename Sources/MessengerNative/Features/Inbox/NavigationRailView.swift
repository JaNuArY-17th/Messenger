import SwiftUI

struct NavigationRailView: View {
    @Bindable var store: MessengerStore
    let onOpenSettings: () -> Void
    @AppStorage("messenger.navigationRailExpanded") private var isExpanded = true
    @State private var isProfileMenuPresented = false
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var accent: Color { store.accentTheme.color }
    private var railWidth: CGFloat { isExpanded ? 190 : 50 }
    private var profileName: String {
        guard let name = store.messengerProfile?.name, !name.isEmpty else { return "Messenger" }
        return name
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(InboxFolder.allCases) { folder in
                folderButton(folder)
            }

            Spacer(minLength: 12)

            footer
        }
        .padding(.horizontal, isExpanded ? 4 : 2)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(width: railWidth)
        .frame(maxHeight: .infinity)
        .animation(.easeInOut(duration: 0.18), value: isExpanded)
    }

    private func folderButton(_ folder: InboxFolder) -> some View {
        let selected = store.selectedFolder == folder
        return Button {
            store.switchFolder(folder)
        } label: {
            HStack(spacing: 12) {
                SolarIcon(name: folder.icon, size: 18)
                    .frame(width: 28, height: 28)
                    .overlay(alignment: .topTrailing) {
                        if liquidGlassEnabled && !isExpanded && folder == .chats && store.unreadTotalCount > 0 {
                            Circle()
                                .fill(accent)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(.background, lineWidth: 1.5))
                                .offset(x: -1, y: 1)
                        }
                    }

                if isExpanded {
                    Text(store.l10n.folderTitle(folder))
                        .font(.googleSans(size: 14, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if folder == .chats && store.unreadTotalCount > 0 {
                        Text(store.unreadTotalCount > 99 ? "99+" : "\(store.unreadTotalCount)")
                            .font(.googleSans(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(accent, in: Capsule())
                    }
                }
            }
            .foregroundStyle(selected ? (liquidGlassEnabled ? accent : .white) : Color.primary.opacity(0.72))
            .padding(.horizontal, isExpanded ? 8 : 0)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: isExpanded ? .leading : .center)
            .frame(width: isExpanded ? nil : 46, height: isExpanded ? nil : 46)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(liquidGlassEnabled ? accent.opacity(0.15) : accent)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(store.l10n.folderTitle(folder))
        .accessibilityLabel(store.l10n.folderTitle(folder))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        Group {
            if isExpanded {
                HStack(spacing: 10) {
                    profileAvatar(size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profileName)
                            .font(.googleSans(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        if let username = store.messengerProfile?.username, !username.isEmpty {
                            Text(username)
                                .font(.googleSans(size: 11, weight: .regular))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let nickname = store.messengerProfile?.nickname, !nickname.isEmpty {
                            Text(nickname)
                                .font(.googleSans(size: 10, weight: .regular))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    collapseButton
                }
                .padding(.horizontal, 4)
            } else {
                VStack(spacing: 12) {
                    profileAvatar(size: 34)
                    collapseButton
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func profileAvatar(size: CGFloat) -> some View {
        Button {
            isProfileMenuPresented.toggle()
        } label: {
            Group {
                if let profile = store.messengerProfile,
                   !profile.name.isEmpty || profile.avatarURL != nil || profile.username != nil || profile.nickname != nil {
                    CachedAvatarView(urlString: profile.avatarURL, title: profile.name, size: size)
                } else {
                    SolarIcon(name: .userCircle, size: size)
                        .foregroundStyle(.secondary)
                        .frame(width: size, height: size)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Account menu")
        .accessibilityLabel("Account menu")
        .popover(isPresented: $isProfileMenuPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(profileName)
                        .font(.googleSans(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if let username = store.messengerProfile?.username, !username.isEmpty {
                        Text(username)
                            .font(.googleSans(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    if let nickname = store.messengerProfile?.nickname, !nickname.isEmpty {
                        Text(nickname)
                            .font(.googleSans(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    isProfileMenuPresented = false
                    onOpenSettings()
                } label: {
                    Label(store.l10n.settings, systemImage: "gearshape")
                        .font(.googleSans(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)

                Divider()

                Button(role: .destructive) {
                    isProfileMenuPresented = false
                    store.engine.clearSessionData()
                } label: {
                    Label(store.l10n.signOut, systemImage: "rectangle.portrait.and.arrow.right")
                        .font(.googleSans(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .frame(width: 210)
        }
    }

    private var collapseButton: some View {
        Button {
            isExpanded.toggle()
        } label: {
            SolarIcon(name: isExpanded ? .panelLeftClose : .panelLeftOpen, size: 14)
                .frame(width: 36, height: 36)
                .foregroundStyle(.secondary)
                .contentShape(Circle())
                .background(liquidGlassEnabled ? Color.primary.opacity(0.08) : Color(nsColor: .controlBackgroundColor), in: Circle())
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Collapse navigation" : "Expand navigation")
        .accessibilityLabel(isExpanded ? "Collapse navigation" : "Expand navigation")
    }
}
