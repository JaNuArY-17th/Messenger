import SwiftUI
import AppKit

struct MainSplitView: View {
    @Bindable var store: MessengerStore
    @Binding var appearanceColorScheme: String
    @Binding var liquidGlassEnabled: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var sidebarWidth: CGFloat?
    @AppStorage("messenger.navigationRailExpanded") private var isNavRailExpanded = true
    private static let panelAnimation: Animation = .spring(response: 0.28, dampingFraction: 0.88)
    @State private var isPanelAnimating = false
    @State private var panelAnimationTask: Task<Void, Never>?
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var isChatListCollapsed = false
    @State private var focusSearchOnExpand = false
    @State private var isSettingsPresented = false

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ZStack {
            if store.authState != .ready {
                NativeAuthView(store: store)
                    .transition(.opacity)
            } else {
                GeometryReader { geometry in
                    let selected = store.selectedThreadID != nil || store.activeHeader != nil
                    let showInfo = selected && store.showThreadInfo
                    let gap = MessengerDesktop.gap
                    let railWidth: CGFloat = isNavRailExpanded ? 190 : 50
                    let available = geometry.size.width - railWidth - 3 * gap
                    let preferredWidth = sidebarWidth ?? min(480, max(300, geometry.size.width * 0.30))
                    let width = min(preferredWidth, max(260, available - gap - 390))
                    let inlineInfo = showInfo && available - (isChatListCollapsed ? 0 : width + gap) >= 706

                    let chatWidth = available - (isChatListCollapsed ? 0 : width + gap) - (inlineInfo ? 296 + gap : 0)
                    let maxBubbleWidth = MessengerDesktop.bubbleWidth(in: chatWidth)

                    HStack(spacing: gap) {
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
                            }
                        )
                        if !isChatListCollapsed {
                            VStack(spacing: 0) {
                                if store.isE2EEPinChallengeActive {
                                    HStack(spacing: 8) {
                                        Button(store.l10n.restoreEncryptedMessages) {
                                            store.openRestoreMessagesSheet()
                                        }
                                        Spacer()
                                        Button {
                                            store.dismissE2EEPinChallenge()
                                        } label: {
                                            Image(systemName: "xmark")
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(store.l10n.cancel)
                                    }
                                    .font(.caption)
                                    .padding(10)
                                }
                                SidebarView(store: store, focusOnAppear: focusSearchOnExpand) {
                                    focusSearchOnExpand = false
                                    animatePanelChange { isChatListCollapsed = true }
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                            .frame(width: width)
                            .messengerPanel(colorScheme)
                            .overlay(alignment: .trailing) { sidebarResizeHandle(width: width).offset(x: 4) }
                            .transition(.move(edge: .leading))
                            .zIndex(1)
                        }
                        ZStack {
                            if selected {
                                ChatView(store: store, isChatListCollapsed: isChatListCollapsed,
                                         stabilizedMaxBubbleWidth: maxBubbleWidth, isPanelAnimating: isPanelAnimating) {
                                    focusSearchOnExpand = false
                                    animatePanelChange { isChatListCollapsed.toggle() }
                                }
                            } else {
                                emptyDetailState
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .messengerPanel(colorScheme)
                        if inlineInfo {
                            ThreadInfoView(store: store).frame(width: 296).messengerPanel(colorScheme)
                        }
                    }
                    .padding(gap)
                    .background(MessengerDesktop(scheme: colorScheme).backdrop)
                    .overlay(alignment: .trailing) {
                        if showInfo && !inlineInfo {
                            Color.black.opacity(0.2)
                                .onTapGesture { store.showThreadInfo = false }
                                .overlay(alignment: .trailing) {
                                    ThreadInfoView(store: store)
                                        .frame(width: 296)
                                        .background(MessengerDesktop(scheme: colorScheme).canvas)
                                        .overlay(alignment: .topTrailing) {
                                            CloseCircleButton { store.showThreadInfo = false }.padding(10)
                                        }
                                }
                        }
                    }
                    .overlay {
                        if selected && store.previewImageURL != nil {
                            PhotoViewerOverlay(store: store)
                        }
                    }
                    .animation(.easeInOut(duration: 0.18), value: isChatListCollapsed)
                    .animation(Self.panelAnimation, value: isNavRailExpanded)
                    .onChange(of: store.selectedFolder) { _, _ in
                        if isChatListCollapsed {
                            animatePanelChange { isChatListCollapsed = false }
                        }
                    }
                    .onChange(of: store.searchFocusTrigger) { _, _ in
                        focusSearchOnExpand = isChatListCollapsed
                        isChatListCollapsed = false
                    }
                    .onChange(of: !selected) { _, noSelection in
                        if noSelection { isChatListCollapsed = false }
                    }
                }
                .ignoresSafeArea(.container, edges: .top)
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

    private func sidebarResizeHandle(width: CGFloat) -> some View {
        HorizontalResizeCursorRegion()
        .background(Color.clear)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if sidebarDragStartWidth == nil {
                        sidebarDragStartWidth = width
                    }
                    let startWidth = sidebarDragStartWidth ?? width
                    sidebarWidth = min(480, max(260, startWidth + value.translation.width))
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
        VStack(spacing: 16) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 56))
                .foregroundStyle(store.accentTheme.color)
                .accessibilityHidden(true)

            Text(store.l10n.noThreadSelected)
                .font(.system(size: 18, weight: .semibold))
                .multilineTextAlignment(.center)
            if store.e2eeRestoreAvailable && !store.isE2EEPinChallengeActive {
                Button(store.l10n.restoreEncryptedMessages) { store.openRestoreMessagesSheet() }
                    .buttonStyle(.borderedProminent)
            }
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
