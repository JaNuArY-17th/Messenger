import SwiftUI

struct NavigationRailView: View {
    @Bindable var store: MessengerStore
    @Binding var isExpanded: Bool
    let onToggleExpand: () -> Void
    let onOpenSettings: () -> Void
    @State private var isProfileMenuPresented = false
    @State private var profileSkeletonTimedOut = false
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var accent: Color { store.accentTheme.color }
    private var visibleFolders: [InboxFolder] {
        InboxFolder.allCases.filter { $0 != .marketplace }
    }
    private var railWidth: CGFloat { isExpanded ? 190 : 50 }
    private var profileName: String {
        guard let name = store.messengerProfile?.name, !name.isEmpty else { return "Messenger" }
        return name
    }
    private var secondaryProfileLine: String? {
        if let nickname = store.messengerProfile?.nickname, !nickname.isEmpty {
            return nickname
        }
        if let username = store.messengerProfile?.username, !username.isEmpty {
            return username
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 8) {
            ForEach(visibleFolders) { folder in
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
        .clipped()
        .task(id: store.authState == .ready && store.messengerProfile == nil) {
            guard store.authState == .ready && store.messengerProfile == nil else {
                profileSkeletonTimedOut = false
                return
            }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            profileSkeletonTimedOut = true
        }
    }

    private func folderButton(_ folder: InboxFolder) -> some View {
        let selected = store.selectedFolder == folder
        let showsBadge = !isExpanded && folder == .chats && store.unreadTotalCount > 0
        let badgeSize: CGFloat = store.unreadTotalCount > 99 ? 14 : (store.unreadTotalCount > 9 ? 11 : 9)
        return Button {
            store.switchFolder(folder)
        } label: {
            HStack(spacing: 12) {
                SolarIcon(name: folder.icon, size: 18)
                    .frame(width: 28, height: 28)
                    .mask {
                        Rectangle()
                            .overlay(alignment: .topTrailing) {
                                if showsBadge {
                                    Circle().frame(width: badgeSize, height: badgeSize)
                                        .offset(x: 4, y: -4)
                                        .blendMode(.destinationOut)
                                }
                            }
                            .compositingGroup()
                    }
                    .overlay(alignment: .topTrailing) {
                        if showsBadge {
                            ZStack {
                                Circle().fill(accent)
                                Text(store.unreadTotalCount > 99 ? "99+" : "\(store.unreadTotalCount)")
                                    .font(.googleSans(size: store.unreadTotalCount > 99 ? 5 : 6, weight: .bold))
                                    .foregroundStyle(.white)
                                    .fixedSize()
                            }
                                .frame(width: badgeSize, height: badgeSize)
                                .offset(x: 4, y: -4)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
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
        .accessibilityValue(folder == .chats && store.unreadTotalCount > 0 ? "\(store.unreadTotalCount)" : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        Group {
            if store.messengerProfile == nil && store.authState == .ready && !profileSkeletonTimedOut {
                if isExpanded {
                    HStack(spacing: 10) {
                        SkeletonCircle(size: 34)
                        VStack(alignment: .leading, spacing: 5) {
                            SkeletonBone(width: 82, height: 11, cornerRadius: 4)
                            SkeletonBone(width: 58, height: 9, cornerRadius: 4)
                        }
                        Spacer(minLength: 0)
                        collapseButton
                    }
                    .padding(.horizontal, 4)
                } else {
                    VStack(spacing: 12) {
                        SkeletonCircle(size: 34)
                        collapseButton
                    }
                }
            } else if isExpanded {
                HStack(spacing: 10) {
                    profileAvatar(size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profileName)
                            .font(.googleSans(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        if let secondary = secondaryProfileLine, !secondary.isEmpty {
                            Text(secondary)
                                .font(.googleSans(size: 11, weight: .regular))
                                .foregroundStyle(.secondary)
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
                    CachedAvatarView(urlString: profile.avatarURL, title: profile.name, size: size, onLoadFailure: {
                        store.refreshProfileAvatar()
                    })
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
                Text(profileName)
                    .font(.googleSans(size: 13.5, weight: .semibold))
                    .lineLimit(1)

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
                    store.signOut()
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
            onToggleExpand()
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
