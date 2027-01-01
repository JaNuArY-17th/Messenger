import AVKit
import SwiftUI

struct ZaloInlineVideoView: View {
    let attachment: MessageAttachment
    let maxWidth: CGFloat
    @State private var player: AVPlayer?
    @State private var localFile: URL?
    @State private var importedFile = false
    @State private var requested = false
    @State private var error: String?
    @State private var expanded = false
    @State private var isVisible = false

    private struct LoadKey: Equatable {
        let requested: Bool
        let url: String
    }

    static func size(for attachment: MessageAttachment, maxWidth: CGFloat) -> CGSize {
        let ratio = min(4, max(0.25, CGFloat(attachment.aspectRatio ?? 16.0 / 9.0)))
        let width = min(maxWidth, 320 * ratio)
        return CGSize(width: width, height: width / ratio)
    }

    var body: some View {
        let size = Self.size(for: attachment, maxWidth: maxWidth)
        ZStack {
            if let player {
                VideoPlayer(player: player)
                VStack {
                    HStack {
                        Spacer()
                        Button { expanded = true } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }
                        .buttonStyle(LiquidGlassCompactButtonStyle(accent: .accentColor))
                        .help("Mở video lớn")
                    }
                    Spacer()
                }
                .padding(6)
            } else {
                Color.black.opacity(0.85)
                if let preview = attachment.previewURL, !preview.isEmpty {
                    CachedPhotoView(urlString: preview, maxWidth: size.width,
                                    ratio: size.width / size.height, cornerRadius: 0) {}
                }
                if requested && error == nil {
                    ProgressView().tint(.white)
                } else {
                    Button {
                        error = nil
                        requested = true
                    } label: {
                        Image(systemName: error == nil ? "play.circle.fill" : "arrow.clockwise.circle.fill")
                            .font(.system(size: 40))
                            .foregroundStyle(.white)
                            .shadow(radius: 4)
                    }
                    .buttonStyle(.plain)
                    .help(error ?? "Phát video")
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .task(id: LoadKey(requested: requested, url: attachment.url)) {
            guard requested, let url = URL(string: attachment.url) else { return }
            do {
                let isImported = ZaloMediaLoader.shared.isImportedFile(url)
                let file = isImported ? url : try await ZaloMediaLoader.shared.downloadVideo(from: url)
                guard !Task.isCancelled else {
                    if !isImported { try? FileManager.default.removeItem(at: file) }
                    return
                }
                importedFile = isImported
                localFile = file
                let newPlayer = AVPlayer(url: file)
                player = newPlayer
                newPlayer.play()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
        .sheet(isPresented: $expanded) {
            if let player {
                VideoPlayer(player: player)
                    .frame(minWidth: 640, minHeight: 420)
                    .overlay(alignment: .topTrailing) {
                        Button("Đóng") { expanded = false }.padding(12)
                    }
            }
        }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            cleanupIfNeeded()
        }
        .onChange(of: expanded) { _, _ in
            cleanupIfNeeded()
        }
        .onChange(of: error) { _, value in
            if value != nil { requested = false }
        }
    }

    private func cleanupIfNeeded() {
        guard !isVisible && !expanded else { return }
        player?.pause()
        player = nil
        if let localFile, !importedFile { try? FileManager.default.removeItem(at: localFile) }
        localFile = nil
        importedFile = false
        requested = false
    }
}
