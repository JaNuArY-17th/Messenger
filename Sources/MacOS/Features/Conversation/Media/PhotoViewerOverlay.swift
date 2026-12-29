import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

private struct MediaPreviewItem: Identifiable, Hashable {
    var id: String { url }
    let url: String
    let isVideo: Bool
    let previewURL: String?
    let title: String?
    let mimeType: String?
    let attachmentID: String?
    let durationMs: Int?
}

struct PhotoViewerOverlay: View {
    @Bindable var store: WorkspaceStore
    @Environment(\.conversationInteractionEnabled) private var interactionEnabled
    @FocusState private var isFocused: Bool
    @State private var image: NSImage?
    @State private var isLoading = false
    @State private var saveError: String?

    @State private var zoomScale: CGFloat = PhotoViewerZoomMath.minScale
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize?
    @State private var isDraggingImage = false
    @State private var isHoveringImage = false
    @State private var didSetGrabCursor = false

    @State private var videoPlayer: AVPlayer?
    @State private var videoLocalFile: URL?
    @State private var videoIsImportedFile = false
    @State private var videoRequested = false
    @State private var videoError: String?

    private var mediaItems: [MediaPreviewItem] {
        var seen = Set<String>()
        var items = store.activeMessages
            .flatMap { $0.attachments }
            .filter { ($0.kind == "image" || $0.kind == "video") && !$0.url.isEmpty }
            .compactMap { att -> MediaPreviewItem? in
                guard seen.insert(att.url).inserted else { return nil }
                return MediaPreviewItem(
                    url: att.url,
                    isVideo: att.kind == "video",
                    previewURL: att.previewURL,
                    title: att.title,
                    mimeType: att.mimeType,
                    attachmentID: att.id,
                    durationMs: att.durationMs
                )
            }

        if let previewURL = store.previewImageURL, !seen.contains(previewURL) {
            items.insert(
                MediaPreviewItem(
                    url: previewURL,
                    isVideo: false,
                    previewURL: nil,
                    title: nil,
                    mimeType: nil,
                    attachmentID: nil,
                    durationMs: nil
                ),
                at: 0
            )
        }
        return items
    }

    private var selectedURL: String? {
        store.previewImageURL ?? mediaItems.first?.url
    }

    private var selectedItem: MediaPreviewItem? {
        guard let selectedURL else { return nil }
        return mediaItems.first { $0.url == selectedURL }
    }

    private var selectedIndex: Int {
        guard let selectedURL,
              let index = mediaItems.firstIndex(where: { $0.url == selectedURL }) else { return 0 }
        return index
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        let l10n = L10n(language: AppLanguage(rawValue: UserDefaults.standard.string(forKey: SettingsService.PrefKey.appLanguage) ?? "") ?? .system)
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(0.88)

                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .blur(radius: 42)
                        .opacity(0.38)
                        .clipped()
                }

                Color.black.opacity(0.48)

                if let item = selectedItem, item.isVideo {
                    videoStage(item: item, geometry: geometry, l10n: l10n)
                } else if let image {
                    let bottomPad: CGFloat = mediaItems.count > 1 ? 116 : 28
                    let availableImageSize = CGSize(
                        width: max(1, geometry.size.width - 164),
                        height: max(1, geometry.size.height - 82 - bottomPad)
                    )
                    let fittedImageSize = PhotoViewerZoomMath.fittedSize(
                        imageSize: image.size,
                        availableSize: availableImageSize
                    )
                    let stageCenter = CGPoint(
                        x: geometry.size.width / 2,
                        y: 82 + availableImageSize.height / 2
                    )
                    let thumbnailReserve: CGFloat = mediaItems.count > 1 ? 94 : 0

                    ZStack {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(width: fittedImageSize.width, height: fittedImageSize.height)
                            .scaleEffect(zoomScale)
                            .offset(panOffset)
                            .accessibilityLabel(l10n.chat.mediaPhoto)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 82)
                    .padding(.top, 82)
                    .padding(.bottom, bottomPad)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                guard interactionEnabled, zoomScale > PhotoViewerZoomMath.minScale + 0.001 else { return }
                                if dragStartOffset == nil {
                                    dragStartOffset = panOffset
                                    isDraggingImage = true
                                    updateCursor()
                                }
                                let base = dragStartOffset ?? panOffset
                                let next = CGSize(
                                    width: base.width + value.translation.width,
                                    height: base.height + value.translation.height
                                )
                                panOffset = PhotoViewerZoomMath.clampedOffset(
                                    next,
                                    scale: zoomScale,
                                    fittedSize: fittedImageSize,
                                    viewportSize: availableImageSize
                                )
                            }
                            .onEnded { _ in
                                dragStartOffset = nil
                                isDraggingImage = false
                                updateCursor()
                            }
                    )
                    .onTapGesture(count: 2) { location in
                        guard interactionEnabled else { return }
                        let anchorFromCenter = CGPoint(
                            x: location.x - stageCenter.x,
                            y: location.y - stageCenter.y
                        )
                        let target = zoomScale > PhotoViewerZoomMath.minScale + 0.01
                            ? PhotoViewerZoomMath.minScale
                            : PhotoViewerZoomMath.doubleTapScale
                        applyZoom(
                            targetScale: target,
                            anchorFromCenter: anchorFromCenter,
                            fittedSize: fittedImageSize,
                            viewportSize: availableImageSize,
                            animated: true
                        )
                    }
                    .onHover { hovering in
                        isHoveringImage = hovering
                        updateCursor()
                    }
                    .overlay {
                        PhotoViewerScrollMagnifyMonitor(
                            isEnabled: interactionEnabled,
                            isZoomed: { zoomScale > PhotoViewerZoomMath.minScale + 0.001 },
                            onMagnify: { magnification, anchor in
                                let anchorFromCenter = CGPoint(
                                    x: anchor.x - stageCenter.x,
                                    y: anchor.y - stageCenter.y
                                )
                                applyZoom(
                                    targetScale: zoomScale * (1 + magnification),
                                    anchorFromCenter: anchorFromCenter,
                                    fittedSize: fittedImageSize,
                                    viewportSize: availableImageSize,
                                    animated: false
                                )
                            },
                            onWheelZoom: { delta, isPrecise, anchor in
                                let anchorFromCenter = CGPoint(
                                    x: anchor.x - stageCenter.x,
                                    y: anchor.y - stageCenter.y
                                )
                                let sensitivity: CGFloat = isPrecise ? 0.012 : 0.14
                                let factor = exp(delta * sensitivity)
                                applyZoom(
                                    targetScale: zoomScale * factor,
                                    anchorFromCenter: anchorFromCenter,
                                    fittedSize: fittedImageSize,
                                    viewportSize: availableImageSize,
                                    animated: false
                                )
                            },
                            onTrackpadPan: { delta in
                                let next = CGSize(
                                    width: panOffset.width + delta.width,
                                    height: panOffset.height + delta.height
                                )
                                panOffset = PhotoViewerZoomMath.clampedOffset(
                                    next,
                                    scale: zoomScale,
                                    fittedSize: fittedImageSize,
                                    viewportSize: availableImageSize
                                )
                            }
                        )
                        .padding(.bottom, thumbnailReserve)
                        .allowsHitTesting(false)
                    }
                    .onChange(of: geometry.size) { _, _ in
                        panOffset = PhotoViewerZoomMath.clampedOffset(
                            panOffset,
                            scale: zoomScale,
                            fittedSize: fittedImageSize,
                            viewportSize: availableImageSize
                        )
                    }
                } else if isLoading {
                    SkeletonBone(
                        width: min(440, max(240, geometry.size.width * 0.45)),
                        height: min(320, max(180, geometry.size.height * 0.42)),
                        cornerRadius: 16,
                        tint: Color.white.opacity(0.10)
                    )
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "photo")
                            .font(.system(size: 30))
                        Text(l10n.chat.photoUnavailable)
                            .font(.googleSans(size: 13, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.75))
                }

                if mediaItems.count > 1 {
                    HStack {
                        navigationButton(systemName: "chevron.left", step: -1)
                        Spacer()
                        navigationButton(systemName: "chevron.right", step: 1)
                    }
                    .padding(.horizontal, 22)
                }

                VStack {
                    HStack(spacing: 12) {
                        Spacer()
                        if selectedItem?.isVideo != true, let image {
                            Button {
                                CustomStickerStudioPresenter.shared.present(image: image)
                            } label: {
                                controlIcon("sparkles", label: "Tạo sticker")
                            }
                            .buttonStyle(.plain)
                            .help("Tạo sticker")
                        }

                        Button(action: saveCurrentMedia) {
                            controlIcon("arrow.down.to.line", label: selectedItem?.isVideo == true ? "Download video" : "Download photo")
                        }
                        .buttonStyle(.plain)
                        .disabled(selectedItem?.isVideo == true ? (videoLocalFile == nil && selectedItem?.url.isEmpty != false) : image == nil)
                        .opacity((selectedItem?.isVideo == true ? (videoLocalFile == nil && selectedItem?.url.isEmpty != false) : image == nil) ? 0.45 : 1)

                        if let selectedURL, let url = URL(string: selectedURL), url.scheme == "https" || url.scheme == "http" {
                            ShareLink(item: url) {
                                controlIcon("square.and.arrow.up", label: "Share")
                            }
                            .buttonStyle(.plain)
                        }

                        Button(action: close) {
                            controlIcon("xmark", label: "Close viewer")
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(interactionEnabled ? .cancelAction : nil)
                    }

                    Spacer()

                    if mediaItems.count > 1 {
                        thumbnailStrip(l10n: l10n)
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .focusable(interactionEnabled)
            .focusEffectDisabled()
            .focused($isFocused)
            .onKeyPress(.leftArrow) {
                guard interactionEnabled else { return .ignored }
                moveSelection(by: -1)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard interactionEnabled else { return .ignored }
                moveSelection(by: 1)
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "+=")) { _ in
                guard interactionEnabled, selectedItem?.isVideo != true, let image else { return .ignored }
                let bottomPad: CGFloat = mediaItems.count > 1 ? 116 : 28
                let available = CGSize(width: max(1, geometry.size.width - 164), height: max(1, geometry.size.height - 82 - bottomPad))
                let fitted = PhotoViewerZoomMath.fittedSize(imageSize: image.size, availableSize: available)
                applyZoom(targetScale: zoomScale * 1.25, anchorFromCenter: .zero, fittedSize: fitted, viewportSize: available, animated: true)
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "-")) { _ in
                guard interactionEnabled, selectedItem?.isVideo != true, let image else { return .ignored }
                let bottomPad: CGFloat = mediaItems.count > 1 ? 116 : 28
                let available = CGSize(width: max(1, geometry.size.width - 164), height: max(1, geometry.size.height - 82 - bottomPad))
                let fitted = PhotoViewerZoomMath.fittedSize(imageSize: image.size, availableSize: available)
                applyZoom(targetScale: zoomScale / 1.25, anchorFromCenter: .zero, fittedSize: fitted, viewportSize: available, animated: true)
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "0")) { _ in
                guard interactionEnabled, selectedItem?.isVideo != true, image != nil else { return .ignored }
                resetZoom(animated: true)
                return .handled
            }
            .onExitCommand {
                guard interactionEnabled else { return }
                close()
            }
            .onAppear { isFocused = interactionEnabled }
            .onChange(of: interactionEnabled) { _, enabled in
                isFocused = enabled
                if !enabled {
                    dragStartOffset = nil
                    isDraggingImage = false
                    updateCursor()
                }
            }
            .onChange(of: store.selectedThreadID) { _, _ in
                close()
            }
            .onChange(of: selectedURL) { _, _ in
                resetZoom(animated: false)
                teardownVideo()
            }
            .onChange(of: mediaItems.map(\.url)) { _, urls in
                if let selectedURL, !urls.contains(selectedURL) {
                    close()
                }
            }
            .onDisappear {
                resetZoom(animated: false)
                restoreCursorIfNeeded()
                teardownVideo()
            }
            .task(id: selectedURL) {
                await loadPosterOrImage(for: selectedItem)
            }
            .task(id: "\(selectedURL ?? "")#play=\(videoRequested)") {
                await loadAndPlayVideoIfRequested(for: selectedItem)
            }
            .alert("Could Not Save", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button(l10n.common.ok, role: .cancel) { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    @ViewBuilder
    private func videoStage(item: MediaPreviewItem, geometry: GeometryProxy, l10n: L10n) -> some View {
        let bottomPad: CGFloat = mediaItems.count > 1 ? 116 : 28
        ZStack {
            if let videoPlayer {
                VideoPlayer(player: videoPlayer)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                ZStack {
                    if let image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else if isLoading {
                        SkeletonBone(
                            width: min(480, max(260, geometry.size.width * 0.5)),
                            height: min(320, max(180, geometry.size.height * 0.44)),
                            cornerRadius: 14,
                            tint: Color.white.opacity(0.10)
                        )
                    } else {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                            .frame(
                                width: min(480, max(260, geometry.size.width * 0.48)),
                                height: min(300, max(180, geometry.size.height * 0.40))
                            )
                            .overlay {
                                VStack(spacing: 8) {
                                    Image(systemName: "video.fill")
                                        .font(.system(size: 32))
                                    Text(item.title ?? l10n.chat.mediaVideo)
                                        .font(.googleSans(size: 13, weight: .medium))
                                        .lineLimit(1)
                                        .padding(.horizontal, 16)
                                }
                                .foregroundStyle(.white.opacity(0.75))
                            }
                    }

                    if videoRequested && videoError == nil {
                        ProgressView()
                            .controlSize(.large)
                            .tint(.white)
                            .padding(18)
                            .background(.black.opacity(0.5), in: Circle())
                    } else {
                        Button {
                            videoError = nil
                            videoRequested = true
                        } label: {
                            VStack(spacing: 8) {
                                Image(systemName: videoError == nil ? "play.circle.fill" : "arrow.clockwise.circle.fill")
                                    .font(.system(size: 62))
                                    .foregroundStyle(.white.opacity(0.95))
                                    .shadow(color: .black.opacity(0.5), radius: 10, y: 3)
                                if let videoError {
                                    Text(videoError)
                                        .font(.googleSans(size: 12, weight: .medium))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 5)
                                        .background(.black.opacity(0.65), in: Capsule())
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(l10n.chat.mediaVideo)
                    }
                }
            }
        }
        .padding(.horizontal, 82)
        .padding(.top, 82)
        .padding(.bottom, bottomPad)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func thumbnailStrip(l10n: L10n) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(mediaItems.enumerated()), id: \.element.url) { index, item in
                        Button {
                            store.previewImageURL = item.url
                        } label: {
                            PhotoViewerThumbnail(item: item)
                                .frame(width: 66, height: 66)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(
                                            index == selectedIndex ? Color.white : Color.white.opacity(0.24),
                                            lineWidth: index == selectedIndex ? 2 : 1
                                        )
                                }
                        }
                        .buttonStyle(.plain)
                        .id(item.url)
                        .accessibilityLabel(l10n.chat.photoIndexOf(index + 1, mediaItems.count))
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
            }
            .frame(height: 74)
            .frame(maxWidth: .infinity)
            .background(.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onChange(of: selectedURL) { _, url in
                if let url { proxy.scrollTo(url, anchor: .center) }
            }
            .onAppear {
                if let selectedURL { proxy.scrollTo(selectedURL, anchor: .center) }
            }
        }
    }

    private func navigationButton(systemName: String, step: Int) -> some View {
        let destination = selectedIndex + step
        let isEnabled = mediaItems.indices.contains(destination)
        return Button {
            moveSelection(by: step)
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white.opacity(isEnabled ? 0.9 : 0.35))
                .frame(width: 58, height: 58)
                .background(.white.opacity(0.16), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(step < 0 ? "Previous" : "Next")
    }

    private func controlIcon(_ systemName: String, label: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 48, height: 48)
            .background(.black.opacity(0.42), in: Circle())
            .contentShape(Circle())
            .accessibilityLabel(label)
    }

    private func moveSelection(by step: Int) {
        let destination = selectedIndex + step
        guard mediaItems.indices.contains(destination) else { return }
        store.previewImageURL = mediaItems[destination].url
    }

    private func loadPosterOrImage(for item: MediaPreviewItem?) async {
        guard let item else {
            image = nil
            isLoading = false
            return
        }
        image = nil

        if item.isVideo {
            if let previewURL = item.previewURL, !previewURL.isEmpty {
                isLoading = true
                let loaded = await NativeMediaCache.shared.loadImage(from: previewURL)
                guard !Task.isCancelled, store.previewImageURL == item.url else { return }
                image = loaded
                isLoading = false
            } else if let cached = NativeMediaCache.shared.cachedVideoThumbnail(for: item.url, maxPixelSize: 560) {
                image = cached
                isLoading = false
            } else if let url = URL(string: item.url), ZaloMediaLoader.shared.isImportedFile(url) {
                isLoading = true
                let loaded = await NativeMediaCache.shared.loadVideoThumbnail(from: url, cacheKey: item.url, maxPixelSize: 560)
                guard !Task.isCancelled, store.previewImageURL == item.url else { return }
                image = loaded
                isLoading = false
            } else {
                isLoading = false
            }
            return
        }

        isLoading = true
        let loaded = await NativeMediaCache.shared.loadImage(from: item.url)
        guard !Task.isCancelled, store.previewImageURL == item.url else { return }
        image = loaded
        isLoading = false
    }

    private func loadAndPlayVideoIfRequested(for item: MediaPreviewItem?) async {
        guard videoRequested, let item, item.isVideo, let url = URL(string: item.url) else { return }
        do {
            let localFile: URL
            var shouldKeepFile = false

            if ZaloMediaLoader.shared.isImportedFile(url) {
                localFile = url
                shouldKeepFile = true
            } else if let cached = await VideoDiskCache.shared.cachedURL(for: item.url) {
                localFile = cached
                shouldKeepFile = true
            } else if ZaloMediaLoader.shared.contains(url) {
                let downloaded = try await ZaloMediaLoader.shared.downloadVideo(from: url)
                if let stored = await VideoDiskCache.shared.store(from: downloaded, key: item.url) {
                    try? FileManager.default.removeItem(at: downloaded)
                    localFile = stored
                    shouldKeepFile = true
                } else {
                    localFile = downloaded
                }
            } else if url.scheme?.lowercased() == "messengernative-media",
                      let socketPath = BackendProcess.shared.socketPath,
                      let attID = NativeMediaCache.extractAttachmentID(from: url) {
                let data = try await BackendAPIClient(socketPath: socketPath, accountID: BackendProcess.shared.activeAccountID)
                    .media(attachmentID: attID)
                if let stored = await VideoDiskCache.shared.store(data: data, key: item.url) {
                    localFile = stored
                    shouldKeepFile = true
                } else {
                    let dest = FileManager.default.temporaryDirectory
                        .appendingPathComponent("messenger-video-" + UUID().uuidString)
                        .appendingPathExtension("mp4")
                    try await Task.detached(priority: .userInitiated) {
                        try data.write(to: dest, options: .atomic)
                    }.value
                    localFile = dest
                }
            } else if url.scheme == "https" || url.scheme == "http" {
                let player = AVPlayer(url: url)
                guard !Task.isCancelled, store.previewImageURL == item.url else { return }
                videoPlayer = player
                player.play()
                return
            } else {
                throw BackendTransportError.invalidResponse
            }

            guard !Task.isCancelled, store.previewImageURL == item.url else {
                if !shouldKeepFile { try? FileManager.default.removeItem(at: localFile) }
                return
            }

            if image == nil {
                if let thumb = await NativeMediaCache.shared.loadVideoThumbnail(from: localFile, cacheKey: item.url, maxPixelSize: 560) {
                    guard !Task.isCancelled, store.previewImageURL == item.url else {
                        if !shouldKeepFile { try? FileManager.default.removeItem(at: localFile) }
                        return
                    }
                    image = thumb
                }
            }

            guard !Task.isCancelled, store.previewImageURL == item.url else {
                if !shouldKeepFile { try? FileManager.default.removeItem(at: localFile) }
                return
            }

            videoIsImportedFile = shouldKeepFile
            videoLocalFile = localFile
            let player = AVPlayer(url: localFile)
            videoPlayer = player
            player.play()
        } catch {
            guard !Task.isCancelled, store.previewImageURL == item.url else { return }
            videoError = error.localizedDescription
            videoRequested = false
        }
    }

    private func teardownVideo() {
        videoPlayer?.pause()
        videoPlayer = nil
        if let file = videoLocalFile, !videoIsImportedFile {
            try? FileManager.default.removeItem(at: file)
        }
        videoLocalFile = nil
        videoIsImportedFile = false
        videoRequested = false
        videoError = nil
    }

    private func saveCurrentMedia() {
        if let item = selectedItem, item.isVideo {
            saveCurrentVideo(item)
            return
        }
        saveCurrentPhoto()
    }

    private func saveCurrentVideo(_ item: MediaPreviewItem) {
        let capturedLocalFile = videoLocalFile
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        let defaultName = item.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Messenger Video.mp4"
        panel.nameFieldStringValue = defaultName.hasSuffix(".mp4") ? defaultName : "\(defaultName).mp4"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            if let existing = capturedLocalFile, FileManager.default.fileExists(atPath: existing.path) {
                Task.detached(priority: .userInitiated) {
                    do {
                        if FileManager.default.fileExists(atPath: destination.path) {
                            try FileManager.default.removeItem(at: destination)
                        }
                        try FileManager.default.copyItem(at: existing, to: destination)
                    } catch {
                        await MainActor.run { saveError = error.localizedDescription }
                    }
                }
            } else if let url = URL(string: item.url) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func saveCurrentPhoto() {
        guard let image, let tiffData = image.tiffRepresentation else {
            saveError = "The photo could not be prepared for saving."
            return
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Messenger Photo.png"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let destination = panel.url else { return }
            Task.detached(priority: .userInitiated) {
                guard let bitmap = NSBitmapImageRep(data: tiffData),
                      let pngData = bitmap.representation(using: .png, properties: [:]) else {
                    await MainActor.run {
                        saveError = "The photo could not be prepared for saving."
                    }
                    return
                }
                do {
                    try pngData.write(to: destination, options: .atomic)
                } catch {
                    await MainActor.run {
                        saveError = error.localizedDescription
                    }
                }
            }
        }
    }

    private func applyZoom(
        targetScale: CGFloat,
        anchorFromCenter: CGPoint,
        fittedSize: CGSize,
        viewportSize: CGSize,
        animated: Bool
    ) {
        let next = PhotoViewerZoomMath.zoomedState(
            currentScale: zoomScale,
            currentOffset: panOffset,
            targetScale: targetScale,
            anchorFromCenter: anchorFromCenter,
            fittedSize: fittedSize,
            viewportSize: viewportSize
        )
        let update = {
            zoomScale = next.scale
            panOffset = next.offset
        }
        if animated {
            withAnimation(.spring(duration: 0.24, bounce: 0.0), update)
        } else {
            update()
        }
        if next.scale <= PhotoViewerZoomMath.minScale + 0.001 {
            dragStartOffset = nil
            isDraggingImage = false
        }
        updateCursor()
    }

    private func resetZoom(animated: Bool) {
        dragStartOffset = nil
        isDraggingImage = false
        let update = {
            zoomScale = PhotoViewerZoomMath.minScale
            panOffset = .zero
        }
        if animated {
            withAnimation(.spring(duration: 0.24, bounce: 0.0), update)
        } else {
            update()
        }
        updateCursor()
    }

    private func updateCursor() {
        let isZoomed = zoomScale > PhotoViewerZoomMath.minScale + 0.001
        if interactionEnabled && isZoomed && isDraggingImage {
            NSCursor.closedHand.set()
            didSetGrabCursor = true
        } else if interactionEnabled && isZoomed && isHoveringImage {
            NSCursor.openHand.set()
            didSetGrabCursor = true
        } else {
            restoreCursorIfNeeded()
        }
    }

    private func restoreCursorIfNeeded() {
        guard didSetGrabCursor else { return }
        NSCursor.arrow.set()
        didSetGrabCursor = false
    }

    private func close() {
        resetZoom(animated: false)
        restoreCursorIfNeeded()
        teardownVideo()
        store.previewImageURL = nil
    }
}

private struct PhotoViewerThumbnail: View {
    let item: MediaPreviewItem
    @State private var image: NSImage?

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else if item.isVideo {
                Color.white.opacity(0.10)
                    .overlay {
                        Image(systemName: "video.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.white.opacity(0.55))
                    }
            } else {
                SkeletonBone(
                    height: 54,
                    cornerRadius: 8,
                    tint: Color.white.opacity(0.12)
                )
            }

            if item.isVideo {
                Image(systemName: "play.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(5)
                    .background(.black.opacity(0.55), in: Circle())
            }
        }
        .clipped()
        .task(id: item.url) {
            if item.isVideo {
                if let previewURL = item.previewURL, !previewURL.isEmpty {
                    image = await NativeMediaCache.shared.loadImage(from: previewURL, maxPixelSize: 144)
                } else {
                    image = NativeMediaCache.shared.cachedVideoThumbnail(for: item.url, maxPixelSize: 560)
                }
            } else {
                image = await NativeMediaCache.shared.loadImage(from: item.url, maxPixelSize: 144)
            }
        }
    }
}
