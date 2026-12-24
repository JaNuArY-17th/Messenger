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
                ZaloBrandMark(size: size)
            }
        }
        .accessibilityHidden(true)
    }

}

struct ZaloBrandMark: View {
    let size: CGFloat

    var body: some View {
        PlatformRasterLogo(name: "zalo-logo", size: size)
    }
}

struct InboxFolderTitle: View {
    let store: WorkspaceStore
    @Environment(AppActionMenuController.self) private var menu
    @State private var anchor = CGRect.zero

    var body: some View {
        Button {
            let actions = InboxFolder.allCases.filter {
                if $0 == .hidden { return store.activeProviderID == .zalo }
                return $0 != .marketplace && (
                    store.capabilities.contains(.conversationManagement) ||
                    $0 == .chats ||
                    ($0 == .contacts && store.capabilities.contains(.contacts)) ||
                    ($0 == .requests && store.capabilities.contains(.messageRequests))
                )
            }.map { folder in
                AppMenuAction(title: store.l10n.folderTitle(folder), icon: folder.icon,
                              isSelected: store.selectedFolder == folder) {
                    store.switchFolder(folder)
                }
            }
            menu.show(at: CGPoint(x: anchor.minX, y: anchor.maxY + 5), actions: actions, width: 200)
        } label: {
            HStack(spacing: 5) {
                Text(store.l10n.folderTitle(store.selectedFolder))
                    .font(.googleSans(size: 20, weight: .bold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .layoutPriority(1)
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
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .liquidGlassPill(selected: isSelected, accent: accent)
                .fixedSize(horizontal: true, vertical: true)
        }
        .buttonStyle(.plain)
    }
}

struct InboxSyncButton: View {
    let state: SessionConnectionState
    let l10n: L10n
    let onSync: () -> Void
    var onReconnectExpired: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    private var isSpinning: Bool {
        state == .syncing || state == .reconnecting
    }

    private var isWarning: Bool {
        state == .failed || state == .offline || state == .expired
    }

    private var iconName: String {
        switch state {
        case .expired: "exclamationmark.triangle"
        case .offline: "wifi.slash"
        default: "arrow.triangle.2.circlepath"
        }
    }

    private var foregroundColor: Color {
        switch state {
        case .expired: .red
        case .failed, .offline: .orange
        default: .primary.opacity(0.85)
        }
    }

    private var backgroundColor: Color {
        switch state {
        case .expired:
            Color.red.opacity(colorScheme == .dark ? 0.22 : 0.14)
        case .failed, .offline:
            Color.orange.opacity(colorScheme == .dark ? 0.22 : 0.14)
        default:
            Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.08)
        }
    }

    private var helpText: String {
        switch state {
        case .online: l10n.text("Đồng bộ tin nhắn", "Synchronize messages")
        case .syncing: l10n.text("Đang đồng bộ", "Synchronizing")
        case .reconnecting: l10n.text("Đang kết nối lại", "Reconnecting")
        case .failed: l10n.text("Không thể đồng bộ — Nhấn để thử lại", "Unable to synchronize — Click to retry")
        case .offline: l10n.text("Mất kết nối mạng — Nhấn để thử lại", "Network offline — Click to retry")
        case .expired: l10n.text("Phiên đăng nhập đã hết hạn — Nhấn để đăng nhập lại", "Session expired — Click to sign in again")
        }
    }

    var body: some View {
        Button {
            if state == .expired, let onReconnectExpired {
                onReconnectExpired()
            } else {
                onSync()
            }
        } label: {
            Image(systemName: iconName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(foregroundColor)
                .rotationEffect(.degrees(isSpinning && rotating && !reduceMotion ? 360 : 0))
                .animation(
                    isSpinning && !reduceMotion
                        ? .linear(duration: 1.1).repeatForever(autoreverses: false)
                        : .default,
                    value: rotating
                )
                .frame(width: 34, height: 34)
                .background(backgroundColor, in: Circle())
                .overlay {
                    if liquidGlassEnabled {
                        Circle().fill(.ultraThinMaterial).opacity(0.28)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if isWarning {
                        Circle()
                            .fill(state == .expired ? Color.red : Color.orange)
                            .frame(width: 8, height: 8)
                            .offset(x: -2, y: 2)
                    }
                }
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .onAppear {
            if isSpinning { rotating = true }
        }
        .onChange(of: isSpinning) { _, active in
            rotating = active
        }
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
    var body: some View {
        PlatformRasterLogo(name: "provider-instagram-color", size: size)
    }
}
