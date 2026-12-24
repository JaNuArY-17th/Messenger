import AppKit
import SwiftUI

private final class ZaloFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ZaloFloatingChatController {
    private var panel: ZaloFloatingPanel?
    private var expanded = false

    func update(enabled: Bool, store: WorkspaceStore, calls: CallCoordinator, liquidGlass: Bool) {
        guard enabled, store.zaloSession?.account != nil else { close(); return }
        guard panel == nil else { return }
        let window = ZaloFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 56, height: 56),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let menu = AppActionMenuController()
        let reactions = ReactionPickerController()
        window.contentView = NSHostingView(rootView:
            ZaloFloatingChatView(store: store, onExpand: { [weak self] in self?.resize(expanded: $0) })
                .overlay { AppActionMenuLayer(controller: menu) }
                .overlay { ReactionPickerLayer(controller: reactions) }
                .environment(menu)
                .environment(reactions)
                .environment(calls)
                .environment(\.liquidGlassEnabled, liquidGlass)
                .environment(\.font, .googleSans(size: 13))
        )
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        window.setFrameOrigin(NSPoint(x: screen.maxX - 64, y: screen.midY - 28))
        panel = window
        expanded = false
        window.orderFrontRegardless()
    }

    private func resize(expanded: Bool) {
        guard let panel, self.expanded != expanded else { return }
        self.expanded = expanded
        let screen = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        let old = panel.frame
        let size = expanded ? NSSize(width: min(390, screen.width), height: min(560, screen.height)) : NSSize(width: 56, height: 56)
        let x = max(screen.minX, min(old.maxX - size.width, screen.maxX - size.width))
        let y = max(screen.minY, min(old.midY - size.height / 2, screen.maxY - size.height))
        panel.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true, animate: false)
        if expanded { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
    }

    func close() {
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        expanded = false
    }
}

private struct ZaloFloatingChatView: View {
    @Bindable var store: WorkspaceStore
    let onExpand: (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @State private var expanded = false
    @State private var threadID: String?
    @State private var query = ""

    private var threads: [Conversation] {
        let all = store.zaloSession?.visibleZaloThreads ?? []
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? all : all.filter { $0.title.localizedStandardContains(q) }
    }

    var body: some View {
        Group {
            if !expanded {
                Button {
                    expanded = true
                    threadID = nil
                    onExpand(true)
                } label: {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .background(store.accentTheme.color, in: Circle())
                        .overlay {
                            if liquidGlassEnabled {
                                Circle().fill(.ultraThinMaterial).opacity(0.22)
                                Circle().strokeBorder(.white.opacity(colorScheme == .dark ? 0.18 : 0.46), lineWidth: 0.8)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if let count = store.zaloSession?.unreadTotalCount, count > 0 {
                                Text("\(count)").font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.white).padding(4).background(.red, in: Capsule())
                            }
                        }
                }
                .buttonStyle(.plain)
                .help("Tin nhắn Zalo mới")
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Button {
                            if threadID != nil { threadID = nil }
                            else { collapse() }
                        } label: {
                            Image(systemName: threadID == nil ? "bubble.left.and.bubble.right" : "chevron.left")
                        }
                        Text(threadID == nil ? "Tin nhắn Zalo" : (store.activeThread?.title ?? "Zalo"))
                            .font(.headline).lineLimit(1)
                        Spacer()
                        Button { collapse() } label: { Image(systemName: "xmark") }
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                    Divider()
                    if let threadID, store.activeProviderID == .zalo, store.selectedThreadID == threadID {
                        if store.showThreadInfo {
                            HStack {
                                Text("Thông tin hội thoại").font(.headline)
                                Spacer()
                                Button("Đóng") { store.showThreadInfo = false }
                            }.padding(12)
                            ScrollView { ThreadInfoView(store: store) }
                        } else {
                            ChatView(store: store)
                        }
                    } else {
                        TextField("Tìm người hoặc nhóm", text: $query)
                            .textFieldStyle(LiquidGlassTextFieldStyle()).padding(10)
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(threads) { thread in
                                    Button {
                                        store.navigate(to: .provider(.zalo))
                                        store.zaloSession?.selectThread(thread)
                                        threadID = thread.id
                                        query = ""
                                    } label: {
                                        HStack(spacing: 10) {
                                            CachedAvatarView(urlString: thread.avatarURL, title: thread.title, size: 36)
                                            VStack(alignment: .leading) {
                                                Text(thread.title).font(.system(size: 13, weight: .semibold))
                                                Text(thread.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                            }
                                            Spacer()
                                            if thread.isUnread { Circle().fill(store.accentTheme.color).frame(width: 7, height: 7) }
                                        }
                                        .padding(8).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                .liquidGlassSurface(cornerRadius: 16, shadowRadius: 12, shadowY: 5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if expanded, threadID != nil, let message = store.forwardingMessage {
                ZStack {
                    Color.black.opacity(0.42)
                    ForwardMessageView(store: store, message: message) { store.forwardingMessage = nil }
                        .padding(12)
                }
            }
        }
        .overlay {
            if expanded, threadID != nil, let message = store.pendingUnsendMessage {
                ZStack {
                    Color.black.opacity(0.42)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(store.l10n.unsendConfirmTitle).font(.headline)
                        Text(store.l10n.unsendConfirmBody)
                        HStack {
                            Button(store.l10n.cancel) { store.pendingUnsendMessage = nil }
                            Button(store.l10n.unsend) {
                                store.pendingUnsendMessage = nil
                                store.zaloSession?.unsendMessage(message)
                            }
                        }
                    }
                    .padding(16)
                    .liquidGlassSurface(cornerRadius: 14, shadowRadius: 10, shadowY: 4)
                }
            }
        }
        .onExitCommand { if expanded { collapse() } }
    }

    private func collapse() {
        expanded = false
        threadID = nil
        query = ""
        onExpand(false)
    }
}
