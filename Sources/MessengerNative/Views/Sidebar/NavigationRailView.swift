import SwiftUI

struct NavigationRailView: View {
    @Bindable var store: MessengerStore
    @AppStorage("messenger.navigationRailExpanded") private var isExpanded = true

    private var accent: Color { store.accentTheme.color }
    private var railWidth: CGFloat { isExpanded ? 190 : 62 }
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
        .padding(.horizontal, isExpanded ? 8 : 6)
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
                        if !isExpanded && folder == .chats && store.unreadTotalCount > 0 {
                            Circle()
                                .fill(accent)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(.background, lineWidth: 1.5))
                                .offset(x: -1, y: 1)
                        }
                    }

                if isExpanded {
                    Text(folder.title)
                        .font(.system(size: 14, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if folder == .chats && store.unreadTotalCount > 0 {
                        Text(store.unreadTotalCount > 99 ? "99+" : "\(store.unreadTotalCount)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .frame(minWidth: 22, minHeight: 22)
                            .background(accent, in: Capsule())
                    }
                }
            }
            .foregroundStyle(selected ? accent : Color.primary.opacity(0.72))
            .padding(.horizontal, isExpanded ? 12 : 8)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(accent.opacity(0.15))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(folder.title)
        .accessibilityLabel(folder.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        Group {
            if isExpanded {
                HStack(spacing: 10) {
                    profileAvatar(size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profileName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                        Text("Account")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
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
        if let profile = store.messengerProfile, !profile.name.isEmpty || profile.avatarURL != nil {
            CachedAvatarView(urlString: profile.avatarURL, title: profile.name, size: size)
                .accessibilityLabel(profile.name.isEmpty ? "Messenger account" : profile.name)
        } else {
            SolarIcon(name: .userCircle, size: size)
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .accessibilityLabel("Messenger account")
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
                .background(Color.primary.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Collapse navigation" : "Expand navigation")
        .accessibilityLabel(isExpanded ? "Collapse navigation" : "Expand navigation")
    }
}
