import SwiftUI
import AppKit

struct MainSplitView: View {
    @Bindable var store: MessengerStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    @State private var sidebarWidth: CGFloat = 300
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var isChatListCollapsed = false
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

                    HStack(spacing: 0) {
                        NavigationRailView(store: store) {
                            isSettingsPresented = true
                        }

                        Color.clear
                            .frame(width: isChatListCollapsed ? 0 : 12, height: 1)

                        ZStack {
                            SidebarView(store: store, onCollapseChatList: {
                                isChatListCollapsed = true
                            })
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
                        .frame(width: isChatListCollapsed ? 0 : sidebarWidth, alignment: .leading)
                        .clipped()
                        .opacity(isChatListCollapsed ? 0 : 1)
                        .allowsHitTesting(!isChatListCollapsed)
                        .overlay(alignment: .trailing) {
                            if !isChatListCollapsed {
                                sidebarResizeHandle
                                    .offset(x: 4)
                                    .zIndex(2)
                            }
                        }

                        Color.clear
                            .frame(width: 12, height: 1)

                        ZStack {
                            if !store.isE2EEPinChallengeActive
                                && (store.selectedThreadID != nil || store.activeHeader != nil) {
                                ChatView(
                                    store: store,
                                    isChatListCollapsed: isChatListCollapsed,
                                    onExpandChatList: {
                                        isChatListCollapsed = false
                                    }
                                )
                            } else {
                                emptyDetailState
                            }

                            if !store.isE2EEPinChallengeActive,
                               (store.selectedThreadID != nil || store.activeHeader != nil),
                               store.previewImageURL != nil {
                                PhotoViewerOverlay(store: store)
                                    .transition(.opacity)
                                    .zIndex(5)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frostedSquircleSurface(cornerRadius: 14)

                        if !store.isE2EEPinChallengeActive
                            && store.showThreadInfo
                            && (store.selectedThreadID != nil || store.activeHeader != nil) {
                            Color.clear
                                .frame(width: 12, height: 1)

                            ThreadInfoView(store: store)
                                .frame(width: 296)
                                .frostedSquircleSurface(cornerRadius: 14)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .padding([.horizontal, .bottom], 12)
                    .animation(.easeInOut(duration: 0.2), value: store.showThreadInfo)
                    .animation(.easeInOut(duration: 0.22), value: isChatListCollapsed)
                    .onChange(of: store.selectedThreadID == nil && store.activeHeader == nil) { _, noSelection in
                        if noSelection && isChatListCollapsed {
                            isChatListCollapsed = false
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .overlay {
            if let inspectingMessage = store.inspectingReactionsForMessage {
                ReactionDetailsModal(store: store, message: inspectingMessage)
                    .transition(.opacity)
                    .zIndex(15)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: store.inspectingReactionsForMessage != nil)
        .overlay {
            if isSettingsPresented {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.46)
                            .ignoresSafeArea()
                            .onTapGesture {
                                isSettingsPresented = false
                            }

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
        .overlay {
            if store.showQuickSwitcher {
                ZStack {
                    Color.black.opacity(0.36)
                        .ignoresSafeArea()
                        .onTapGesture {
                            store.showQuickSwitcher = false
                        }

                    QuickSwitcherView(store: store)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
                }
                .transition(.opacity)
                .zIndex(25)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: store.showQuickSwitcher)
        .overlay {
            if store.showNewChatSheet {
                ZStack {
                    Color.black.opacity(0.42)
                        .ignoresSafeArea()
                        .onTapGesture {
                            store.closeNewChat()
                        }

                    NewChatSheet(store: store)
                        .frame(maxWidth: 460, maxHeight: 540)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
                }
                .transition(.opacity)
                .zIndex(30)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: store.showNewChatSheet)
        .onChange(of: store.showNewChatSheet) { _, isShown in
            if !isShown {
                store.finishNewChatSheetDismissal()
            }
        }
        .overlay {
            if store.showRestoreSheet {
                ZStack {
                    Color.black.opacity(0.46)
                        .ignoresSafeArea()
                        .onTapGesture {
                            store.showRestoreSheet = false
                        }

                    RestoreMessagesSheet(store: store)
                        .fixedSize()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
                }
                .transition(.opacity)
                .zIndex(35)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: store.showRestoreSheet)
        .alert(
            store.l10n.importConfirmTitle,
            isPresented: Binding(
                get: { store.pendingCookieImportRaw != nil },
                set: { if !$0 { store.cancelPendingCookieImport() } }
            )
        ) {
            Button(store.l10n.importConfirmAction) {
                store.confirmPendingCookieImport()
            }
            Button(store.l10n.cancel, role: .cancel) {
                store.cancelPendingCookieImport()
            }
        } message: {
            Text(store.l10n.importConfirmMessage)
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

            Text(store.l10n.noThreadSelected)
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
