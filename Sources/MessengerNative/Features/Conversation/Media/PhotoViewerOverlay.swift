import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct PhotoViewerOverlay: View {
    @Bindable var store: WorkspaceStore
    @FocusState private var isFocused: Bool
    @State private var image: NSImage?
    @State private var isLoading = false
    @State private var saveError: String?

    private var photoURLs: [String] {
        var seen = Set<String>()
        var urls = store.activeMessages
            .flatMap { $0.attachments }
            .filter { $0.kind == "image" }
            .map(\.url)
            .filter { !$0.isEmpty && seen.insert($0).inserted }

        if let previewURL = store.previewImageURL, !urls.contains(previewURL) {
            urls.insert(previewURL, at: 0)
        }
        return urls
    }

    private var selectedURL: String? {
        store.previewImageURL ?? photoURLs.first
    }

    private var selectedIndex: Int {
        guard let selectedURL,
              let index = photoURLs.firstIndex(of: selectedURL) else { return 0 }
        return index
    }

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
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

                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(.horizontal, 82)
                        .padding(.top, 82)
                        .padding(.bottom, photoURLs.count > 1 ? 116 : 28)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Photo")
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
                        Text("Photo unavailable")
                            .font(.googleSans(size: 13, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.75))
                }

                if photoURLs.count > 1 {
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
                        Button(action: saveCurrentPhoto) {
                            controlIcon("arrow.down.to.line", label: "Download photo")
                        }
                        .buttonStyle(.plain)
                        .disabled(image == nil)
                        .opacity(image == nil ? 0.45 : 1)

                        if let selectedURL, let url = URL(string: selectedURL) {
                            ShareLink(item: url) {
                                controlIcon("square.and.arrow.up", label: "Share photo")
                            }
                            .buttonStyle(.plain)
                        }

                        Button(action: close) {
                            controlIcon("xmark", label: "Close photo viewer")
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                    }

                    Spacer()

                    if photoURLs.count > 1 {
                        thumbnailStrip
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .focusable()
            .focused($isFocused)
            .onKeyPress(.leftArrow) {
                moveSelection(by: -1)
                return .handled
            }
            .onKeyPress(.rightArrow) {
                moveSelection(by: 1)
                return .handled
            }
            .onExitCommand(perform: close)
            .onAppear { isFocused = true }
            .onChange(of: store.selectedThreadID) { _, _ in
                close()
            }
            .onChange(of: photoURLs) { _, urls in
                if let selectedURL, !urls.contains(selectedURL) {
                    close()
                }
            }
            .task(id: selectedURL) {
                await loadImage(selectedURL)
            }
            .alert("Could Not Save Photo", isPresented: Binding(
                get: { saveError != nil },
                set: { if !$0 { saveError = nil } }
            )) {
                Button("OK", role: .cancel) { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    private var thumbnailStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(photoURLs.enumerated()), id: \.offset) { index, url in
                        Button {
                            store.previewImageURL = url
                        } label: {
                            PhotoViewerThumbnail(url: url)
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
                        .id(url)
                        .accessibilityLabel("Photo \(index + 1) of \(photoURLs.count)")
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
        let isEnabled = photoURLs.indices.contains(destination)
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
        .accessibilityLabel(step < 0 ? "Previous photo" : "Next photo")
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
        guard photoURLs.indices.contains(destination) else { return }
        store.previewImageURL = photoURLs[destination]
    }

    private func loadImage(_ url: String?) async {
        guard let url, !url.isEmpty else {
            image = nil
            isLoading = false
            return
        }
        image = nil
        isLoading = true
        let loaded = await NativeMediaCache.shared.loadImage(from: url)
        guard !Task.isCancelled, store.previewImageURL == url else { return }
        image = loaded
        isLoading = false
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

    private func close() {
        store.previewImageURL = nil
    }
}

private struct PhotoViewerThumbnail: View {
    let url: String
    @State private var image: NSImage?

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                SkeletonBone(
                    height: 54,
                    cornerRadius: 8,
                    tint: Color.white.opacity(0.12)
                )
            }
        }
        .clipped()
        .task(id: url) {
            image = await NativeMediaCache.shared.loadImage(from: url, maxPixelSize: 144)
        }
    }
}
