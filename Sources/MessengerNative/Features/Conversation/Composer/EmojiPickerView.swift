import SwiftUI

struct EmojiCatalogEntry: Identifiable, Hashable, Sendable {
    let emoji: String
    let name: String
    let category: String

    var id: String { emoji }
}

enum EmojiCatalog {
    static let categories = [
        "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink",
        "Travel & Places", "Activities", "Objects", "Symbols", "Flags"
    ]
    private static let categorySet = Set(categories)

    static func parseGroupedEntries(from text: String) -> [String: [EmojiCatalogEntry]] {
        var category = ""
        var grouped: [String: [EmojiCatalogEntry]] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("# group: ") {
                category = String(line.dropFirst("# group: ".count))
                continue
            }
            guard categorySet.contains(category), line.contains("; fully-qualified") else { continue }
            guard let hashIdx = line.firstIndex(of: "#") else { continue }
            let detail = line[line.index(after: hashIdx)...].drop(while: \.isWhitespace)
            guard let spaceIdx = detail.firstIndex(where: \.isWhitespace) else { continue }
            let emoji = String(detail[..<spaceIdx])
            let name = String(detail[spaceIdx...].drop(while: \.isWhitespace))
            guard !emoji.isEmpty, !name.isEmpty else { continue }
            grouped[category, default: []].append(EmojiCatalogEntry(emoji: emoji, name: name, category: category))
        }
        return grouped
    }
}

@MainActor
private final class EmojiCatalogLoader {
    static let shared = EmojiCatalogLoader()
    private(set) var cached: [String: [EmojiCatalogEntry]] = [:]
    private(set) var namesByEmoji: [String: String] = [:]
    private var inFlight: Task<([String: [EmojiCatalogEntry]], [String: String]), Never>?

    func load() async -> ([String: [EmojiCatalogEntry]], [String: String]) {
        if !cached.isEmpty { return (cached, namesByEmoji) }
        if let inFlight { return await inFlight.value }
        let task = Task.detached(priority: .utility) { () -> ([String: [EmojiCatalogEntry]], [String: String]) in
            guard let url = Bundle.module.url(forResource: "emoji-test", withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return ([:], [:]) }
            let grouped = EmojiCatalog.parseGroupedEntries(from: text)
            var names: [String: String] = [:]
            for list in grouped.values {
                for entry in list {
                    names[entry.emoji] = entry.name
                }
            }
            return (grouped, names)
        }
        inFlight = task
        let loaded = await task.value
        cached = loaded.0
        namesByEmoji = loaded.1
        inFlight = nil
        return loaded
    }
}

struct EmojiPickerView: View {
    var width: CGFloat = 322
    var embedded = false
    var maxGridHeight: CGFloat = 330
    let onSelect: (String) -> Void

    @AppStorage("messenger.emoji.recent") private var recentEmojiText = ""
    @State private var searchText = ""
    @State private var selectedCategory = EmojiCatalog.categories[0]
    @State private var groupedEntries: [String: [EmojiCatalogEntry]] = EmojiCatalogLoader.shared.cached
    @State private var namesByEmoji: [String: String] = EmojiCatalogLoader.shared.namesByEmoji

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 3), count: 8)
    private var recents: [String] { Array(recentEmojiText.split(separator: "\n").map(String.init).prefix(24)) }
    private var normalizedQuery: String { searchText.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).trimmingCharacters(in: .whitespacesAndNewlines) }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    @ViewBuilder var body: some View {
        if embedded {
            pickerContent
        } else {
            pickerContent.liquidGlassSurface(cornerRadius: 16, shadowRadius: 18, shadowY: 8)
        }
    }

    private var pickerContent: some View {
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

                        if groupedEntries.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                SkeletonBone(width: 110, height: 12, cornerRadius: 4)
                                LazyVGrid(columns: columns, spacing: 6) {
                                    ForEach(0..<24, id: \.self) { _ in
                                        SkeletonBone(height: 28, cornerRadius: 8)
                                    }
                                }
                            }
                            .padding(.top, 4)
                        } else {
                            ForEach(visibleCategories, id: \.self) { category in
                                let entries = visibleEntries(for: category)
                                if !entries.isEmpty {
                                    emojiSection(title: localizedName(category), id: category, emojis: entries.map(\.emoji))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: maxGridHeight)
                .onChange(of: selectedCategory) { _, category in
                    guard normalizedQuery.isEmpty else { return }
                    withAnimation(.easeInOut(duration: 0.18)) { proxy.scrollTo(category, anchor: .top) }
                }
            }

            categoryBar
        }
        .frame(width: width)
        .task {
            if groupedEntries.isEmpty {
                let loaded = await EmojiCatalogLoader.shared.load()
                groupedEntries = loaded.0
                namesByEmoji = loaded.1
            }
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
        let items = groupedEntries[category] ?? []
        guard !normalizedQuery.isEmpty else { return items }
        return items.filter { $0.name.localizedCaseInsensitiveContains(normalizedQuery) || $0.emoji.contains(normalizedQuery) }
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
