import SwiftUI

struct MainSplitView: View {
    @Bindable var store: MessengerStore

    var body: some View {
        ZStack {
            // Single invisible offscreen WebEngine host (never displayed to the user)
            WebEngineHostView(webView: store.engine.webView)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            if store.authState != .ready {
                NativeAuthView(store: store)
                    .transition(.opacity)
            } else {
                ZStack {
                    LiquidGlassBackground(accent: store.accentTheme.color)
                        .ignoresSafeArea(.container, edges: .top)

                    HStack(spacing: 12) {
                        SidebarView(store: store)
                            .frame(width: 300)
                            .liquidGlassSurface(cornerRadius: 22)

                        Group {
                            if store.selectedThreadID != nil || store.activeHeader != nil {
                                ChatView(store: store)
                            } else {
                                emptyDetailState
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frostedSquircleSurface(cornerRadius: 22)
                    }
                    .padding(.top, 34)
                    .padding([.horizontal, .bottom], 12)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: store.authState == .ready)
        .sheet(isPresented: $store.showQuickSwitcher) {
            QuickSwitcherView(store: store)
        }
        .sheet(isPresented: $store.showRestoreSheet) {
            RestoreMessagesSheet(store: store)
        }
        .sheet(isPresented: Binding(
            get: { store.previewImageURL != nil },
            set: { if !$0 { store.previewImageURL = nil } }
        )) {
            if let url = store.previewImageURL {
                ZStack {
                    LiquidGlassBackground(accent: store.accentTheme.color)

                    VStack(spacing: 12) {
                        HStack {
                            Label("Photo Preview", systemImage: "photo")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                store.previewImageURL = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 12, weight: .semibold))
                                    .padding(7)
                                    .liquidGlassPill(accent: store.accentTheme.color)
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(.cancelAction)
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 14)

                        CachedPhotoView(urlString: url, maxWidth: 880) {}
                            .padding(.horizontal, 18)
                            .padding(.bottom, 18)
                    }
                    .liquidGlassSurface(cornerRadius: 24)
                    .padding(14)
                }
                .frame(minWidth: 520, minHeight: 420)
            }
        }
    }

    private var emptyDetailState: some View {
        VStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(store.accentTheme.color.opacity(0.14))
                    .frame(width: 64, height: 64)
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(store.accentTheme.color.opacity(0.28), lineWidth: 0.9)
                    }
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(store.accentTheme.color)
            }

            VStack(spacing: 4) {
                Text("Select a Conversation")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                Text("Choose a chat from the sidebar or press ⌘K to jump.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            Button {
                store.showQuickSwitcher = true
            } label: {
                Label("Quick Switcher (⌘K)", systemImage: "magnifyingglass")
                    .font(.system(size: 12.5, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .liquidGlassPill(selected: true, accent: store.accentTheme.color)
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
