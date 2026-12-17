import SwiftUI

struct NavigationRailView: View {
    @Bindable var store: WorkspaceStore
    @Binding var isExpanded: Bool
    let onToggleExpand: () -> Void
    let onOpenSettings: () -> Void
    var onConnectProvider: (MessagingProviderID) -> Void = { _ in }
    @State private var isProfileMenuPresented = false
    @State private var profileSkeletonTimedOut = false
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var accent: Color { store.accentTheme.color }
    private var railWidth: CGFloat { isExpanded ? 190 : 50 }
    private var profileName: String {
        guard let name = store.profile?.name, !name.isEmpty else { return "Messenger" }
        return name
    }
    private var secondaryProfileLine: String? {
        if let nickname = store.profile?.nickname, !nickname.isEmpty {
            return nickname
        }
        if let username = store.profile?.username, !username.isEmpty {
            return username
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 8) {
            workspaceButton(title: store.l10n.text("Inbox chung", "Unified inbox"), icon: "tray.full", route: .unified)
            ForEach(store.connectedProviders) { provider in
                workspaceButton(title: provider.title, icon: "bubble.left.and.bubble.right", route: .provider(provider))
            }
            ForEach(store.availableProviders.filter { !store.connectedProviders.contains($0) }) { provider in
                Button {
                    onConnectProvider(provider)
                } label: {
                    if isExpanded {
                        Label("Connect \(provider.title)", systemImage: "plus.circle")
                            .lineLimit(1)
                    } else {
                        Image(systemName: "plus.circle").frame(width: 46, height: 46)
                    }
                }
                .buttonStyle(.plain)
                .help("Connect \(provider.title)")
            }
            Spacer(minLength: 12)

            footer
        }
        .padding(.horizontal, isExpanded ? 4 : 2)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(width: railWidth)
        .frame(maxHeight: .infinity)
        .task(id: store.authState == .ready && store.profile == nil) {
            guard store.authState == .ready && store.profile == nil else {
                profileSkeletonTimedOut = false
                return
            }
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            profileSkeletonTimedOut = true
        }
    }

    private func workspaceButton(title: String, icon: String, route: WorkspaceRoute) -> some View {
        let selected = store.route == route
        return Button {
            store.navigate(to: route)
        } label: {
            HStack(spacing: 12) {
                Group {
                    if route == .provider(.messenger) {
                        MessengerBubbleLogo(size: 23.1)
                    } else if case .provider(let provider) = route {
                        ProviderMark(provider: provider, size: 28)
                    } else {
                        Image(systemName: icon)
                    }
                }
                .frame(width: 28, height: 28)
                if isExpanded {
                    Text(title)
                        .font(.googleSans(size: 14, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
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
        .overlay(alignment: .topTrailing) {
            if case .provider(let provider) = route,
               let count = store.unreadMessages(for: provider), count > 0 {
                let diameter: CGFloat = count > 99 ? 25 : (count > 9 ? 21 : 18)
                Text(count > 99 ? "99+" : "\(count)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: diameter, height: diameter)
                    .background(Color.red, in: Circle())
                    .offset(x: 4, y: -5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        Group {
            if store.profile == nil && store.authState == .ready && !profileSkeletonTimedOut {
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
                if let profile = store.profile,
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
