import AppKit
import SwiftUI

struct MenuBarContentView: View {
    @Bindable var store: MessengerStore
    @Environment(\.openWindow) private var openWindow

    private var accent: Color {
        store.accentTheme.color
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ZStack {
            LiquidGlassBackground(accent: accent)

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label {
                        Text("Messenger")
                    } icon: {
                        SolarIcon(name: .chatRound, size: 16)
                    }
                        .font(.googleSans(size: 13.5, weight: .bold))
                    Spacer()
                    if store.unreadTotalCount > 0 {
                        Text("\(store.unreadTotalCount) unread")
                            .font(.googleSans(size: 11, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .liquidGlassPill(selected: true, accent: accent)
                    }
                }
                .padding(.horizontal, 4)

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)

                if store.threads.isEmpty {
                    Text(store.authState == .ready ? "No recent conversations" : "Sign in to view messages")
                        .font(.googleSans(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 4)
                } else {
                    VStack(spacing: 4) {
                        ForEach(store.threads.prefix(6)) { thread in
                            MenuBarThreadRow(thread: thread, accent: accent) {
                                store.selectThread(thread)
                                activateMainWindow()
                            }
                        }
                    }
                }

                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)

                HStack(spacing: 8) {
                    Button {
                        activateMainWindow()
                    } label: {
                        Text("Open Messenger")
                            .font(.googleSans(size: 12, weight: .semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .liquidGlassPill(selected: true, accent: accent)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        store.forceSync()
                    } label: {
                        SolarIcon(name: .refresh, size: 12)
                            .frame(width: 26, height: 26)
                            .liquidGlassPill(accent: accent)
                    }
                    .buttonStyle(.plain)
                    .help("Sync")

                    Button {
                        NSApp.terminate(nil)
                    } label: {
                        Text("Quit")
                            .font(.googleSans(size: 12, weight: .medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .liquidGlassPill(accent: accent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            .liquidGlassSurface(cornerRadius: 14, shadowRadius: 12, shadowY: 5)
            .padding(8)
        }
        .frame(width: 316)
    }

    private func activateMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
            win.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
    }
}

private struct MenuBarThreadRow: View {
    let thread: ThreadItem
    let accent: Color
    let onTap: () -> Void

    @State private var isHovering = false
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 9) {
            CachedAvatarView(urlString: thread.avatarURL, title: thread.title, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(thread.title)
                    .font(.googleSans(size: 12.5, weight: thread.isUnread ? .bold : .medium))
                    .lineLimit(1)
                Text(thread.snippet.isEmpty ? "Tap to open" : thread.snippet)
                    .font(.googleSans(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if thread.isUnread {
                Circle()
                    .fill(accent)
                    .frame(width: 7, height: 7)
                    .shadow(color: accent.opacity(0.6), radius: 3)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(isHovering ? (liquidGlassEnabled ? Color.primary.opacity(0.08) : Color(nsColor: .controlBackgroundColor)) : Color.clear, in: shape)
        .contentShape(shape)
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onTap)
    }
}
