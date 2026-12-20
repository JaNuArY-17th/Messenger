import SwiftUI
import AppKit

struct NativeAuthView: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.connectFormUsesSharedBackground) private var usesSharedBackground
    private var accent: Color {
        store.accentTheme.color
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ZStack {
            if !usesSharedBackground {
                LiquidGlassBackground(accent: accent)
                    .ignoresSafeArea(.container, edges: .top)
            }

            contentForAuthState
        }
    }

    // MARK: - Stage Router

    @ViewBuilder
    private var contentForAuthState: some View {
        switch store.authState {
        case .loading:
            loadingView(title: "Connecting to Messenger", message: "Starting secure native session…")

        case .needsAuth(let prompt):
            switch prompt.stage {
            case "startupError":
                VStack(spacing: 14) {
                    Text(prompt.title)
                        .font(.googleSans(size: 21, weight: .bold))
                    Text(prompt.message)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if let error = prompt.errorMessage {
                        errorBanner(error)
                    }
                    Button(store.l10n.text("Thử kết nối lại", "Retry connection")) {
                        Task { await store.startSession() }
                    }
                    .buttonStyle(ConnectButtonStyle(tint: MessagingProviderID.messenger.inboxThemeColor))
                }
                .frame(maxWidth: 440)
                .padding(24)
            case "loading":
                loadingView(
                    title: prompt.title.isEmpty ? "Connecting to Messenger" : prompt.title,
                    message: prompt.message.isEmpty ? "Preparing your encrypted conversations…" : prompt.message
                )
            default:
                CookieLoginForm(provider: .messenger, tint: MessagingProviderID.messenger.inboxThemeColor,
                                login: store.connectWithCookies) {
                    MessengerBubbleLogo(size: 88)
                }
            }

        case .ready:
            loadingView(title: "Connected", message: "Opening your conversations…")
        }
    }

    // MARK: - Loading View

    private func loadingView(title: String, message: String) -> some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(title)
                    .font(.googleSans(size: 20, weight: .bold))
                Text(message)
                    .font(.googleSans(size: 13, weight: .regular))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 2) {
                ThreadRowSkeleton(isCompact: true, titleWidth: 112, snippetWidth: 158)
                ThreadRowSkeleton(isCompact: true, titleWidth: 94, snippetWidth: 138)
                ThreadRowSkeleton(isCompact: true, titleWidth: 126, snippetWidth: 148)
            }
            .padding(8)
            .frame(width: 310)
            .liquidGlassSurface(cornerRadius: 14, tint: accent, shadowRadius: 14, shadowY: 6)
            .padding(.vertical, 4)
        }
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            SolarIcon(name: .dangerTriangle, size: 13)
                .foregroundStyle(liquidGlassEnabled ? Color.red : Color.white)
            Text(message)
                .font(.googleSans(size: 12.5, weight: .medium))
                .foregroundStyle(liquidGlassEnabled ? Color.primary : Color.white)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(liquidGlassEnabled ? Color.red.opacity(0.14) : Color.red, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            if liquidGlassEnabled {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.35), lineWidth: 0.8)
            }
        }
    }
}
