import SwiftUI
import AppKit

struct MainSplitView: View {
    @Bindable var store: MessengerStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    @State private var sidebarWidth: CGFloat = 300
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var isSettingsPresented = false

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
                        NavigationRailView(store: store) {
                            isSettingsPresented = true
                        }

                        ZStack {
                            SidebarView(store: store)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            if store.isE2EEPinChallengeActive {
                                E2EEPinOverlayView(store: store)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .transition(.opacity)
                                    .zIndex(1)
                            }
                        }
                        .frame(width: sidebarWidth)
                        .liquidGlassSurface(cornerRadius: 14)
                        .overlay(alignment: .trailing) {
                            sidebarResizeHandle
                                .offset(x: 4)
                                .zIndex(2)
                        }

                        Group {
                            if !store.isE2EEPinChallengeActive
                                && (store.selectedThreadID != nil || store.activeHeader != nil) {
                                ChatView(store: store)
                            } else {
                                emptyDetailState
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frostedSquircleSurface(cornerRadius: 14)

                        if !store.isE2EEPinChallengeActive
                            && store.showThreadInfo
                            && (store.selectedThreadID != nil || store.activeHeader != nil) {
                            ThreadInfoView(store: store)
                                .frame(width: 296)
                                .frostedSquircleSurface(cornerRadius: 14)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .padding([.horizontal, .bottom], 12)
                    .animation(.easeInOut(duration: 0.2), value: store.showThreadInfo)
                }
                .transition(.opacity)
            }
        }
        .overlay {
            if isSettingsPresented {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.46)
                            .ignoresSafeArea()

                        SettingsView(
                            store: store,
                            appearanceColorScheme: $appearanceColorScheme,
                            liquidGlassEnabled: $liquidGlassEnabled,
                            onClose: { isSettingsPresented = false },
                            size: CGSize(
                                width: min(900, geometry.size.width - 48),
                                height: min(620, geometry.size.height - 48)
                            )
                        )
                        .padding(24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .zIndex(20)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: isSettingsPresented)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    MessengerBubbleLogo(size: 18)
                    Text(store.authState == .ready ? "Messenger" : "Messenger Sign-in")
                        .font(.googleSans(size: 13.5, weight: .semibold))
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
                                .font(.googleSans(size: 13.5, weight: .semibold))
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
                    .liquidGlassSurface(cornerRadius: 14)
                    .padding(14)
                }
                .frame(minWidth: 520, minHeight: 420)
            }
        }
    }

    private var sidebarResizeHandle: some View {
        HorizontalResizeCursorRegion()
        .background(Color.clear)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if sidebarDragStartWidth == nil {
                        sidebarDragStartWidth = sidebarWidth
                    }
                    let startWidth = sidebarDragStartWidth ?? sidebarWidth
                    sidebarWidth = min(400, max(200, startWidth + value.translation.width))
                }
                .onEnded { _ in
                    sidebarDragStartWidth = nil
                }
        )
        .help("Drag to resize chat list")
        .accessibilityLabel("Resize chat list")
        .frame(width: 8)
        .frame(maxHeight: .infinity)
    }

    private var emptyDetailState: some View {
        VStack(spacing: 30) {
            SolarIcon(name: .chatRoundDots, size: 84)
                .foregroundStyle(store.accentTheme.color)
                .accessibilityHidden(true)

            Text("Chưa chọn đoạn chat nào")
                .font(.googleSans(size: 20, weight: .bold))
                .multilineTextAlignment(.center)
        }
        .padding(16)
    }
}

private struct HorizontalResizeCursorRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        HorizontalResizeCursorView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

private final class HorizontalResizeCursorView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }
}
