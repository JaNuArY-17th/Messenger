import AppKit
import SwiftUI

struct ReactionDetailsModal: View {
    @Bindable var store: MessengerStore
    let message: ChatMessage

    @State private var selectedEmojiFilter: String? = nil
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled

    private var accent: Color { store.accentTheme.color }

    private var totalCount: Int {
        if !store.reactionDetails.isEmpty {
            return store.reactionDetails.count
        }
        return message.reactions.reduce(0) { $0 + max(1, $1.count) }
    }

    private var filteredDetails: [MessageReactionDetail] {
        guard let selectedEmojiFilter else { return store.reactionDetails }
        let target = ReactionSummary.normalizeEmoji(selectedEmojiFilter)
        return store.reactionDetails.filter { ReactionSummary.normalizeEmoji($0.emoji) == target }
    }

    private var tabItems: [MessageReaction] {
        if !store.reactionDetails.isEmpty {
            var counts: [String: Int] = [:]
            var order: [String] = []
            for item in store.reactionDetails {
                let norm = ReactionSummary.normalizeEmoji(item.emoji)
                if counts[norm] == nil {
                    order.append(item.emoji)
                }
                counts[norm, default: 0] += 1
            }
            return order.map { emoji in
                MessageReaction(emoji: emoji, count: counts[ReactionSummary.normalizeEmoji(emoji)] ?? 1)
            }
        }
        return message.reactions
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .onTapGesture {
                    store.closeReactionDetails()
                }

            VStack(spacing: 0) {
                header
                tabBar
                Divider().opacity(0.2)
                contentList
            }
            .frame(width: 440)
            .frame(maxHeight: 380)
            .liquidGlassSurface(cornerRadius: 14, shadowRadius: 22, shadowY: 10)
        }
        .onKeyPress(.escape) {
            store.closeReactionDetails()
            return .handled
        }
    }

    private var header: some View {
        ZStack {
            Text(store.l10n.messageReactionsTitle)
                .font(.googleSans(size: 16, weight: .bold))
                .foregroundStyle(.primary)

            HStack {
                Spacer()
                CloseCircleButton(size: 28, iconSize: 12, accessibilityLabelText: store.l10n.close) {
                    store.closeReactionDetails()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                tabButton(
                    title: "\(store.l10n.allReactionsTab) \(totalCount)",
                    emoji: nil,
                    isSelected: selectedEmojiFilter == nil
                ) {
                    selectedEmojiFilter = nil
                }

                ForEach(tabItems) { reaction in
                    let selected = selectedEmojiFilter.map {
                        ReactionSummary.normalizeEmoji($0) == ReactionSummary.normalizeEmoji(reaction.emoji)
                    } ?? false
                    tabButton(
                        title: "\(reaction.count)",
                        emoji: reaction.emoji,
                        isSelected: selected
                    ) {
                        selectedEmojiFilter = reaction.emoji
                    }
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func tabButton(
        title: String,
        emoji: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                HStack(spacing: 5) {
                    if let emoji {
                        Text(emoji)
                            .font(.system(size: 15))
                    }
                    Text(title)
                        .font(.googleSans(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? accent : .secondary)
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)

                Rectangle()
                    .fill(isSelected ? accent : Color.clear)
                    .frame(height: 2.5)
                    .clipShape(Capsule())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var contentList: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                if store.isLoadingReactionDetails {
                    ForEach(0..<3, id: \.self) { _ in
                        reactorSkeletonRow
                    }
                } else if !filteredDetails.isEmpty {
                    ForEach(filteredDetails) { detail in
                        reactorRow(detail)
                    }
                } else {
                    ForEach(tabItems.filter {
                        guard let selectedEmojiFilter else { return true }
                        return ReactionSummary.normalizeEmoji($0.emoji) == ReactionSummary.normalizeEmoji(selectedEmojiFilter)
                    }) { reaction in
                        HStack(spacing: 12) {
                            Text(reaction.emoji)
                                .font(.system(size: 22))
                            Text("\(max(1, reaction.count))")
                                .font(.googleSans(size: 14, weight: .semibold))
                            Spacer()
                            Button {
                                store.react(to: message, emoji: reaction.emoji)
                                store.closeReactionDetails()
                            } label: {
                                Text(store.l10n.clickToRemoveReaction)
                                    .font(.googleSans(size: 12, weight: .medium))
                                    .foregroundStyle(accent)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .frame(minHeight: 140)
    }

    private func reactorRow(_ detail: MessageReactionDetail) -> some View {
        Button {
            if detail.canRemove {
                store.react(to: message, emoji: detail.emoji)
                store.closeReactionDetails()
            } else if let href = detail.profileHref,
                      let url = URL(string: href.hasPrefix("http") ? href : "https://www.messenger.com\(href)") {
                NSWorkspace.shared.open(url)
            }
        } label: {
            HStack(spacing: 12) {
                CachedAvatarView(
                    urlString: detail.avatarURL,
                    title: detail.reactorName,
                    size: 38
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.reactorName)
                        .font(.googleSans(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let subtitle = detail.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.googleSans(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(detail.emoji)
                    .font(.system(size: 20))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var reactorSkeletonRow: some View {
        HStack(spacing: 12) {
            SkeletonCircle(size: 38)
            VStack(alignment: .leading, spacing: 5) {
                SkeletonBone(width: 128, height: 12, cornerRadius: 5)
                SkeletonBone(width: 96, height: 10, cornerRadius: 4)
            }
            Spacer()
            SkeletonCircle(size: 20)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .accessibilityHidden(true)
    }
}
