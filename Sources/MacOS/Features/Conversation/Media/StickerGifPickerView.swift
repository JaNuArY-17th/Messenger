import AppKit
import SwiftUI

// Sticker packs come from the Messenger tray. Recent GIFs come from synced history.

private let pickerColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
private let pickerThumbnailSize: CGFloat = 72
private let pickerContentHeight: CGFloat = 280

struct StickerPickerView: View {
    @Bindable var store: WorkspaceStore
    let onSelect: (StickerItem) -> Void
    var onSelectPack: (PackSticker) -> Void = { _ in }
    var onClose: () -> Void = {}

    @State private var query = ""
    @State private var packs: [StickerPack] = []
    @State private var selectedPack: String?
    @State private var stickers: [PackSticker] = []
    @State private var loading = false
    @State private var error: String?
    @State private var partial = false
    @State private var reload = 0
    @State private var customStickers: [CustomSticker] = []
    @State private var showingAllCustomStickers = false

    private var search: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var filteredCustomStickers: [CustomSticker] {
        guard !search.isEmpty else { return customStickers }
        return customStickers.filter { sticker in
            sticker.name.localizedCaseInsensitiveContains(search) ||
                sticker.tags.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }
    private var matchingPacks: [StickerPack] {
        guard !search.isEmpty, selectedPack == nil, !showingAllCustomStickers else { return [] }
        return packs.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }
    private var requestKey: String { "\(showingAllCustomStickers)|\(selectedPack ?? "")|\(search)|\(reload)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if showingAllCustomStickers {
                    Button {
                        query = ""
                        showingAllCustomStickers = false
                    } label: {
                        Label("Nhãn dán của tôi", systemImage: "chevron.left")
                            .font(.googleSans(size: 15, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                } else if selectedPack != nil && search.isEmpty {
                    Button {
                        selectedPack = nil
                    } label: {
                        Label(store.l10n.stickerPacksTitle, systemImage: "chevron.left")
                            .font(.googleSans(size: 15, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(store.l10n.stickersPickerTitle)
                        .font(.googleSans(size: 15, weight: .semibold))
                }
                Spacer()
                CloseCircleButton(size: 24, iconSize: 10, action: onClose)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            PickerSearchField(text: $query, placeholder: store.l10n.stickerSearchPlaceholder)
                .padding(.horizontal, 14)
            VStack(alignment: .leading, spacing: 8) {
                if showingAllCustomStickers {
                    allCustomStickersPage
                } else if loading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error, !search.isEmpty || selectedPack != nil || store.stickerCatalog.isEmpty {
                    Text(error).font(.googleSans(size: 12)).foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                    Button(store.l10n.retry) { reload += 1 }.buttonStyle(.plain)
                        .padding(.horizontal, 14)
                } else if !matchingPacks.isEmpty {
                    CustomScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            Text(store.l10n.stickerPacksTitle)
                                .font(.googleSans(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            ForEach(matchingPacks) { pack in
                                Button {
                                    query = ""
                                    selectedPack = pack.id
                                } label: {
                                    StickerPackRow(store: store, pack: pack)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                    }
                } else if search.count == 1 {
                    Text(store.l10n.stickerSearchHint).font(.googleSans(size: 12)).foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                } else if !search.isEmpty || selectedPack != nil {
                    if partial {
                        Text(store.l10n.stickerSearchPartial).font(.googleSans(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                    }
                    if stickers.isEmpty {
                        Text(store.l10n.noStickersYet).font(.googleSans(size: 12)).foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                    } else {
                        CustomScrollView {
                            LazyVGrid(columns: pickerColumns, spacing: 8) {
                                ForEach(stickers) { item in
                                    AnimatedStickerView(
                                        urlString: item.url,
                                        maxWidth: pickerThumbnailSize,
                                        ratio: item.aspectRatio.map { CGFloat($0) },
                                        cornerRadius: 12,
                                        playOnlyOnHover: true,
                                        pauseDuration: 2.0,
                                        spriteURL: item.spriteURL,
                                        totalFrames: item.totalFrames,
                                        frameDurationMs: item.frameDurationMs
                                    ) {
                                        onSelectPack(item)
                                    }
                                    .accessibilityLabel(item.label.isEmpty ? store.l10n.sendSticker : item.label)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.bottom, 14)
                        }
                    }
                } else {
                    CustomScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            customStickerSection
                            if !packs.isEmpty {
                                Text(store.l10n.stickerPacksTitle)
                                    .font(.googleSans(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                                ForEach(packs) { pack in
                                    Button {
                                        selectedPack = pack.id
                                    } label: {
                                        StickerPackRow(store: store, pack: pack)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            Text(store.l10n.recentStickersTitle)
                                .font(.googleSans(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                            LazyVGrid(columns: pickerColumns, spacing: 8) {
                                ForEach(store.stickerCatalog) { item in
                                    AnimatedStickerView(
                                        urlString: item.url ?? store.mediaURL(attachmentID: item.attachmentID) ?? "",
                                        maxWidth: pickerThumbnailSize,
                                        ratio: item.aspectRatio.map { CGFloat($0) },
                                        cornerRadius: 12,
                                        playOnlyOnHover: true,
                                        pauseDuration: 2.0,
                                        spriteURL: item.spriteURL,
                                        totalFrames: item.totalFrames,
                                        frameDurationMs: item.frameDurationMs
                                    ) {
                                        onSelect(item)
                                    }
                                    .accessibilityLabel(store.l10n.sendSticker)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 14)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: pickerContentHeight, alignment: loading ? .center : .top)
        }
        .frame(width: 332)
        .onAppear {
            customStickers = store.customStickers()
        }
        .onChange(of: CustomStickerStudioPresenter.shared.libraryRevision) { _, _ in
            customStickers = store.customStickers()
        }
        .task(id: requestKey) {
            if showingAllCustomStickers {
                loading = false
                error = nil
                partial = false
                return
            }
            loading = true
            error = nil
            partial = false
            do {
                if search.isEmpty, let selectedPack {
                    let result = try await store.fetchStickerPack(selectedPack)
                    try Task.checkCancellation()
                    stickers = result
                } else if search.isEmpty {
                    let result = try await store.fetchStickerPacks()
                    try Task.checkCancellation()
                    packs = result
                } else {
                    if selectedPack == nil && packs.isEmpty {
                        do {
                            packs = try await store.fetchStickerPacks()
                            try Task.checkCancellation()
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            if search.count < 2 { throw error }
                        }
                    }
                    if selectedPack == nil && packs.contains(where: { $0.name.localizedCaseInsensitiveContains(search) }) {
                        stickers = []
                    } else if search.count >= 2 {
                        try await Task.sleep(for: .milliseconds(500))
                        let result = try await store.searchPackStickers(search)
                        try Task.checkCancellation()
                        stickers = result.items
                        partial = result.partial
                    } else {
                        stickers = []
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { loading = false }
        }
    }

    private var customStickerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Nhãn dán của tôi")
                    .font(.googleSans(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    query = ""
                    showingAllCustomStickers = true
                } label: {
                    HStack(spacing: 3) {
                        Text("Xem thêm")
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.googleSans(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            LazyVGrid(columns: pickerColumns, spacing: 8) {
                createCustomStickerTile

                ForEach(Array(customStickers.prefix(3))) { item in
                    CustomStickerTile(
                        sticker: item,
                        onSend: {
                            store.sendCustomSticker(item)
                            onClose()
                        },
                        onEdit: {
                            openStudio(editing: item)
                        },
                        onDelete: {
                            store.deleteCustomSticker(item)
                            customStickers = store.customStickers()
                            CustomStickerStudioPresenter.shared.notifyLibraryChanged()
                        }
                    )
                }
            }
        }
    }

    private var allCustomStickersPage: some View {
        CustomScrollView {
            LazyVGrid(columns: pickerColumns, spacing: 8) {
                createCustomStickerTile

                ForEach(filteredCustomStickers) { item in
                    CustomStickerTile(
                        sticker: item,
                        onSend: {
                            store.sendCustomSticker(item)
                            onClose()
                        },
                        onEdit: {
                            openStudio(editing: item)
                        },
                        onDelete: {
                            store.deleteCustomSticker(item)
                            customStickers = store.customStickers()
                            CustomStickerStudioPresenter.shared.notifyLibraryChanged()
                        }
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
    }

    private var createCustomStickerTile: some View {
        Button {
            openStudio(editing: nil)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                Text("Tạo")
                    .font(.googleSans(size: 10, weight: .medium))
            }
            .frame(width: pickerThumbnailSize, height: pickerThumbnailSize)
            .liquidGlassInputContainer(cornerRadius: 12, isFocused: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tạo sticker")
    }

    private func openStudio(editing: CustomSticker?) {
        onClose()
        Task { @MainActor in
            CustomStickerStudioPresenter.shared.present(editing: editing)
        }
    }
}

private struct CustomStickerTile: View {
    let sticker: CustomSticker
    let onSend: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    var body: some View {
        Button(action: onSend) {
            Group {
                if let img = NSImage(contentsOf: CustomStickerStore.shared.thumbURL(for: sticker)) {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                } else {
                    SolarIcon(name: .sticker, size: 22).foregroundStyle(.secondary)
                }
            }
            .frame(width: pickerThumbnailSize, height: pickerThumbnailSize)
            .liquidGlassInputContainer(cornerRadius: 12, isFocused: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(sticker.name)
        .contextMenu {
            Button("Gửi sticker", action: onSend)
            Button("Sửa kiểu dáng…", action: onEdit)
            Divider()
            Button("Xóa", role: .destructive, action: onDelete)
        }
    }
}

private struct StickerPackRow: View {
    let store: WorkspaceStore
    let pack: StickerPack
    @State private var preview: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let preview {
                    Image(nsImage: preview).resizable().scaledToFit()
                } else {
                    SolarIcon(name: .sticker, size: 18).foregroundStyle(.secondary)
                }
            }
            .frame(width: 32, height: 32)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            Text(pack.name).lineLimit(1)
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .font(.googleSans(size: 13))
        .padding(6)
        .contentShape(Rectangle())
        .task(id: pack.id) {
            let url: String?
            if let iconURL = pack.iconURL, !iconURL.isEmpty {
                url = iconURL
            } else {
                url = (try? await store.fetchStickerPack(pack.id))?.first?.url
            }
            guard let url else { return }
            let image = await NativeMediaCache.shared.loadImage(from: url, maxPixelSize: 64)
            if !Task.isCancelled { preview = image }
        }
    }
}

struct PickerSearchField: View {
    @Binding var text: String
    let placeholder: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            SolarIcon(name: .magnifier, size: 15).foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.googleSans(size: 13))
                .focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: {
                    SolarIcon(name: .closeCircle, size: 14).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .liquidGlassSingleLineInput(cornerRadius: 18, isFocused: focused)
    }
}

struct GifPickerView: View {
    @Bindable var store: WorkspaceStore
    let onSelect: (RecentGIF) -> Void
    var onSelectGiphy: (RemoteGIF) -> Void = { _ in }
    var onClose: () -> Void = {}
    @State private var query = ""
    @State private var giphyEnabled = false
    @State private var useGiphy = false
    @State private var results: [RemoteGIF] = []
    @State private var loading = false
    @State private var error: String?
    @State private var retry = 0

    private var filteredGifs: [RecentGIF] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return store.gifCatalog }
        return store.gifCatalog.filter { ($0.filename ?? "").localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        Group {
        if useGiphy {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(store.l10n.gifsPickerTitle).font(.googleSans(size: 15, weight: .semibold))
                    Spacer()
                    CloseCircleButton(size: 24, iconSize: 10, action: onClose)
                }
                sourcePicker
                PickerSearchField(text: $query, placeholder: store.l10n.gifSearchTitle)
                VStack {
                    if loading {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    } else if let error {
                        Text(error).font(.googleSans(size: 12)).foregroundStyle(.secondary)
                        Button(store.l10n.retry) { retry += 1 }.buttonStyle(.plain)
                    } else if query.trimmingCharacters(in: .whitespacesAndNewlines).count < 2 {
                        Text(store.l10n.stickerSearchHint).font(.googleSans(size: 12)).foregroundStyle(.secondary)
                    } else if results.isEmpty {
                        Text(store.l10n.noGifsYet).font(.googleSans(size: 12)).foregroundStyle(.secondary)
                    } else {
                        CustomScrollView {
                            LazyVGrid(columns: pickerColumns, spacing: 8) {
                                ForEach(results) { item in
                                    CachedPhotoView(urlString: store.gifPreviewURL(item) ?? "", maxWidth: pickerThumbnailSize,
                                                    ratio: item.aspectRatio.map { CGFloat($0) }, cornerRadius: 12) {
                                        onSelectGiphy(item)
                                    }
                                    .accessibilityLabel(item.title.isEmpty ? store.l10n.sendGif : item.title)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: pickerContentHeight)
                Link("Powered by GIPHY", destination: URL(string: "https://giphy.com")!)
                    .font(.googleSans(size: 11, weight: .semibold))
            }
            .padding(14)
            .frame(width: 332)
            .task(id: "\(query)|\(retry)") {
                let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
                results = []
                error = nil
                guard term.count >= 2 else { loading = false; return }
                loading = true
                do {
                    try await Task.sleep(for: .milliseconds(500))
                    let items = try await store.searchGiphy(String(term.prefix(50)))
                    try Task.checkCancellation()
                    results = items
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
                if !Task.isCancelled { loading = false }
            }
        } else {
        PickerPanelScaffold(
            title: store.l10n.gifsPickerTitle,
            isLoading: store.isLoadingGifs,
            errorMessage: store.gifCatalogErrorMessage,
            isEmpty: !store.isLoadingGifs && filteredGifs.isEmpty,
            emptyMessage: store.l10n.noGifsYet,
            onRetry: { store.loadGifCatalog(force: true) },
            retryLabel: store.l10n.retry,
            isSending: store.isSendingPickerMedia,
            onClose: onClose,
            searchText: $query,
            searchPlaceholder: store.l10n.gifSearchPlaceholder,
            giphySelection: giphyEnabled ? $useGiphy : nil,
            recentTitle: store.l10n.recentGifsTitle
        ) {
            LazyVGrid(columns: pickerColumns, spacing: 8) {
                ForEach(filteredGifs) { item in
                    CachedPhotoView(
                        urlString: store.mediaURL(attachmentID: item.attachmentID) ?? "",
                        maxWidth: pickerThumbnailSize,
                        ratio: item.aspectRatio.map { CGFloat($0) },
                        cornerRadius: 12
                    ) {
                        onSelect(item)
                    }
                    .accessibilityLabel(store.l10n.sendGif)
                }
            }
        }
        }
        }
        .task { giphyEnabled = await store.isGiphyEnabled() }
        .onChange(of: useGiphy) { _, _ in query = "" }
    }

    private var sourcePicker: some View {
        Picker("", selection: $useGiphy) {
            Text(store.l10n.recentGifsTitle).tag(false)
            Text("GIPHY").tag(true)
        }
        .pickerStyle(.segmented)
    }
}

private struct PickerPanelScaffold<Content: View>: View {
    let title: String
    let isLoading: Bool
    let errorMessage: String?
    let isEmpty: Bool
    let emptyMessage: String
    let onRetry: () -> Void
    let retryLabel: String
    let isSending: Bool
    let onClose: () -> Void
    var searchText: Binding<String>? = nil
    var searchPlaceholder: String = ""
    var giphySelection: Binding<Bool>? = nil
    var recentTitle: String = ""
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title)
                    .font(.googleSans(size: 13, weight: .semibold))
                Spacer()
                if isSending {
                    ProgressView()
                        .controlSize(.small)
                        .padding(.trailing, 6)
                }
                CloseCircleButton(
                    size: 24,
                    iconSize: 10,
                    accessibilityLabelText: L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system).common.close,
                    action: onClose
                )
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            if let giphySelection {
                Picker("", selection: giphySelection) {
                    Text(recentTitle).tag(false)
                    Text("GIPHY").tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
            if let searchText {
                PickerSearchField(text: searchText, placeholder: searchPlaceholder)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }

            VStack {
                if let errorMessage {
                    VStack(spacing: 10) {
                        Text(errorMessage)
                            .font(.googleSans(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button(retryLabel, action: onRetry)
                            .font(.googleSans(size: 12, weight: .semibold))
                            .buttonStyle(.plain)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else if isLoading {
                    LazyVGrid(columns: pickerColumns, spacing: 8) {
                        ForEach(0..<12, id: \.self) { _ in
                            SkeletonBone(width: pickerThumbnailSize, height: pickerThumbnailSize, cornerRadius: 12)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                } else if isEmpty {
                    Text(emptyMessage)
                        .font(.googleSans(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    CustomScrollView {
                        content
                            .padding(.horizontal, 14)
                            .padding(.bottom, 14)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: pickerContentHeight)
        }
        .frame(width: 332)
    }
}
