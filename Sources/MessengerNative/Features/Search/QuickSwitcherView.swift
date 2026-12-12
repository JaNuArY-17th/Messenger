import SwiftUI

struct QuickSwitcherView: View {
    @Bindable var store: MessengerStore
    @State private var query = ""
    @FocusState private var isFocused: Bool

    private var accent: Color {
        store.accentTheme.color
    }

    private var matches: [ThreadItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return Array(store.threads.prefix(8)) }
        return store.threads.filter {
            $0.title.lowercased().contains(q) || $0.snippet.lowercased().contains(q)
        }
    }

    var body: some View {
        ZStack {
            LiquidGlassBackground(accent: accent)

            VStack(spacing: 12) {
                HStack(spacing: 9) {
                    SolarIcon(name: .magnifier, size: 14)
                        .foregroundStyle(.secondary)

                    TextField("Jump to conversation…", text: $query)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12))
                        .focused($isFocused)
                        .onSubmit {
                            if let first = matches.first {
                                store.selectThread(first)
                                store.showQuickSwitcher = false
                            }
                        }

                    Button("Esc") {
                        store.showQuickSwitcher = false
                    }
                    .font(.googleSans(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .liquidGlassPill(accent: accent)
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 12)
                .liquidGlassSingleLineInput(cornerRadius: 14, isFocused: isFocused, accent: accent)

                CustomScrollView {
                    LazyVStack(spacing: 4) {
                        if matches.isEmpty {
                            Text("No matching conversations")
                                .font(.googleSans(size: 13, weight: .regular))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 32)
                        } else {
                            ForEach(matches) { thread in
                                QuickSwitcherRow(thread: thread, accent: accent) {
                                    store.selectThread(thread)
                                    store.showQuickSwitcher = false
                                }
                            }
                        }
                    }
                }
                .frame(height: 270)
            }
            .padding(16)
            .liquidGlassSurface(cornerRadius: 14, shadowRadius: 20, shadowY: 10)
            .padding(12)
        }
        .frame(width: 468)
        .onAppear {
            isFocused = true
        }
    }
}

private struct QuickSwitcherRow: View {
    let thread: ThreadItem
    let accent: Color
    let onSelect: () -> Void

    @State private var isHovering = false
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: 10) {
            CachedAvatarView(urlString: thread.avatarURL, title: thread.title, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(thread.title)
                    .font(.googleSans(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                if !thread.snippet.isEmpty {
                    Text(thread.snippet)
                        .font(.googleSans(size: 12))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            if thread.isUnread {
                Circle()
                    .fill(accent)
                    .frame(width: 8, height: 8)
                    .shadow(color: accent.opacity(0.6), radius: 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isHovering ? (liquidGlassEnabled ? Color.primary.opacity(0.07) : Color(nsColor: .controlBackgroundColor)) : Color.clear, in: shape)
        .contentShape(shape)
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
    }
}
