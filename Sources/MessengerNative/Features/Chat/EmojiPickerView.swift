import SwiftUI

private struct EmojiCatalogEntry: Identifiable, Hashable, Sendable {
    let emoji: String
    let name: String
    let category: String

    var id: String { emoji }
}

private struct EmojiCatalogData: Sendable {
    let entriesByCategory: [String: [EmojiCatalogEntry]]
    let namesByEmoji: [String: String]
}

private enum EmojiCatalog {
    static let categories = [
        "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink",
        "Travel & Places", "Activities", "Objects", "Symbols", "Flags"
    ]

    static func load() -> EmojiCatalogData {
        guard let url = Bundle.module.url(forResource: "emoji-test", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else {
            return EmojiCatalogData(entriesByCategory: [:], namesByEmoji: [:])
        }

        let validCategories = Set(categories)
        var category = ""
        var entriesByCategory: [String: [EmojiCatalogEntry]] = [:]
        var namesByEmoji: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let row = String(line)
            if row.hasPrefix("# group: ") {
                category = String(row.dropFirst("# group: ".count))
                continue
            }
            guard validCategories.contains(category), row.contains("; fully-qualified") else { continue }
            let parts = row.split(separator: "#", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let detail = parts[1].trimmingCharacters(in: .whitespaces)
            let tokens = detail.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard tokens.count == 2 else { continue }
            let entry = EmojiCatalogEntry(emoji: String(tokens[0]), name: String(tokens[1]), category: category)
            entriesByCategory[category, default: []].append(entry)
            namesByEmoji[entry.emoji] = entry.name
        }
        return EmojiCatalogData(entriesByCategory: entriesByCategory, namesByEmoji: namesByEmoji)
    }
}

struct EmojiPickerView: View {
    let onSelect: (String) -> Void

    @AppStorage("messenger.emoji.recent") private var recentEmojiText = ""
    @State private var searchText = ""
    @State private var selectedCategory = EmojiCatalog.categories[0]
    @State private var entriesByCategory: [String: [EmojiCatalogEntry]] = [:]
    @State private var namesByEmoji: [String: String] = [:]

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 8)
    private var recents: [String] { Array(recentEmojiText.split(separator: "\n").map(String.init).prefix(24)) }
    private var normalizedQuery: String { searchText.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if normalizedQuery.isEmpty, !recents.isEmpty {
                            emojiSection(title: "Đã dùng gần đây", id: "recent", emojis: recents)
                        }

                        ForEach(visibleCategories, id: \.self) { category in
                            let entries = visibleEntries(for: category)
                            if !entries.isEmpty {
                                emojiSection(title: localizedName(category), id: category, emojis: entries.map(\.emoji))
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 330)
                .onChange(of: selectedCategory) { _, category in
                    guard normalizedQuery.isEmpty else { return }
                    withAnimation(.easeInOut(duration: 0.18)) { proxy.scrollTo(category, anchor: .top) }
                }
            }

            categoryBar
        }
        .frame(width: 322)
        .liquidGlassSurface(cornerRadius: 16, shadowRadius: 18, shadowY: 8)
        .task {
            guard entriesByCategory.isEmpty else { return }
            let catalog = await Task.detached(priority: .utility) {
                EmojiCatalog.load()
            }.value
            entriesByCategory = catalog.entriesByCategory
            namesByEmoji = catalog.namesByEmoji
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            SolarIcon(name: .magnifier, size: 15)
                .foregroundStyle(.secondary)
            TextField("Tìm kiếm biểu tượng cảm xúc", text: $searchText)
                .textFieldStyle(.plain)
                .font(.googleSans(size: 13))
            if !searchText.isEmpty {
                Button { searchText = "" } label: { SolarIcon(name: .closeCircle, size: 14).foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 38)
        .background(Color.primary.opacity(0.09), in: Capsule())
    }

    private var categoryBar: some View {
        HStack(spacing: 0) {
            ForEach(EmojiCatalog.categories.indices, id: \.self) { index in
                let category = EmojiCatalog.categories[index]
                Button {
                    selectedCategory = category
                } label: {
                    Image(systemName: categorySymbols[index])
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(selectedCategory == category ? Color.accentColor : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(localizedName(category))
                .accessibilityLabel(localizedName(category))
            }
        }
        .padding(.horizontal, 5)
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 0.5) }
    }

    private var categorySymbols: [String] { ["face.smiling", "person.fill", "pawprint.fill", "fork.knife", "car.fill", "soccerball", "lightbulb", "at", "flag"] }

    private var visibleCategories: [String] {
        normalizedQuery.isEmpty ? EmojiCatalog.categories : EmojiCatalog.categories.filter { !visibleEntries(for: $0).isEmpty }
    }

    private func visibleEntries(for category: String) -> [EmojiCatalogEntry] {
        let entries = entriesByCategory[category] ?? []
        guard !normalizedQuery.isEmpty else { return entries }
        return entries.filter {
            $0.name.localizedCaseInsensitiveContains(normalizedQuery) || $0.emoji.contains(normalizedQuery)
        }
    }

    private func emojiSection(title: String, id: String, emojis: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.googleSans(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
                .id(id)
            LazyVGrid(columns: columns, spacing: 3) {
                ForEach(emojis, id: \.self) { emoji in
                    Button { select(emoji) } label: {
                        Text(emoji)
                            .font(.system(size: 23))
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(namesByEmoji[emoji] ?? emoji)
                }
            }
        }
    }

    private func select(_ emoji: String) {
        var updated = recents.filter { $0 != emoji }
        updated.insert(emoji, at: 0)
        recentEmojiText = updated.prefix(24).joined(separator: "\n")
        onSelect(emoji)
    }

    private func localizedName(_ category: String) -> String {
        switch category {
        case "Smileys & Emotion": "Mặt cười và hình người"
        case "People & Body": "Con người và cơ thể"
        case "Animals & Nature": "Động vật và thiên nhiên"
        case "Food & Drink": "Đồ ăn và thức uống"
        case "Travel & Places": "Du lịch và địa điểm"
        case "Activities": "Hoạt động"
        case "Objects": "Đồ vật"
        case "Symbols": "Biểu tượng"
        case "Flags": "Cờ"
        default: category
        }
    }
}
