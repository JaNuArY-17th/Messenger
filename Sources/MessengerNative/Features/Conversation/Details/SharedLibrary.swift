import SwiftUI

enum SharedTab: String, CaseIterable {
    case media = "Media"
    case links = "Links"
    case file = "File"
    var solarIcon: SolarIconName {
        switch self {
        case .media: .gallery
        case .links: .link
        case .file: .fileSend
        }
    }
}

struct SharedItem: Identifiable {
    let id: String
    let date: Date
    let attachment: MessageAttachment
    private static let detector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func items(_ message: Message) -> [Self] {
        let date = Date(timeIntervalSince1970: Double(message.timestampMs ?? 0) / 1000)
        var seen = Set<String>()
        var result = [Self]()
        func add(_ a: MessageAttachment) {
            guard ["image", "video", "file", "link"].contains(a.kind) else { return }
            if a.kind == "link" {
                guard let url = URL(string: a.url),
                    ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil
                else { return }
            }
            let key = a.kind + ":" + (a.kind == "link" ? a.url : a.id)
            guard seen.insert(key).inserted else { return }
            result.append(Self(id: message.id + ":" + key, date: date, attachment: a))
        }
        message.attachments.forEach(add)
        let body = message.text
        for match in detector?.matches(in: body, range: NSRange(body.startIndex..., in: body)) ?? [] {
            if let url = match.url {
                add(MessageAttachment(id: url.absoluteString, kind: "link", url: url.absoluteString))
            }
        }
        return result
    }

    func matches(_ tab: SharedTab, filter: String?) -> Bool {
        switch tab {
        case .media:
            ["image", "video"].contains(attachment.kind) && (filter == nil || filter == attachment.kind)
        case .links: attachment.kind == "link"
        case .file: attachment.kind == "file"
        }
    }
}

struct SharedLibrary: View {
    let store: WorkspaceStore
    @State var tab: SharedTab
    let back: () -> Void
    @State private var filter: String?
    @State var history = SharedHistory()
    @State private var positions: [SharedTab: String] = [:]
    @State private var retry = 0
    private var accent: Color { store.accentTheme.color }
    private func t(_ vi: String, _ en: String) -> String { store.l10n.text(vi, en) }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Button(action: back) { Image(systemName: "arrow.left").frame(width: 30, height: 34) }
                    .accessibilityLabel(t("Quay lại", "Back"))
                Text(store.l10n.mediaSection).font(.googleSans(size: 15, weight: .semibold))
                Spacer()
            }
            HStack(spacing: 0) {
                ForEach(SharedTab.allCases, id: \.self) { option in
                    Button {
                        tab = option
                    } label: {
                        Text(option.rawValue).frame(maxWidth: .infinity).frame(height: 38)
                            .foregroundStyle(tab == option ? accent : Color.secondary)
                            .overlay(alignment: .bottom) {
                                if tab == option { Capsule().fill(accent).frame(height: 3) }
                            }
                    }
                }
            }
            if tab == .media {
                HStack {
                    ForEach(["image", "video"], id: \.self) { kind in
                        Button {
                            filter = filter == kind ? nil : kind
                            positions[.media] = nil
                        } label: {
                            Text(kind == "image" ? t("Ảnh", "Photos") : "Video")
                                .padding(.horizontal, 12).frame(height: 31)
                                .background(
                                    filter == kind ? accent.opacity(0.28) : Color.primary.opacity(0.12),
                                    in: Capsule()
                                )
                        }
                    }
                    Spacer()
                }
            }
            results
                .id(tab)
        }
        .font(.googleSans(size: 13, weight: .medium))
        .buttonStyle(.plain)
        .padding(14)
        .onExitCommand(perform: back)
    }

    private var results: some View {
        let current = tab
        let calendar = Calendar.current
        let visible = history.items.filter { $0.matches(current, filter: filter) }
        let groups = Dictionary(grouping: visible) {
            calendar.dateInterval(of: .month, for: $0.date)?.start ?? $0.date
        }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(groups.keys.sorted(by: >), id: \.self) { month in
                    Text(month, format: .dateTime.month(.wide).year()).font(.headline).padding(.vertical, 4)
                    let rows = groups[month] ?? []
                    if current == .media {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4
                        ) {
                            ForEach(rows) { item in tile(item.attachment) }
                        }.scrollTargetLayout()
                    } else {
                        ForEach(rows) { item in entry(item.attachment) }
                    }
                }
                if history.restore {
                    Button(store.l10n.restoreEncrypted) { store.openRestoreMessagesSheet() }
                } else if history.failed || history.paused {
                    Button(
                        history.failed
                            ? t("Tải lỗi · Thử lại", "Load failed · Retry") : t("Tiếp tục tìm", "Keep looking")
                    ) {
                        history.failed = false
                        history.paused = false
                        retry += 1
                    }.foregroundStyle(accent).padding(8)
                } else if history.cursor != nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
                        .task(id: "\(tab)-\(filter ?? "")-\(retry)-\(visible.count)") { await load() }
                } else if groups.isEmpty {
                    Text(store.l10n.noSharedMedia).foregroundStyle(.secondary)
                }
            }.scrollTargetLayout()
        }.scrollPosition(id: Binding(get: { positions[current] }, set: { positions[current] = $0 }))
    }

    @ViewBuilder private func tile(_ a: MessageAttachment) -> some View {
        let preview = a.kind == "image" ? a.url : a.previewURL ?? ""
        Color.primary.opacity(0.08).aspectRatio(1, contentMode: .fit).overlay {
            GeometryReader { geo in
                Button {
                    open(a)
                } label: {
                    ZStack {
                        Color.clear
                        if !preview.isEmpty {
                            CachedPhotoView(
                                urlString: preview, maxWidth: geo.size.width, cornerRadius: 0,
                                fixedFrame: geo.size,
                                cropToFill: true
                            ) { open(a) }
                            .allowsHitTesting(false)
                        }
                        if a.kind == "video" {
                            Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white).shadow(
                                radius: 2)
                        }
                        if a.url.isEmpty { Image(systemName: "exclamationmark.triangle") }
                    }.contentShape(Rectangle())
                }.disabled(a.url.isEmpty)
            }
        }.clipped()
    }

    private func entry(_ a: MessageAttachment) -> some View {
        Button {
            open(a)
        } label: {
            HStack {
                SolarIcon(name: tab.solarIcon, size: 16).foregroundStyle(accent)
                VStack(alignment: .leading) {
                    Text(
                        a.title.flatMap { $0.isEmpty ? nil : $0 }
                            ?? (a.kind == "link" ? a.url : store.l10n.attachmentLabel)
                    ).lineLimit(2)
                    if a.url.isEmpty {
                        Text(t("Không khả dụng", "Unavailable")).foregroundStyle(.secondary)
                    } else if let bytes = a.fileSize {
                        Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                    } else if a.kind == "link", let host = URL(string: a.url)?.host {
                        Text(host).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.disabled(a.url.isEmpty)
    }

    private func open(_ a: MessageAttachment) {
        if a.kind == "link", let url = URL(string: a.url) {
            NSWorkspace.shared.open(url)
        } else if a.kind == "image" {
            store.previewImageURL = a.url
        } else {
            store.openAttachment(a)
        }
    }

    private func load() async {
        guard let thread = store.selectedThreadID else { return }
        let conversation = store.selectedConversationID
        await history.load(tab: tab, filter: filter) { before in
            let page = try await store.session.sharedPage(thread: thread, before: before)
            guard conversation == store.selectedConversationID else { throw CancellationError() }
            return page
        }
    }
}

@MainActor @Observable final class SharedHistory {
    private(set) var items: [SharedItem] = []
    private(set) var cursor: SharedCursor? = SharedCursor()
    private(set) var restore = false
    var paused = false
    var failed = false
    private var visited = Set<SharedCursor>()
    private var seen = Set<String>()
    private var request: UUID?

    // A page of plain text is not the end of an attachment search.
    func load(tab: SharedTab, filter: String?, fetch: (SharedCursor) async throws -> SharedPage) async {
        let token = UUID()
        request = token
        do {
            for _ in 0..<5 {
                guard let before = cursor, !Task.isCancelled else { return }
                let page = try await fetch(before)
                guard !Task.isCancelled, request == token else { return }
                let batch = page.messages.reversed().flatMap(SharedItem.items).filter {
                    seen.insert($0.id).inserted
                }
                items.append(contentsOf: batch)
                restore = page.restore
                if let next = page.next {
                    if page.messages.isEmpty && next.token == nil {
                        paused = true
                        return
                    }
                    guard next != before, !visited.contains(next),
                        next.token == nil || next.token != before.token
                    else {
                        failed = true
                        return
                    }
                    visited.insert(before)
                }
                cursor = page.next
                if cursor == nil || batch.contains(where: { $0.matches(tab, filter: filter) }) { return }
            }
            paused = true
        } catch is CancellationError {
        } catch { if !Task.isCancelled && request == token { failed = true } }
    }
}
