import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ZaloThemeSettingsView: View {
    @Bindable var store: ZaloStore
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Áp dụng màu hội thoại Zalo từ theme.json cho chế độ sáng và tối.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Nhập bảng màu…", action: importPalette)
                Button("Xuất mẫu…", action: exportTemplate)
                Button("Khôi phục", action: resetPalette)
                    .disabled(store.zaloThemePalette == nil)
            }
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
    }

    private func importPalette() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 64 * 1024 else { throw ZaloThemePalette.PaletteError.invalid }
            let palette = try ZaloThemePalette.read(Data(contentsOf: url))
            store.setZaloThemePalette(palette)
            status = "Đã áp dụng bảng màu Zalo."
        } catch {
            status = error.localizedDescription
        }
    }

    private func exportTemplate() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "theme.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(ZaloThemePalette.template).write(to: url, options: .atomic)
            status = "Đã xuất mẫu bảng màu."
        } catch {
            status = error.localizedDescription
        }
    }

    private func resetPalette() {
        store.setZaloThemePalette(nil)
        status = "Đã khôi phục màu mặc định."
    }
}
