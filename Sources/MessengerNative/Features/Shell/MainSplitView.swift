import SwiftUI
import AppKit

struct MainSplitView: View {
    private static let panelAnimation: Animation = .spring(response: 0.28, dampingFraction: 0.88)
    private static let headerHeight: CGFloat = 28

    @Bindable var store: WorkspaceStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    @AppStorage("messenger.navigationRailExpanded") private var isNavRailExpanded = true
    @State private var sidebarWidth: CGFloat = 300
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var isChatListCollapsed = false
    @State private var isPanelAnimating = false
    @State private var panelAnimationTask: Task<Void, Never>?
    @State private var emojiPickerThreadID: String?
    @State private var nicknameEditorThreadID: String?
    @State private var isSettingsPresented = false
    @State private var showConnectModal = false
    @State private var modalProvider: MessagingProviderID = .messenger
    @State private var modalMovingForward = true
    @State private var loginProvider: MessagingProviderID = .messenger
    @State private var loginMovingForward = true
    @State private var actionMenu = AppActionMenuController()

    var body: some View {
        ZStack {
            if !store.hasConnectedAccount {
                ProviderConnectCarousel(store: store, selected: $loginProvider, movingForward: $loginMovingForward)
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
                                onAddProvider: { openConnectModal() }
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
                            .platformSwitchMotion(store.route, forward: store.headerMovingForward)
                            .clipped()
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
                                    .platformSwitchMotion(store.activeProviderID, forward: store.providerMovingForward)
                                } else {
                                    emptyDetailState
                                }

                                if let threadID = emojiPickerThreadID,
                                   threadID == store.selectedThreadID, store.activeProviderID == .messenger {
                                    ChatEmojiPickerOverlay(store: store, threadID: threadID) {
                                        emojiPickerThreadID = nil
                                    }
                                    .zIndex(10)
                                }

                                if let threadID = nicknameEditorThreadID,
                                   threadID == store.selectedThreadID, store.activeProviderID == .messenger {
                                    ChatNicknameEditorOverlay(store: store, threadID: threadID) {
                                        nicknameEditorThreadID = nil
                                    }
                                    .zIndex(11)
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

                                ThreadInfoView(
                                    store: store,
                                    onCustomizeEmoji: { emojiPickerThreadID = store.selectedThreadID },
                                    onCustomizeNicknames: { nicknameEditorThreadID = store.selectedThreadID }
                                )
                                    .frame(width: 296)
                                    .overlay {
                                        if emojiPickerThreadID != nil || nicknameEditorThreadID != nil {
                                            Color.black.opacity(0.65).clipShape(RoundedRectangle(cornerRadius: 14))
                                        }
                                    }
                                    .allowsHitTesting(emojiPickerThreadID == nil && nicknameEditorThreadID == nil)
                                    .frostedSquircleSurface(cornerRadius: 14)
                                    .transition(.move(edge: .trailing).combined(with: .opacity))
                            }
                        }
                        .padding([.horizontal, .bottom], 12)
                        .animation(Self.panelAnimation, value: isNavRailExpanded)
                        .animation(.easeInOut(duration: 0.18), value: isChatListCollapsed)
                        .animation(.easeInOut(duration: 0.18), value: store.showThreadInfo)
                        .onChange(of: store.selectedThreadID) { _, _ in emojiPickerThreadID = nil; nicknameEditorThreadID = nil }
                        .onChange(of: store.activeProviderID) { _, _ in emojiPickerThreadID = nil; nicknameEditorThreadID = nil }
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
                .padding(.top, Self.headerHeight)
                .transition(.opacity)
            }
        }
        .task(id: "\(store.activeProviderID.rawValue):\(store.selectedThreadID ?? "")") {
            guard store.activeProviderID == .messenger, let threadID = store.selectedThreadID else { return }
            while !Task.isCancelled {
                _ = try? await store.threadNicknames(threadID: threadID, refresh: true)
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.conversationInteractionEnabled, !showConnectModal)
        .allowsHitTesting(!showConnectModal)
        .disabled(showConnectModal)
        .accessibilityHidden(showConnectModal)
        .background {
            ZStack {
                if !liquidGlassEnabled {
                    Color(nsColor: .windowBackgroundColor)
                        .ignoresSafeArea()
                        .transaction { $0.animation = nil }
                }
                ContinuousWindowBackground(isSolid: !liquidGlassEnabled)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            HStack(spacing: 6) {
                if let provider = !store.hasConnectedAccount ? loginProvider : nil {
                    ConnectProviderHeader(provider: provider, movingForward: loginMovingForward)
                } else {
                    ConnectProviderHeader(
                        route: store.route,
                        title: store.route == .unified
                            ? store.allInboxTitle : store.activeProviderTitle,
                        movingForward: store.headerMovingForward
                    )
                }
                if store.recoveryState == .reconnecting || store.recoveryState == .syncing {
                    HeaderRecoveryIndicator(label: recoveryTitle)
                }
            }
            .frame(height: Self.headerHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: .top)
            .allowsHitTesting(false)
        }
        .overlay {
            if showConnectModal {
                ConnectPlatformModal(store: store, selected: $modalProvider, movingForward: $modalMovingForward) {
                    withAnimation(.easeInOut(duration: 0.18)) { showConnectModal = false }
                }
                .transition(.opacity)
                .zIndex(30)
            }
        }
        .onChange(of: store.connectedProviders) { _, connected in
            store.reconcileConnectedProviders()
            if showConnectModal, connected.contains(modalProvider) {
                showConnectModal = false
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
        .toolbar(.hidden, for: .windowToolbar)
        .toolbarBackground(.hidden, for: .windowToolbar)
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

    private func openConnectModal() {
        guard let first = store.availableProviders.first(where: { !store.connectedProviders.contains($0) }) else { return }
        modalProvider = first
        modalMovingForward = true
        withAnimation(.easeInOut(duration: 0.18)) { showConnectModal = true }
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
