import SwiftUI
import AppKit

struct MainSplitView: View {
    private static let panelAnimation: Animation = .spring(response: 0.28, dampingFraction: 0.88)

    @Bindable var store: WorkspaceStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    @AppStorage("messenger.navigationRailExpanded") private var isNavRailExpanded = true
    @State private var sidebarWidth: CGFloat = 300
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var isChatListCollapsed = false
    @State private var isPanelAnimating = false
    @State private var panelAnimationTask: Task<Void, Never>?
    @State private var isSettingsPresented = false
    @State private var connectingProvider: MessagingProviderID?
    @State private var actionMenu = AppActionMenuController()

    var body: some View {
        ZStack {
            if !store.hasConnectedAccount {
                store.authenticationView()
                    .transition(.opacity)
            } else {
                ZStack {
                    LiquidGlassBackground(accent: store.accentTheme.color)
                        .ignoresSafeArea(.container, edges: .top)

                    GeometryReader { splitGeo in
                        let showInfo = store.showThreadInfo
                            && (store.selectedThreadID != nil || store.activeHeader != nil)
                        let targetRailWidth: CGFloat = isNavRailExpanded ? 190 : 50
                        let targetSidebarWidth: CGFloat = isChatListCollapsed ? 0 : sidebarWidth
                        let targetInfoWidth: CGFloat = showInfo ? 296 : 0
                        let totalGaps: CGFloat = 24 + (isChatListCollapsed ? 0 : 12) + 12 + (showInfo ? 12 : 0)
                        let targetChatWidth = max(320, splitGeo.size.width - targetRailWidth - targetSidebarWidth - targetInfoWidth - totalGaps)
                        let stabilizedMaxBubbleWidth = max(220, min(((targetChatWidth - 32) * 0.52 / 4).rounded() * 4, 560))

                        HStack(spacing: 0) {
                            NavigationRailView(
                                store: store,
                                isExpanded: $isNavRailExpanded,
                                onToggleExpand: {
                                    animatePanelChange {
                                        isNavRailExpanded.toggle()
                                    }
                                },
                                onOpenSettings: {
                                    isSettingsPresented = true
                                },
                                onConnectProvider: { connectingProvider = $0 }
                            )

                            Color.clear
                                .frame(width: isChatListCollapsed ? 0 : 12, height: 1)

                            ZStack {
                                VStack(spacing: 0) {
                                if store.isE2EEPinChallengeActive {
                                    HStack {
                                        Button("Restore encrypted history") { store.openRestoreMessagesSheet() }
                                        Spacer()
                                        Button { store.dismissE2EEPinChallenge() } label: { Image(systemName: "xmark") }
                                    }.font(.caption).padding(10)
                                }
                                if store.route == .unified {
                                    UnifiedInboxView(store: store, onCollapseChatList: {
                                        animatePanelChange { isChatListCollapsed = true }
                                    })
                                } else {
                                SidebarView(store: store, onCollapseChatList: {
                                    animatePanelChange {
                                        isChatListCollapsed = true
                                    }
                                })
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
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
                                if (store.selectedThreadID != nil || store.activeHeader != nil) {
                                    ChatView(
                                        store: store,
                                        isChatListCollapsed: isChatListCollapsed,
                                        stabilizedMaxBubbleWidth: stabilizedMaxBubbleWidth,
                                        isPanelAnimating: isPanelAnimating,
                                        onExpandChatList: {
                                            animatePanelChange {
                                                isChatListCollapsed = false
                                            }
                                        }
                                    )
                                    .id(store.selectedConversationID)
                                } else {
                                    emptyDetailState
                                }

                                if
                                   (store.selectedThreadID != nil || store.activeHeader != nil),
                                   store.previewImageURL != nil {
                                    PhotoViewerOverlay(store: store)
                                        .transition(.opacity)
                                        .zIndex(5)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .frostedSquircleSurface(cornerRadius: 14)
                            .clipped()

                            if showInfo {
                                Color.clear
                                    .frame(width: 12, height: 1)

                                ThreadInfoView(store: store)
                                    .frame(width: 296)
                                    .frostedSquircleSurface(cornerRadius: 14)
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        .padding([.horizontal, .bottom], 12)
                        .animation(Self.panelAnimation, value: isNavRailExpanded)
                        .animation(.easeInOut(duration: 0.18), value: isChatListCollapsed)
                        .animation(.easeInOut(duration: 0.18), value: store.showThreadInfo)
                        .onChange(of: store.selectedFolder) { _, _ in
                            if isChatListCollapsed {
                                animatePanelChange {
                                    isChatListCollapsed = false
                                }
                            }
                        }
                        .onChange(of: store.selectedThreadID == nil && store.activeHeader == nil) { _, noSelection in
                            if noSelection && isChatListCollapsed {
                                animatePanelChange {
                                    isChatListCollapsed = false
                                }
                            }
                        }
                    }
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if store.recoveryState == .offline || store.recoveryState == .failed || store.recoveryState == .expired {
                            recoveryBanner
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .sheet(item: $connectingProvider) { provider in
            if let view = store.authenticationView(for: provider) {
                view.frame(minWidth: 560, minHeight: 440)
            }
        }
        .onChange(of: store.connectedProviders) { _, connected in
            store.reconcileConnectedProviders()
            if let connectingProvider, connected.contains(connectingProvider) {
                self.connectingProvider = nil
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
                    if case .provider(let provider) = store.route {
                        ProviderMark(provider: provider, size: 18)
                    } else {
                        Image(systemName: "tray.full")
                            .font(.system(size: 16))
                    }
                    Text(store.route == .unified
                         ? store.l10n.text("Inbox chung", "Unified inbox") : store.activeProviderTitle)
                        .font(.googleSans(size: 13.5, weight: .semibold))
                    if store.recoveryState == .reconnecting || store.recoveryState == .syncing {
                        HeaderRecoveryIndicator(label: recoveryTitle)
                    }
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

                    store.restoreView()
                        .fixedSize()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
                }
                .transition(.opacity)
                .zIndex(35)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: store.showRestoreSheet)
        .overlay {
            if let message = store.forwardingMessage {
                ZStack {
                    Color.black.opacity(0.42).ignoresSafeArea()
                    ForwardMessageView(store: store, message: message) { store.forwardingMessage = nil }
                }
            }
        }
        .overlay {
            if let message = store.pendingUnsendMessage {
                ZStack {
                    Color.black.opacity(0.42).ignoresSafeArea()
                        .onTapGesture { store.pendingUnsendMessage = nil }
                    VStack(alignment: .leading, spacing: 14) {
                        Text(store.l10n.unsendConfirmTitle).font(.googleSans(size: 19, weight: .bold))
                        Text(store.l10n.unsendConfirmBody).foregroundStyle(.secondary)
                        HStack {
                            Spacer()
                            Button(store.l10n.cancel) { store.pendingUnsendMessage = nil }
                                .buttonStyle(.plain)
                                .keyboardShortcut(.cancelAction)
                            Button(store.l10n.unsend) {
                                store.pendingUnsendMessage = nil
                                store.unsendMessage(message)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(.red)
                        }
                    }
                    .padding(20)
                    .frame(width: 340)
                    .liquidGlassSurface(cornerRadius: 14)
                }
            }
        }
        .overlay {
            AppActionMenuLayer(controller: actionMenu)
        }
        .environment(actionMenu)
    }

    private var recoveryBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: store.recoveryState == .offline ? "wifi.slash" : "exclamationmark.triangle")
            Text(recoveryTitle)
                .font(.caption.weight(.medium))
            Spacer()
            if store.recoveryState == .failed {
                Button(store.l10n.text("Thử lại", "Retry")) { store.forceSync() }
            } else if store.recoveryState == .expired {
                Button(store.l10n.text("Đăng nhập lại", "Sign in again")) { store.signOut() }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.regularMaterial)
    }

    private var recoveryTitle: String {
        switch store.recoveryState {
        case .online: ""
        case .offline: store.l10n.text("Mất kết nối mạng", "Network offline")
        case .reconnecting: store.l10n.text("Đang kết nối lại", "Reconnecting")
        case .syncing: store.l10n.text("Đang đồng bộ", "Synchronizing")
        case .failed: store.l10n.text("Không thể đồng bộ", "Unable to synchronize")
        case .expired: store.l10n.text("Phiên đăng nhập đã hết hạn", "Session expired")
        }
    }

    private func animatePanelChange(_ mutation: () -> Void) {
        panelAnimationTask?.cancel()
        isPanelAnimating = true
        withAnimation(Self.panelAnimation) {
            mutation()
        }
        panelAnimationTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            isPanelAnimating = false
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

private struct HeaderRecoveryIndicator: View {
    let label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false

    var body: some View {
        Image(systemName: "arrow.triangle.2.circlepath")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(rotating && !reduceMotion ? 360 : 0))
            .animation(reduceMotion ? nil : .linear(duration: 1.2).repeatForever(autoreverses: false), value: rotating)
            .onAppear { rotating = true }
            .accessibilityLabel(label)
            .help(label)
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
