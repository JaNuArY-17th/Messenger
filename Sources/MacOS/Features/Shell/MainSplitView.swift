import SwiftUI
import AppKit

struct MainSplitView: View {
    private static let panelAnimation: Animation = .spring(response: 0.28, dampingFraction: 0.88)
    private static let headerHeight: CGFloat = 40

    @Bindable var store: WorkspaceStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    @AppStorage("messenger.navigationPosition") private var navigationPosition = NavigationPosition.left.rawValue
    @AppStorage("messenger.navigationTabStyle") private var navigationTabStyle = NavigationTabStyle.iconAndName.rawValue
    @AppStorage("messenger.navigationRailExpanded") private var isNavRailExpanded = true
    @State private var sidebarWidth: CGFloat = 300
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var isResizingSidebar = false
    @State private var isWindowLiveResizing = false
    @State private var frozenBubbleWidth: CGFloat?
    @State private var isHoveringResizeHandle = false
    @State private var isChatListCollapsed = false
    @State private var isPanelAnimating = false
    @State private var panelAnimationTask: Task<Void, Never>?
    @State private var emojiPickerThreadID: String?
    private struct ZaloProfileModalTarget {
        let threadID: String
        let fallbackName: String
        let api: ZaloAPI
    }

    @State private var nicknameEditorThreadID: String?
    @State private var nicknameMember: ThreadParticipant?
    @State private var zaloProfileTarget: ZaloProfileModalTarget?
    @State private var isSettingsPresented = false
    @State private var showConnectModal = false
    @State private var modalProvider: MessagingProviderID = .messenger
    @State private var modalMovingForward = true
    @State private var loginProvider: MessagingProviderID = .messenger
    @State private var loginMovingForward = true
    @State private var actionMenu = AppActionMenuController()
    @State private var reactionPicker = ReactionPickerController()

    @ViewBuilder
    private var zaloProfileOverlay: some View {
        if let target = zaloProfileTarget {
            ZStack {
                Color.black.opacity(0.46)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .onTapGesture {
                        zaloProfileTarget = nil
                    }

                ZaloProfileView(
                    threadID: target.threadID,
                    fallbackName: target.fallbackName,
                    api: target.api,
                    onClose: { zaloProfileTarget = nil }
                )
                .accessibilityAddTraits(.isModal)
            }
            .onKeyPress(.escape) {
                zaloProfileTarget = nil
                return .handled
            }
            .transition(.opacity)
            .zIndex(18)
        }
    }

    private var isRootModalPresented: Bool {
        showConnectModal ||
        isSettingsPresented ||
        zaloProfileTarget != nil ||
        store.inspectingReactionsForMessage != nil ||
        store.showQuickSwitcher ||
        store.showNewChatSheet ||
        store.showRestoreSheet ||
        store.forwardingMessage != nil ||
        store.pendingUnsendMessage != nil
    }

    private var workspaceContent: some View {
        ZStack {
            if !store.hasConnectedAccount {
                ProviderConnectCarousel(store: store, selected: $loginProvider, movingForward: $loginMovingForward)
                    .transition(.opacity)
            } else {
                ZStack {
                    GeometryReader { splitGeo in
                        let isUnified = store.route == .unified
                        let isZaloContacts = !isUnified && store.activeProviderID == .zalo && store.selectedFolder == .contacts
                        let isMessengerContacts = !isUnified && store.activeProviderID == .messenger && store.selectedFolder == .contacts
                        let isContacts = isZaloContacts || isMessengerContacts
                        let hasSelectedChat = store.selectedThreadID != nil || store.activeHeader != nil
                        let showInfo = !isContacts && store.showThreadInfo && hasSelectedChat
                        let _ = AppFontManager.shared.activeFontID
                        let activeHeaderTitle = isUnified
                            ? store.allInboxTitle
                            : store.l10n.folderTitle(store.selectedFolder)
                        let hasCollapseButton = isUnified
                            ? (store.selectedConversationID != nil)
                            : (hasSelectedChat || isContacts)
                        let minSidebarWidth = SidebarLayoutMetrics.minimumWidth(
                            title: activeHeaderTitle,
                            showsChevron: !isUnified,
                            trailingButtonCount: hasCollapseButton ? 3 : 2
                        )
                        let targetRailWidth: CGFloat = navigationPosition == NavigationPosition.header.rawValue ? 0 : (isNavRailExpanded ? 190 : 50)
                        let targetInfoWidth: CGFloat = showInfo ? 296 : 0
                        let maxSidebarWidth = SidebarLayoutMetrics.maximumWidth(
                            availableWidth: splitGeo.size.width,
                            railWidth: targetRailWidth,
                            infoWidth: targetInfoWidth,
                            minWidth: minSidebarWidth
                        )
                        let effectiveSidebarWidth = min(maxSidebarWidth, max(minSidebarWidth, sidebarWidth))
                        let targetSidebarWidth: CGFloat = isChatListCollapsed ? 0 : effectiveSidebarWidth
                        let totalGaps: CGFloat = 24 + (isChatListCollapsed ? 0 : 12) + 12 + (showInfo ? 12 : 0)
                        let targetChatWidth = max(320, splitGeo.size.width - targetRailWidth - targetSidebarWidth - targetInfoWidth - totalGaps)
                        let stabilizedMaxBubbleWidth = max(220, min(((targetChatWidth - 32) * 0.52 / 4).rounded() * 4, 560))

                        HStack(spacing: 0) {
                            if navigationPosition != NavigationPosition.header.rawValue {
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
                            }

                            Color.clear
                                .frame(width: isChatListCollapsed || navigationPosition == NavigationPosition.header.rawValue ? 0 : 12, height: 1)

                            ZStack {
                                VStack(spacing: 0) {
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
                            .frame(width: effectiveSidebarWidth)
                            .platformSwitchMotion(store.route, forward: store.headerMovingForward)
                            .clipped()
                            .frostedSquircleSurface(cornerRadius: 14)
                            .frame(width: isChatListCollapsed ? 0 : effectiveSidebarWidth, alignment: .leading)
                            .opacity(isChatListCollapsed ? 0 : 1)
                            .allowsHitTesting(!isChatListCollapsed)
                            .animation(
                                isResizingSidebar ? nil : .spring(duration: 0.24, bounce: 0.0),
                                value: effectiveSidebarWidth
                            )
                            .overlay(alignment: .trailing) {
                                if !isChatListCollapsed {
                                    sidebarResizeHandle(
                                        minWidth: minSidebarWidth,
                                        maxWidth: maxSidebarWidth,
                                        currentEffectiveWidth: effectiveSidebarWidth,
                                        currentBubbleWidth: stabilizedMaxBubbleWidth
                                    )
                                    .offset(x: 4)
                                    .zIndex(2)
                                }
                            }

                            Color.clear
                                .frame(width: 12, height: 1)

                            ZStack {
                                if isZaloContacts, let zalo = store.zaloSession {
                                    ZaloContactsDetailView(
                                        store: zalo,
                                        accent: store.accentTheme.color,
                                        isChatListCollapsed: isChatListCollapsed,
                                        onExpandChatList: {
                                            animatePanelChange {
                                                isChatListCollapsed = false
                                            }
                                        }
                                    )
                                    .platformSwitchMotion(store.activeProviderID, forward: store.providerMovingForward)
                                } else if isMessengerContacts, let messenger = store.messengerSession {
                                    MessengerContactsDetailView(
                                        store: messenger,
                                        accent: store.accentTheme.color,
                                        l10n: store.l10n,
                                        isChatListCollapsed: isChatListCollapsed,
                                        onExpandChatList: {
                                            animatePanelChange {
                                                isChatListCollapsed = false
                                            }
                                        }
                                    )
                                    .platformSwitchMotion(store.activeProviderID, forward: store.providerMovingForward)
                                } else if (store.selectedThreadID != nil || store.activeHeader != nil) {
                                    ChatView(
                                        store: store,
                                        isChatListCollapsed: isChatListCollapsed,
                                        stabilizedMaxBubbleWidth: frozenBubbleWidth ?? stabilizedMaxBubbleWidth,
                                        isPanelAnimating: isPanelAnimating || isResizingSidebar || isWindowLiveResizing,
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
                                    .registerOverlayOcclusionFrame(id: "detail.emojiPicker")
                                    .zIndex(10)
                                }

                                if let threadID = nicknameEditorThreadID,
                                   threadID == store.selectedThreadID, store.activeProviderID == .messenger || store.activeProviderID == .zalo {
                                    ChatNicknameEditorOverlay(store: store, threadID: threadID, target: nicknameMember) {
                                        nicknameEditorThreadID = nil
                                    }
                                    .registerOverlayOcclusionFrame(id: "detail.nicknameEditor")
                                    .zIndex(11)
                                }

                                if
                                   (store.selectedThreadID != nil || store.activeHeader != nil),
                                   store.previewImageURL != nil {
                                    PhotoViewerOverlay(store: store)
                                        .registerOverlayOcclusionFrame(id: "detail.photoViewer")
                                        .transition(.opacity)
                                        .zIndex(5)
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .frostedSquircleSurface(cornerRadius: 14)

                            if showInfo {
                                Color.clear
                                    .frame(width: 12, height: 1)

                                ThreadInfoView(
                                    store: store,
                                    onCustomizeEmoji: { emojiPickerThreadID = store.selectedThreadID },
                                    onCustomizeNicknames: { member in
                                        nicknameMember = member
                                        nicknameEditorThreadID = store.selectedThreadID
                                    },
                                    onOpenZaloProfile: { threadID, fallbackName, api in
                                        zaloProfileTarget = ZaloProfileModalTarget(
                                            threadID: threadID,
                                            fallbackName: fallbackName,
                                            api: api
                                        )
                                    }
                                )
                                    .id(store.selectedConversationID)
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
                        .background {
                            WindowLiveResizeObserver(
                                onStart: {
                                    if frozenBubbleWidth == nil {
                                        frozenBubbleWidth = stabilizedMaxBubbleWidth
                                    }
                                    isWindowLiveResizing = true
                                },
                                onEnd: {
                                    isWindowLiveResizing = false
                                    if !isResizingSidebar {
                                        frozenBubbleWidth = nil
                                    }
                                }
                            )
                            .frame(width: 0, height: 0)
                        }
                        .animation(Self.panelAnimation, value: isNavRailExpanded)
                        .animation(.easeInOut(duration: 0.18), value: isChatListCollapsed)
                        .animation(.easeInOut(duration: 0.18), value: store.showThreadInfo)
                        .onChange(of: store.selectedThreadID) { _, _ in emojiPickerThreadID = nil; nicknameEditorThreadID = nil }
                        .onChange(of: store.selectedConversationID) { _, _ in nicknameMember = nil; nicknameEditorThreadID = nil }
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
                }
                .padding(.top, Self.headerHeight)
                .transition(.opacity)
            }
        }
    }

    private var windowContent: some View {
        workspaceContent
        .zaloFloatingCallHost(store: store)
        .modifier(ZaloAccountLoginPresenter(store: store))
        .onReceive(NotificationCenter.default.publisher(for: .zaloCallAgain)) { notification in
            guard store.activeProviderID == .zalo, let id = store.selectedThreadID else { return }
            store.zaloSession?.zaloCalls.dial(threadID: id, title: store.activeThread?.title ?? "Zalo",
                avatar: store.activeThread?.avatarURL ?? "", video: notification.object as? Bool ?? false)
        }
        .task(id: "\(store.activeProviderID.rawValue):\(store.selectedThreadID ?? "")") {
            guard store.activeProviderID == .messenger, let threadID = store.selectedThreadID else { return }
            while !Task.isCancelled {
                _ = try? await store.threadNicknames(threadID: threadID, refresh: true)
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
        .ignoresSafeArea(.container, edges: .top)
        .environment(\.conversationInteractionEnabled, !isRootModalPresented)
        .allowsHitTesting(!isRootModalPresented)
        .disabled(isRootModalPresented)
        .accessibilityHidden(isRootModalPresented)
        .onChange(of: isRootModalPresented, initial: true) { _, blocked in
            OverlayOcclusionRegistry.shared.setModalBlocked(blocked, id: "mainSplitView.modal")
        }
        .background {
            ZStack {
                LiquidGlassBackground()
                    .ignoresSafeArea()
                    .transaction { $0.animation = nil }
                ContinuousWindowBackground(isSolid: !liquidGlassEnabled)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) {
            if store.hasConnectedAccount && navigationPosition == NavigationPosition.header.rawValue {
                NavigationRailView(
                    store: store,
                    isExpanded: $isNavRailExpanded,
                    onToggleExpand: {},
                    onOpenSettings: { isSettingsPresented = true },
                    onAddProvider: { openConnectModal() },
                    headerMode: true,
                    showsTabNames: navigationTabStyle != NavigationTabStyle.iconOnly.rawValue
                )
                .frame(height: Self.headerHeight)
                .padding(.leading, 76)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
            } else {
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
            }
            .frame(height: Self.headerHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea(.container, edges: .top)
            .allowsHitTesting(false)
            }
        }
        .overlay {
            if showConnectModal {
                ConnectPlatformModal(store: store, selected: $modalProvider, movingForward: $modalMovingForward) {
                    store.zaloAdapter?.closePendingLogin()
                    withAnimation(.easeInOut(duration: 0.18)) { showConnectModal = false }
                }
                .transition(.opacity)
                .zIndex(30)
            }
        }
    }

    private var settingsContent: some View {
        windowContent
        .modifier(ConnectModalStateObserver(store: store, selected: $modalProvider,
                                            movingForward: $modalMovingForward, isPresented: $showConnectModal))
        .overlay {
            ZStack {
                if let inspectingMessage = store.inspectingReactionsForMessage {
                    ReactionDetailsModal(store: store, message: inspectingMessage)
                        .accessibilityAddTraits(.isModal)
                        .transition(.opacity)
                        .zIndex(15)
                }
                zaloProfileOverlay
            }
            .animation(.easeInOut(duration: 0.16), value: store.inspectingReactionsForMessage != nil)
            .animation(.easeInOut(duration: 0.16), value: zaloProfileTarget != nil)
        }
        .overlay {
            if isSettingsPresented {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.46)
                            .ignoresSafeArea()
                            .accessibilityHidden(true)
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
                        .accessibilityAddTraits(.isModal)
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
        .toolbarBackground(.hidden, for: .windowToolbar)
        .animation(.easeInOut(duration: 0.22), value: store.authState == .ready)
    }

    private var chatContent: some View {
        settingsContent
        .overlay {
            if store.showQuickSwitcher {
                ZStack {
                    Color.black.opacity(0.36)
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                        .onTapGesture {
                            store.showQuickSwitcher = false
                        }

                    QuickSwitcherView(store: store)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
                        .accessibilityAddTraits(.isModal)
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
                        .accessibilityHidden(true)
                        .onTapGesture {
                            store.closeNewChat()
                        }

                    NewChatSheet(store: store)
                        .frame(maxWidth: 460, maxHeight: 540)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
                        .accessibilityAddTraits(.isModal)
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
                        .accessibilityHidden(true)
                        .onTapGesture {
                            store.showRestoreSheet = false
                        }

                    store.restoreView()
                        .fixedSize()
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(0.32), radius: 22, y: 10)
                        .accessibilityAddTraits(.isModal)
                }
                .transition(.opacity)
                .zIndex(35)
            }
        }
        .animation(.easeInOut(duration: 0.16), value: store.showRestoreSheet)
    }

    var body: some View {
        chatContent
        .overlay {
            if let message = store.forwardingMessage {
                ZStack {
                    Color.black.opacity(0.42).ignoresSafeArea()
                        .accessibilityHidden(true)
                        .onTapGesture { store.forwardingMessage = nil }
                    ForwardMessageView(store: store, message: message) { store.forwardingMessage = nil }
                        .accessibilityAddTraits(.isModal)
                }
            }
        }
        .overlay {
            if let message = store.pendingUnsendMessage {
                ZStack {
                    Color.black.opacity(0.42).ignoresSafeArea()
                        .accessibilityHidden(true)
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
                    .accessibilityAddTraits(.isModal)
                }
            }
        }
        .overlay {
            AppActionMenuLayer(controller: actionMenu)
        }
        .overlay {
            ReactionPickerLayer(controller: reactionPicker)
        }
        .errorToast(message: activeErrorToastMessage, onDismiss: clearErrorToastMessages)
        .onDisappear {
            panelAnimationTask?.cancel()
            panelAnimationTask = nil
        }
        .environment(actionMenu)
        .environment(reactionPicker)
        .environment(\.avatarFallbackColor, store.activeProviderID.inboxThemeColor)
    }

    private var activeErrorToastMessage: String? {
        store.fileSendErrorMessage ?? store.pollSendErrorMessage
    }

    private func clearErrorToastMessages() {
        store.fileSendErrorMessage = nil
        store.pollSendErrorMessage = nil
    }

    private func openConnectModal() {
        guard let first = store.availableProviders.first(where: { !store.connectedProviders.contains($0) })
                ?? store.availableProviders.first(where: { $0 == .zalo }) else { return }
        modalProvider = first
        modalMovingForward = true
        withAnimation(.easeInOut(duration: 0.18)) { showConnectModal = true }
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

    private func sidebarResizeHandle(
        minWidth: CGFloat,
        maxWidth: CGFloat,
        currentEffectiveWidth: CGFloat,
        currentBubbleWidth: CGFloat
    ) -> some View {
        ZStack {
            HorizontalResizeCursorRegion()
                .background(Color.clear)

            Capsule()
                .fill(Color.primary.opacity(isResizingSidebar ? 0.32 : (isHoveringResizeHandle ? 0.18 : 0)))
                .frame(width: 2.5, height: isResizingSidebar ? 44 : 32)
                .animation(.easeOut(duration: 0.14), value: isHoveringResizeHandle || isResizingSidebar)
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHoveringResizeHandle = hovering
        }
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if sidebarDragStartWidth == nil {
                        sidebarDragStartWidth = currentEffectiveWidth
                        frozenBubbleWidth = currentBubbleWidth
                        isResizingSidebar = true
                    }
                    let startWidth = sidebarDragStartWidth ?? currentEffectiveWidth
                    let clamped = min(maxWidth, max(minWidth, startWidth + value.translation.width))
                    var transaction = Transaction()
                    transaction.animation = nil
                    withTransaction(transaction) {
                        sidebarWidth = clamped
                    }
                }
                .onEnded { _ in
                    sidebarDragStartWidth = nil
                    isResizingSidebar = false
                    frozenBubbleWidth = nil
                }
        )
        .help(store.l10n.inbox.dragResizeSidebar)
        .accessibilityLabel(store.l10n.inbox.resizeSidebar)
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
        let _ = OverlayOcclusionRegistry.shared.hasBlockingModal
        nsView.window?.invalidateCursorRects(for: nsView)
    }
}

private final class HorizontalResizeCursorView: NSView {
    override func resetCursorRects() {
        super.resetCursorRects()
        guard !OverlayOcclusionRegistry.shared.hasBlockingModal else { return }
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }
}

private struct WindowLiveResizeObserver: NSViewRepresentable {
    let onStart: () -> Void
    let onEnd: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onStart: onStart, onEnd: onEnd)
    }

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        context.coordinator.onStart = onStart
        context.coordinator.onEnd = onEnd
        context.coordinator.observe(window: nsView.window)
    }

    static func dismantleNSView(_ nsView: ObserverView, coordinator: Coordinator) {
        coordinator.stopObserving()
    }

    final class ObserverView: NSView {
        weak var coordinator: Coordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            coordinator?.observe(window: window)
        }
    }

    final class Coordinator: @unchecked Sendable {
        var onStart: () -> Void
        var onEnd: () -> Void
        private weak var observedWindow: NSWindow?
        private var tokens: [NSObjectProtocol] = []

        init(onStart: @escaping () -> Void, onEnd: @escaping () -> Void) {
            self.onStart = onStart
            self.onEnd = onEnd
        }

        func observe(window: NSWindow?) {
            guard observedWindow !== window else { return }
            stopObserving()
            guard let window else { return }
            observedWindow = window
            let nc = NotificationCenter.default
            tokens.append(
                nc.addObserver(forName: NSWindow.willStartLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.onStart()
                    }
                }
            )
            tokens.append(
                nc.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.onEnd()
                    }
                }
            )
        }

        func stopObserving() {
            let nc = NotificationCenter.default
            for token in tokens {
                nc.removeObserver(token)
            }
            tokens.removeAll()
            observedWindow = nil
        }

        deinit {
            stopObserving()
        }
    }
}
