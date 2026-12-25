import SwiftUI

enum ZaloSlashCommandItem: Identifiable, Sendable {
    case local(ZaloLocalQuickReply)
    case remote(ZaloQuickMessage)

    var id: String {
        switch self {
        case let .local(item):
            return "local-\(item.id)"
        case let .remote(item):
            return "remote-\(item.id)"
        }
    }

    var formattedCommand: String {
        switch self {
        case let .local(item):
            return Self.displayCommand(item.shortcut)
        case let .remote(item):
            return Self.displayCommand(item.keyword, fallback: item.message.title)
        }
    }

    var previewText: String {
        switch self {
        case let .local(item):
            return item.text
        case let .remote(item):
            return item.message.title
        }
    }

    var iconName: SolarIconName {
        switch self {
        case .local:
            return .reply
        case let .remote(item):
            return item.type == 1 ? .gallery : .send
        }
    }

    static func displayCommand(_ raw: String, fallback: String = "") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = trimmed.isEmpty ? fallback.trimmingCharacters(in: .whitespacesAndNewlines) : trimmed
        let withoutSlashes = source.drop(while: { $0 == "/" })
        guard !withoutSlashes.isEmpty else { return "/" }
        return "/" + withoutSlashes
    }
}

struct ZaloSlashCommandPickerView: View {
    let items: [ZaloSlashCommandItem]
    @Binding var selectedIndex: Int
    let accent: Color
    var emptyMessage: String = "Chưa có lệnh nào"
    let onSelect: (ZaloSlashCommandItem) -> Void
    let onAdd: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isAddHovered = false

    static let rowHeight: CGFloat = 46
    static let rowSpacing: CGFloat = 2
    static let listPadding: CGFloat = 6
    static let emptyHeight: CGFloat = 64
    static let footerHeight: CGFloat = 42
    static let panelWidth: CGFloat = 320

    static func panelHeight(for count: Int) -> CGFloat {
        let bodyHeight: CGFloat
        if count == 0 {
            bodyHeight = emptyHeight
        } else {
            let visibleCount = min(count, 5)
            bodyHeight = CGFloat(visibleCount) * rowHeight
                + CGFloat(max(0, visibleCount - 1)) * rowSpacing
                + listPadding * 2
        }
        return bodyHeight + 1 + footerHeight
    }

    private var panelHeight: CGFloat {
        Self.panelHeight(for: items.count)
    }

    private var activeIndex: Int {
        items.indices.contains(selectedIndex) ? selectedIndex : 0
    }

    var body: some View {
        VStack(spacing: 0) {
            if items.isEmpty {
                emptyState
            } else {
                commandList
            }
            Divider()
                .opacity(colorScheme == .dark ? 0.45 : 0.65)
            addButton
        }
        .frame(width: Self.panelWidth, height: panelHeight)
        .liquidGlassSurface(cornerRadius: 12, shadowRadius: 14, shadowY: 6)
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            Text(emptyMessage)
                .font(.googleSans(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.emptyHeight)
    }

    private var commandList: some View {
        ScrollViewReader { proxy in
            CustomScrollView(showsIndicators: items.count > 5) {
                LazyVStack(spacing: Self.rowSpacing) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        rowContainer(index: index, item: item)
                    }
                }
                .padding(.leading, Self.listPadding)
                .padding(.trailing, items.count > 5 ? 16 : Self.listPadding)
            }
            .onChange(of: selectedIndex) { _, newIndex in
                guard items.indices.contains(newIndex) else { return }
                let anchor: UnitPoint? = newIndex == 0 ? .top : (newIndex == items.count - 1 ? .bottom : nil)
                withAnimation(.easeOut(duration: 0.1)) {
                    proxy.scrollTo(items[newIndex].id, anchor: anchor)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder
    private func rowContainer(index: Int, item: ZaloSlashCommandItem) -> some View {
        row(item, isSelected: index == activeIndex)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .onTapGesture {
                onSelect(item)
            }
            .onHover { hovering in
                if hovering {
                    selectedIndex = index
                }
            }
            .padding(.top, index == 0 ? Self.listPadding : 0)
            .padding(.bottom, index == items.count - 1 ? Self.listPadding : 0)
            .id(item.id)
    }

    @ViewBuilder
    private func row(_ item: ZaloSlashCommandItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                SolarIcon(name: item.iconName, size: 14)
                    .foregroundStyle(accent)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.formattedCommand)
                    .font(.googleSans(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !item.previewText.isEmpty {
                    Text(item.previewText)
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

    private var addButton: some View {
        Button(action: onAdd) {
            HStack(spacing: 8) {
                SolarIcon(name: .addCircle, size: 16)
                    .foregroundStyle(accent)
                Text("Thêm lệnh mới")
                    .font(.googleSans(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if isAddHovered {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: Self.footerHeight)
        .onHover { isAddHovered = $0 }
    }
}
