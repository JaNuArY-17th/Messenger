import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class CustomStickerStudioPresenter {
    static let shared = CustomStickerStudioPresenter()

    struct Request: Identifiable {
        let id = UUID()
        let initialImage: NSImage?
        let editingSticker: CustomSticker?
    }

    var request: Request?
    var libraryRevision = 0

    func present(image: NSImage? = nil, editing: CustomSticker? = nil) {
        request = Request(initialImage: image, editingSticker: editing)
    }

    func dismiss() {
        request = nil
    }

    func notifyLibraryChanged() {
        libraryRevision += 1
    }
}

struct CustomStickerStudioView: View {
    private enum StudioField: Hashable {
        case name
        case tags
    }

    let initialImage: NSImage?
    let editingSticker: CustomSticker?
    let onSaved: (CustomSticker, Bool) -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.liquidGlassEnabled) private var liquidGlassEnabled
    @FocusState private var focusedField: StudioField?

    @State private var sourceImage: NSImage?
    @State private var sourceRevision = 0
    @State private var previewImage: NSImage?
    @State private var rendered: RenderedSticker?
    @State private var name: String
    @State private var tagsText: String
    @State private var cutout: Bool
    @State private var outlineWidth: Double
    @State private var shadow: Bool
    @State private var isRendering = false
    @State private var errorMessage: String?
    @State private var renderTask: Task<Void, Never>?

    private var accent: Color {
        Color.accentColor
    }

    init(
        initialImage: NSImage? = nil,
        editingSticker: CustomSticker? = nil,
        onSaved: @escaping (CustomSticker, Bool) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.initialImage = initialImage
        self.editingSticker = editingSticker
        self.onSaved = onSaved
        self.onClose = onClose
        _sourceImage = State(initialValue: initialImage)
        _name = State(initialValue: editingSticker?.name ?? "")
        _tagsText = State(initialValue: editingSticker?.tags.joined(separator: ", ") ?? "")
        _cutout = State(initialValue: editingSticker?.style.cutout ?? true)
        _outlineWidth = State(initialValue: Double(editingSticker?.style.outlineWidth ?? 10))
        _shadow = State(initialValue: editingSticker?.style.shadow ?? true)
    }

    private var currentStyle: CustomStickerStyle {
        CustomStickerStyle(
            cutout: cutout,
            outlineWidth: Int(outlineWidth.rounded()),
            outlineColor: "#FFFFFF",
            shadow: shadow
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(editingSticker == nil ? "Tạo sticker" : "Sửa sticker")
                    .font(.googleSans(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                CloseCircleButton(size: 24, iconSize: 10, action: onClose)
            }

            // Checkerboard preview stage styled for Liquid Glass, Solid Dark, and Solid Light
            ZStack {
                CheckerboardBackground(isDark: colorScheme == .dark)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(
                                Color.primary.opacity(
                                    liquidGlassEnabled
                                        ? (colorScheme == .dark ? 0.16 : 0.10)
                                        : (colorScheme == .dark ? 0.12 : 0.08)
                                ),
                                lineWidth: 0.75
                            )
                    )

                if let previewImage {
                    Image(nsImage: previewImage)
                        .resizable()
                        .scaledToFit()
                        .padding(18)
                } else {
                    VStack(spacing: 10) {
                        SolarIcon(name: .sticker, size: 32)
                            .foregroundStyle(.secondary)
                        Text("Kéo thả ảnh, chọn file hoặc dán (⌘V)")
                            .font(.googleSans(size: 13))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Button("Chọn ảnh…", action: pickImageFile)
                            Button("Dán ảnh", action: pasteImage)
                        }
                        .buttonStyle(LiquidGlassCompactButtonStyle())
                    }
                }

                if isRendering {
                    ProgressView()
                        .controlSize(.regular)
                        .padding(12)
                        .liquidGlassSurface(cornerRadius: 999, shadowRadius: 8, shadowY: 2)
                }
            }
            .frame(height: 220)
            .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
                handleDrop(providers)
            }

            // Controls using app Liquid Glass / Solid Dark / Solid Light pills & inputs
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        cutout.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: cutout ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Tách nền tự động")
                                .font(.googleSans(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .liquidGlassPill(selected: cutout, accent: accent)

                    Button {
                        shadow.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: shadow ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 12, weight: .semibold))
                            Text("Bóng đổ")
                                .font(.googleSans(size: 12, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .liquidGlassPill(selected: shadow, accent: accent)

                    Spacer()

                    if sourceImage != nil {
                        Button("Đổi ảnh…", action: pickImageFile)
                            .buttonStyle(LiquidGlassCompactButtonStyle())
                    }
                }

                HStack(spacing: 10) {
                    Text("Viền trắng")
                        .font(.googleSans(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 72, alignment: .leading)
                    Slider(value: $outlineWidth, in: 0...16, step: 1)
                        .tint(accent)
                    Text("\(Int(outlineWidth)) px")
                        .font(.googleSans(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }

                HStack(spacing: 8) {
                    TextField("Tên sticker (vd: Mèo ngủ)", text: $name)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12.5))
                        .focused($focusedField, equals: .name)
                        .padding(.horizontal, 12)
                        .liquidGlassSingleLineInput(
                            cornerRadius: 12,
                            isFocused: focusedField == .name,
                            accent: accent
                        )

                    TextField("Thẻ (vd: cat, cute)", text: $tagsText)
                        .textFieldStyle(.plain)
                        .font(.googleSans(size: 12.5))
                        .focused($focusedField, equals: .tags)
                        .padding(.horizontal, 12)
                        .liquidGlassSingleLineInput(
                            cornerRadius: 12,
                            isFocused: focusedField == .tags,
                            accent: accent
                        )
                }
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.googleSans(size: 11.5))
                    .foregroundStyle(.red)
            }

            HStack(spacing: 8) {
                Button("Hủy", action: onClose)
                    .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 12))
                Button("Lưu") { save(sendImmediately: false) }
                    .buttonStyle(LiquidGlassSecondaryButtonStyle(cornerRadius: 12))
                    .disabled(rendered == nil || isRendering)
                    .opacity(rendered == nil || isRendering ? 0.5 : 1)
                Button("Lưu & Gửi") { save(sendImmediately: true) }
                    .buttonStyle(LiquidGlassPrimaryButtonStyle(accent: accent, cornerRadius: 12))
                    .disabled(rendered == nil || isRendering)
                    .opacity(rendered == nil || isRendering ? 0.5 : 1)
            }
        }
        .padding(18)
        .frame(width: 420)
        .liquidGlassSurface(cornerRadius: 16, shadowRadius: 22, shadowY: 10)
        .task(id: renderKey) {
            scheduleRender()
        }
        .onAppear {
            if sourceImage == nil, let editingSticker {
                let url = CustomStickerStore.shared.assetURL(for: editingSticker)
                sourceImage = NSImage(contentsOf: url)
            }
        }
    }

    private var renderKey: String {
        "\(sourceRevision)|\(cutout)|\(Int(outlineWidth))|\(shadow)"
    }

    private func scheduleRender() {
        renderTask?.cancel()
        guard let sourceImage else {
            previewImage = nil
            rendered = nil
            return
        }
        let style = currentStyle
        isRendering = true
        errorMessage = nil
        renderTask = Task {
            do {
                let result = try await SubjectCutoutService.renderSticker(from: sourceImage, style: style)
                guard !Task.isCancelled else { return }
                rendered = result
                previewImage = NSImage(data: result.pngData)
                isRendering = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isRendering = false
            }
        }
    }

    private func setSourceImage(_ image: NSImage, suggestedName: String? = nil) {
        sourceImage = image
        sourceRevision += 1
        errorMessage = nil
        if let suggestedName, !suggestedName.isEmpty,
           name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            name = suggestedName
        }
    }

    private func pickImageFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            guard let img = NSImage(contentsOf: url) else {
                Task { @MainActor in
                    self.errorMessage = "Không đọc được tệp ảnh đã chọn."
                }
                return
            }
            let suggestedName = url.deletingPathExtension().lastPathComponent
            Task { @MainActor in
                self.setSourceImage(img, suggestedName: suggestedName)
            }
        }
    }

    private func pasteImage() {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard: pb) {
            setSourceImage(img)
            return
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff, NSPasteboard.PasteboardType("public.jpeg")] {
            if let data = pb.data(forType: type), let img = NSImage(data: data) {
                setSourceImage(img)
                return
            }
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL],
           let first = urls.first,
           let img = NSImage(contentsOf: first) {
            setSourceImage(img, suggestedName: first.deletingPathExtension().lastPathComponent)
            return
        }
        errorMessage = "Không có ảnh trong bộ nhớ tạm."
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil),
                   let img = NSImage(contentsOf: url) {
                    let suggestedName = url.deletingPathExtension().lastPathComponent
                    Task { @MainActor in
                        self.setSourceImage(img, suggestedName: suggestedName)
                    }
                }
            }
            return true
        }
        if provider.canLoadObject(ofClass: NSImage.self) {
            _ = provider.loadObject(ofClass: NSImage.self) { object, _ in
                if let img = object as? NSImage {
                    Task { @MainActor in
                        self.setSourceImage(img)
                    }
                }
            }
            return true
        }
        return false
    }

    private func save(sendImmediately: Bool) {
        guard let rendered else { return }
        let tags = tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        do {
            let sticker = try CustomStickerStore.shared.save(
                pngData: rendered.pngData,
                width: rendered.width,
                height: rendered.height,
                name: name.isEmpty ? "Sticker" : name,
                tags: tags,
                style: currentStyle,
                existingID: editingSticker?.id
            )
            onSaved(sticker, sendImmediately)
            onClose()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct CheckerboardBackground: View {
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 12
            let light = isDark ? Color.white.opacity(0.05) : Color.black.opacity(0.03)
            let dark = isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
            let cols = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            for row in 0..<rows {
                for col in 0..<cols {
                    let rect = CGRect(x: CGFloat(col) * cell, y: CGFloat(row) * cell, width: cell, height: cell)
                    context.fill(Path(rect), with: .color((row + col).isMultiple(of: 2) ? light : dark))
                }
            }
        }
    }
}
