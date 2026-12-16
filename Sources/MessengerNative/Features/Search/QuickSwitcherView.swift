import SwiftUI

struct QuickSwitcherView: View {
    @Bindable var store: MessengerStore
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    @State private var selectedIndex = 0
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

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Group {
            if liquidGlassEnabled {
                ZStack {
                    LiquidGlassBackground(accent: accent)

                    switcherContent
                        .padding(16)
                        .liquidGlassSurface(cornerRadius: 14, shadowRadius: 20, shadowY: 10)
                        .padding(12)
                }
            } else {
                switcherContent
                    .padding(16)
                    .background(MessengerDesktop(scheme: colorScheme).canvas)
            }
        }
        .frame(width: 468)
        .onKeyPress(.upArrow) {
            if selectedIndex > 0 { selectedIndex -= 1 }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if selectedIndex + 1 < matches.count { selectedIndex += 1 }
            return .handled
        }
        .onAppear {
            selectedIndex = 0
            isFocused = true
        }
    }

    private var switcherContent: some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                SolarIcon(name: .magnifier, size: 14)
                    .foregroundStyle(.secondary)

                TextField(store.l10n.searchMessenger, text: $query)
                    .textFieldStyle(.plain)
                    .font(.googleSans(size: 12))
                    .focused($isFocused)
                    .onChange(of: query) { _, _ in
                        selectedIndex = 0
                    }
                    .onSubmit {
                        let list = matches
                        guard !list.isEmpty else { return }
                        let idx = min(max(0, selectedIndex), list.count - 1)
                        store.selectThread(list[idx])
                        store.showQuickSwitcher = false
                    }

                Button("Esc") {
                    store.showQuickSwitcher = false
                }
                .font(.googleSans(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    liquidGlassEnabled
                        ? AnyShapeStyle(Color.clear)
                        : AnyShapeStyle(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)),
                    in: Capsule()
                )
                .modifier(ConditionalGlassPillModifier(enabled: liquidGlassEnabled, accent: accent))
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
                        ForEach(Array(matches.enumerated()), id: \.element.id) { idx, thread in
                            QuickSwitcherRow(thread: thread, isHighlighted: idx == selectedIndex, accent: accent) {
                                store.selectThread(thread)
                                store.showQuickSwitcher = false
                            }
                        }
                    }
                }
            }
            .frame(height: 270)
        }
    }
}

private struct ConditionalGlassPillModifier: ViewModifier {
    let enabled: Bool
    let accent: Color

    func body(content: Content) -> some View {
        if enabled {
            content.liquidGlassPill(accent: accent)
        } else {
            content
        }
    }
}

private struct QuickSwitcherRow: View {
    let thread: ThreadItem
    var isHighlighted: Bool = false
    let accent: Color
    let onSelect: () -> Void

    @State private var isHovering = false
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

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
        .background(
            (isHighlighted || isHovering)
                ? (liquidGlassEnabled ? accent.opacity(isHighlighted ? 0.16 : 0.08) : Color(nsColor: .controlBackgroundColor))
                : Color.clear,
            in: shape
        )
        .contentShape(shape)
        .onHover { isHovering = $0 }
        .onTapGesture(perform: onSelect)
    }
}
