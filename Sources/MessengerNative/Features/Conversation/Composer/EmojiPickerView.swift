import CoreText
import SwiftUI

struct EmojiCatalogEntry: Identifiable, Hashable, Sendable {
    let emoji: String
    let name: String
    let category: String
    let skinToneVariants: [String]

    init(emoji: String, name: String, category: String, skinToneVariants: [String] = []) {
        self.emoji = emoji
        self.name = name
        self.category = category
        self.skinToneVariants = skinToneVariants
    }

    var id: String { emoji }
}

enum EmojiCatalog {
    static let categories = [
        "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink",
        "Travel & Places", "Activities", "Objects", "Symbols", "Flags"
    ]
    static let skinToneScalars: [UInt32] = [0x1F3FB, 0x1F3FC, 0x1F3FD, 0x1F3FE, 0x1F3FF]
    private static let skinToneScalarSet = Set(skinToneScalars)
    private static let categorySet = Set(categories)

    static func isRenderable(_ emoji: String, font: CTFont? = nil) -> Bool {
        if MetaEmojiStore.shared.hasImage(for: emoji) {
            return true
        }
        let emojiFont = font ?? CTFontCreateWithName("AppleColorEmoji" as CFString, 20, nil)
        let attr = NSAttributedString(string: emoji, attributes: [.font: emojiFont])
        let line = CTLineCreateWithAttributedString(attr)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], !runs.isEmpty else {
            return false
        }
        for run in runs {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            guard let runFontObj = attrs[kCTFontAttributeName as String],
                  CFGetTypeID(runFontObj as CFTypeRef) == CTFontGetTypeID() else { return false }
            let runFont = unsafeBitCast(runFontObj as CFTypeRef, to: CTFont.self)
            let fontName = CTFontCopyPostScriptName(runFont) as String
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRangeMake(0, count), &glyphs)
            if fontName != "AppleColorEmoji" || glyphs.contains(0) {
                return false
            }
        }
        return true
    }

    static func containsSkinTone(_ emoji: String) -> Bool {
        emoji.unicodeScalars.contains { skinToneScalarSet.contains($0.value) }
    }

    private static func baseKey(for scalars: [UInt32]) -> [UInt32] {
        scalars.filter { !skinToneScalarSet.contains($0) && $0 != 0xFE0F }
    }

    static func parseGroupedEntries(from text: String) -> [String: [EmojiCatalogEntry]] {
        let appleEmojiFont = CTFontCreateWithName("AppleColorEmoji" as CFString, 20, nil)
        var category = ""
        var baseGrouped: [String: [EmojiCatalogEntry]] = [:]
        var keyToBaseEmoji: [[UInt32]: String] = [:]
        var variantsByBase: [String: [Int: String]] = [:]

        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("# group: ") {
                category = String(line.dropFirst("# group: ".count))
                continue
            }
            guard categorySet.contains(category), line.contains("; fully-qualified") else { continue }
            guard let semiIdx = line.firstIndex(of: ";"),
                  let hashIdx = line.firstIndex(of: "#") else { continue }

            let codepoints = line[..<semiIdx]
                .split(whereSeparator: \.isWhitespace)
                .compactMap { UInt32($0, radix: 16) }
            let detail = line[line.index(after: hashIdx)...].drop(while: \.isWhitespace)
            guard let spaceIdx = detail.firstIndex(where: \.isWhitespace) else { continue }
            let emoji = String(detail[..<spaceIdx])
            let name = String(detail[spaceIdx...].drop(while: \.isWhitespace))
            guard !emoji.isEmpty, !name.isEmpty, isRenderable(emoji, font: appleEmojiFont) else { continue }

            let tones = codepoints.filter { skinToneScalarSet.contains($0) }
            if tones.isEmpty {
                baseGrouped[category, default: []].append(
                    EmojiCatalogEntry(emoji: emoji, name: name, category: category)
                )
                keyToBaseEmoji[baseKey(for: codepoints)] = emoji
            } else {
                let uniqueTones = Set(tones)
                // Only collect uniform single-tone variants (skip mixed-tone couple permutations).
                guard uniqueTones.count == 1,
                      let tone = uniqueTones.first,
                      let slot = skinToneScalars.firstIndex(of: tone),
                      let baseEmoji = keyToBaseEmoji[baseKey(for: codepoints)] else {
                    continue
                }
                if variantsByBase[baseEmoji]?[slot] == nil {
                    variantsByBase[baseEmoji, default: [:]][slot] = emoji
                }
            }
        }

        // Attach sorted skin-tone variants back onto each base entry.
        var grouped: [String: [EmojiCatalogEntry]] = [:]
        for (cat, list) in baseGrouped {
            grouped[cat] = list.map { entry in
                guard let map = variantsByBase[entry.emoji], !map.isEmpty else { return entry }
                let ordered = (0..<skinToneScalars.count).compactMap { map[$0] }
                return EmojiCatalogEntry(
                    emoji: entry.emoji,
                    name: entry.name,
                    category: entry.category,
                    skinToneVariants: ordered
                )
            }
        }
        return grouped
    }
}

@MainActor
private final class EmojiCatalogLoader {
    static let shared = EmojiCatalogLoader()
    private(set) var cached: [String: [EmojiCatalogEntry]] = [:]
    private(set) var namesByEmoji: [String: String] = [:]
    private(set) var variantsByEmoji: [String: [String]] = [:]
    private var inFlight: Task<([String: [EmojiCatalogEntry]], [String: String], [String: [String]]), Never>?

    func load() async -> ([String: [EmojiCatalogEntry]], [String: String], [String: [String]]) {
        if !cached.isEmpty { return (cached, namesByEmoji, variantsByEmoji) }
        if let inFlight { return await inFlight.value }
        let task = Task.detached(priority: .utility) { () -> ([String: [EmojiCatalogEntry]], [String: String], [String: [String]]) in
            guard let url = Bundle.module.url(forResource: "emoji-test", withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) else { return ([:], [:], [:]) }
            let grouped = EmojiCatalog.parseGroupedEntries(from: text)
            var names: [String: String] = [:]
            var variants: [String: [String]] = [:]
            for list in grouped.values {
                for entry in list {
                    names[entry.emoji] = entry.name
                    if !entry.skinToneVariants.isEmpty {
                        variants[entry.emoji] = entry.skinToneVariants
                    }
                    for v in entry.skinToneVariants where names[v] == nil {
                        names[v] = entry.name
                    }
                }
            }
            return (grouped, names, variants)
        }
        inFlight = task
        let loaded = await task.value
        cached = loaded.0
        namesByEmoji = loaded.1
        variantsByEmoji = loaded.2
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
    @State private var variantsByEmoji: [String: [String]] = EmojiCatalogLoader.shared.variantsByEmoji
    @State private var activeSkinToneEmoji: String?
    @State private var activeSkinToneOptions: [String] = []
    @State private var activeSkinToneAnchor: CGRect = .zero
    @State private var hoveredSkinTone: String?
    @State private var gridViewportSize: CGSize = .zero
    @Environment(\.colorScheme) private var colorScheme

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
                CustomScrollView {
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
                .scrollDisabled(activeSkinToneEmoji != nil)
                .frame(maxHeight: maxGridHeight)
                .coordinateSpace(name: "emoji_grid_viewport")
                .onGeometryChange(for: CGSize.self) { geo in
                    geo.size
                } action: { newSize in
                    gridViewportSize = newSize
                }
                .overlay {
                    if activeSkinToneEmoji != nil, !activeSkinToneOptions.isEmpty {
                        skinToneOverlay
                    }
                }
                .onChange(of: selectedCategory) { _, category in
                    activeSkinToneEmoji = nil
                    guard normalizedQuery.isEmpty else { return }
                    withAnimation(.easeInOut(duration: 0.18)) { proxy.scrollTo(category, anchor: .top) }
                }
                .onChange(of: searchText) { _, _ in
                    activeSkinToneEmoji = nil
                }
            }

            categoryBar
        }
        .frame(width: width)
        .onKeyPress(.escape) {
            guard activeSkinToneEmoji != nil else { return .ignored }
            activeSkinToneEmoji = nil
            return .handled
        }
        .task {
            if groupedEntries.isEmpty {
                let loaded = await EmojiCatalogLoader.shared.load()
                groupedEntries = loaded.0
                namesByEmoji = loaded.1
                variantsByEmoji = loaded.2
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
                    .accessibilityLabel("Xóa tìm kiếm")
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
                    let variants = variantsByEmoji[emoji] ?? []
                    EmojiPickerCell(
                        emoji: emoji,
                        helpText: namesByEmoji[emoji] ?? emoji,
                        hasVariants: !variants.isEmpty,
                        onSelect: { select(emoji) },
                        onOpenVariants: { anchor in
                            hoveredSkinTone = nil
                            activeSkinToneAnchor = anchor
                            activeSkinToneOptions = [emoji] + variants
                            activeSkinToneEmoji = emoji
                        }
                    )
                }
            }
        }
    }

    private var skinToneOverlay: some View {
        let cellSize: CGFloat = 38
        let spacing: CGFloat = 2
        let hPad: CGFloat = 6
        let vPad: CGFloat = 5
        let count = CGFloat(activeSkinToneOptions.count)
        let panelWidth = count * cellSize + max(0, count - 1) * spacing + hPad * 2
        let panelHeight = cellSize + vPad * 2
        let margin: CGFloat = 8
        let effectiveWidth = gridViewportSize.width > 0 ? gridViewportSize.width : width
        let effectiveHeight = gridViewportSize.height > 0 ? gridViewportSize.height : maxGridHeight

        let idealCenterX = activeSkinToneAnchor.midX
        let clampedCenterX = min(
            max(margin + panelWidth * 0.5, idealCenterX),
            max(margin + panelWidth * 0.5, effectiveWidth - margin - panelWidth * 0.5)
        )
        let idealCenterY = activeSkinToneAnchor.midY
        let clampedCenterY = min(
            max(margin + panelHeight * 0.5, idealCenterY),
            max(margin + panelHeight * 0.5, effectiveHeight - margin - panelHeight * 0.5)
        )

        let panelBg = colorScheme == .dark
            ? Color(white: 0.16)
            : Color(nsColor: .windowBackgroundColor)

        return ZStack(alignment: .topLeading) {
            Color.black.opacity(colorScheme == .dark ? 0.52 : 0.25)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
                .onTapGesture {
                    activeSkinToneEmoji = nil
                }

            HStack(spacing: spacing) {
                ForEach(activeSkinToneOptions, id: \.self) { variant in
                    let isHovered = hoveredSkinTone == variant
                    Button {
                        select(variant)
                        activeSkinToneEmoji = nil
                    } label: {
                        MetaEmojiView(emoji: variant, size: 28)
                            .frame(width: cellSize, height: cellSize)
                            .background(
                                isHovered
                                    ? Color.primary.opacity(colorScheme == .dark ? 0.18 : 0.11)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(namesByEmoji[variant] ?? variant)
                    .onHover { hovering in
                        if hovering {
                            hoveredSkinTone = variant
                        } else if hoveredSkinTone == variant {
                            hoveredSkinTone = nil
                        }
                    }
                }
            }
            .padding(.horizontal, hPad)
            .padding(.vertical, vPad)
            .background(panelBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12), lineWidth: 0.8)
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.22), radius: 14, y: 4)
            .position(x: clampedCenterX, y: clampedCenterY)
        }
        .transition(.opacity)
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

private struct EmojiPickerCell: View {
    let emoji: String
    let helpText: String
    let hasVariants: Bool
    let onSelect: () -> Void
    let onOpenVariants: (CGRect) -> Void

    @State private var cellFrame: CGRect = .zero

    @ViewBuilder var body: some View {
        let base = Button {
            onSelect()
        } label: {
            MetaEmojiView(emoji: emoji, size: 25)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText)
        .accessibilityLabel(helpText)
        .accessibilityHint(hasVariants ? "Nhấn giữ để chọn tông màu da" : "")

        if hasVariants {
            base
                .onGeometryChange(for: CGRect.self) { geo in
                    geo.frame(in: .named("emoji_grid_viewport"))
                } action: { newFrame in
                    cellFrame = newFrame
                }
                .highPriorityGesture(
                    LongPressGesture(minimumDuration: 0.32)
                        .onEnded { _ in
                            onOpenVariants(cellFrame)
                        }
                )
        } else {
            base
        }
    }
}
