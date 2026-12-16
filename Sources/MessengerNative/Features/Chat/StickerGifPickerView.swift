import SwiftUI

// Messenger-web style sticker and GIF picker panels. Both list real account
// data served by the local backend (stickers and GIFs already present in the
// synced conversation history); there is no invented catalog API.

private let pickerColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
private let pickerThumbnailSize: CGFloat = 72

struct StickerPickerView: View {
    @Bindable var store: MessengerStore
    let onSelect: (BackendStickerItem) -> Void
    var onClose: () -> Void = {}

    var body: some View {
        PickerPanelScaffold(
            title: store.l10n.stickersPickerTitle,
            isLoading: store.isLoadingStickers,
            errorMessage: store.stickerCatalogErrorMessage,
            isEmpty: !store.isLoadingStickers && store.stickerCatalog.isEmpty,
            emptyMessage: store.l10n.noStickersYet,
            onRetry: { store.loadStickerCatalog(force: true) },
            retryLabel: store.l10n.retry,
            isSending: store.isSendingPickerMedia,
            onClose: onClose
        ) {
            LazyVGrid(columns: pickerColumns, spacing: 8) {
                ForEach(store.stickerCatalog) { item in
                    CachedPhotoView(
                        urlString: "messengernative-media://media/\(item.attachmentID)",
                        maxWidth: pickerThumbnailSize,
                        ratio: item.aspectRatio.map { CGFloat($0) },
                        cornerRadius: 12
                    ) {
                        onSelect(item)
                    }
                    .accessibilityLabel(store.l10n.sendSticker)
                }
            }
        }
    }
}

struct GifPickerView: View {
    @Bindable var store: MessengerStore
    let onSelect: (BackendGifItem) -> Void
    var onClose: () -> Void = {}

    var body: some View {
        PickerPanelScaffold(
            title: store.l10n.gifsPickerTitle,
            isLoading: store.isLoadingGifs,
            errorMessage: store.gifCatalogErrorMessage,
            isEmpty: !store.isLoadingGifs && store.gifCatalog.isEmpty,
            emptyMessage: store.l10n.noGifsYet,
            onRetry: { store.loadGifCatalog(force: true) },
            retryLabel: store.l10n.retry,
            isSending: store.isSendingPickerMedia,
            onClose: onClose
        ) {
            LazyVGrid(columns: pickerColumns, spacing: 8) {
                ForEach(store.gifCatalog) { item in
                    CachedPhotoView(
                        urlString: "messengernative-media://media/\(item.attachmentID)",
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
                Button(action: onClose) {
                    SolarIcon(name: .closeCircle, size: 15)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close")
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            Group {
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
                    ScrollView {
                        content
                            .padding(.horizontal, 14)
                            .padding(.bottom, 14)
                    }
                    .frame(maxHeight: 320)
                }
            }
        }
        .frame(width: 332)
    }
}
