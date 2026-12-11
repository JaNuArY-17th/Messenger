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
                        NavigationRailView(store: store)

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

                        if store.showThreadInfo, (store.selectedThreadID != nil || store.activeHeader != nil) {
                            ThreadInfoView(store: store)
                                .frame(width: 296)
                                .frostedSquircleSurface(cornerRadius: 22)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .padding([.horizontal, .bottom], 12)
                    .animation(.easeInOut(duration: 0.2), value: store.showThreadInfo)
                }
                .transition(.opacity)
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    MessengerBubbleLogo(size: 18)
                    Text("Messenger")
                        .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                }
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.easeInOut(duration: 0.22), value: store.authState == .ready)
        .sheet(isPresented: $store.showQuickSwitcher) {
            QuickSwitcherView(store: store)
        }
        .sheet(isPresented: $store.showNewChatSheet, onDismiss: {
            store.finishNewChatSheetDismissal()
        }) {
            NewChatSheet(store: store)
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
                            Label {
                                Text("Photo Preview")
                            } icon: {
                                SolarIcon(name: .gallery, size: 14)
                            }
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                store.previewImageURL = nil
                            } label: {
                                SolarIcon(name: .close, size: 12)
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
        VStack(spacing: 30) {
            SolarIcon(name: .chatRoundDots, size: 84)
                .foregroundStyle(store.accentTheme.color)
                .accessibilityHidden(true)

            Text("Chưa chọn đoạn chat nào")
                .font(.system(size: 20, weight: .bold))
                .multilineTextAlignment(.center)
        }
        .padding(16)
    }
}
