import SwiftUI

struct ComposerMentionPickerView: View {
    let candidates: [MentionCandidate]
    @Binding var selectedIndex: Int
    let accent: Color
    let onSelect: (MentionCandidate) -> Void

    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @Environment(\.colorScheme) private var colorScheme

    static let rowHeight: CGFloat = 46
    static let rowSpacing: CGFloat = 2
    static let listPadding: CGFloat = 6

    static func panelHeight(for count: Int) -> CGFloat {
        let visibleCount = min(count, 5)
        guard visibleCount > 0 else { return 0 }
        return CGFloat(visibleCount) * rowHeight
            + CGFloat(max(0, visibleCount - 1)) * rowSpacing
            + listPadding * 2
    }

    private var panelHeight: CGFloat {
        Self.panelHeight(for: candidates.count)
    }

    var body: some View {
        ScrollViewReader { proxy in
            CustomScrollView(showsIndicators: candidates.count > 5) {
                LazyVStack(spacing: Self.rowSpacing) {
                    ForEach(candidates.indices, id: \.self) { index in
                        rowContainer(index: index, candidate: candidates[index])
                    }
                }
                .padding(.leading, Self.listPadding)
                .padding(.trailing, candidates.count > 5 ? 16 : Self.listPadding)
            }
            .onChange(of: selectedIndex) { _, newIndex in
                guard candidates.indices.contains(newIndex) else { return }
                let anchor: UnitPoint? = newIndex == 0 ? .top : (newIndex == candidates.count - 1 ? .bottom : nil)
                withAnimation(.easeOut(duration: 0.1)) {
                    proxy.scrollTo(candidates[newIndex].id, anchor: anchor)
                }
            }
        }
        .frame(width: 300, height: panelHeight)
        .background {
            if liquidGlassEnabled {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(colorScheme == .dark ? Color(red: 0.16, green: 0.17, blue: 0.18) : Color(nsColor: .windowBackgroundColor))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 1)
        }
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.42 : 0.16), radius: 14, y: 6)
    }

    private var activeIndex: Int {
        candidates.indices.contains(selectedIndex) ? selectedIndex : 0
    }

    @ViewBuilder
    private func rowContainer(index: Int, candidate: MentionCandidate) -> some View {
        row(candidate, isSelected: index == activeIndex)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onTapGesture {
                onSelect(candidate)
            }
            .onHover { hovering in
                if hovering {
                    selectedIndex = index
                }
            }
            .padding(.top, index == 0 ? Self.listPadding : 0)
            .padding(.bottom, index == candidates.count - 1 ? Self.listPadding : 0)
            .id(candidate.id)
    }

    @ViewBuilder
    private func row(_ candidate: MentionCandidate, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            avatar(for: candidate)
            VStack(alignment: .leading, spacing: 1) {
                Text(candidate.primaryTitle)
                    .font(.googleSans(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let subtitle = candidate.secondarySubtitle {
                    Text(subtitle)
                        .font(.googleSans(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08))
            }
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(accent, lineWidth: 1.5)
            }
        }
    }

    @ViewBuilder
    private func avatar(for candidate: MentionCandidate) -> some View {
        switch candidate {
        case let .participant(participant, _, _):
            ConversationAvatarView(
                urlString: participant.avatarURL.isEmpty ? nil : participant.avatarURL,
                title: participant.name.isEmpty ? participant.displayName : participant.name,
                members: [],
                size: 30
            )
        case .everyone:
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.09))
                Image(systemName: "person.3.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            .frame(width: 30, height: 30)
        }
    }
}
