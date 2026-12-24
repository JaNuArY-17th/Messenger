import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct ZaloCustomStickerPack: Codable, Sendable {
    var cate_id: Int
    var name: String
    var sticker_ids: [Int]
    var sticker_type: Int
}

extension ZaloCustomStickerPack {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cate_id = try c.decode(Int.self, forKey: .cate_id)
        name = try c.decode(String.self, forKey: .name)
        sticker_ids = try c.decode([Int].self, forKey: .sticker_ids)
        sticker_type = try c.decodeIfPresent(Int.self, forKey: .sticker_type) ?? 7
    }
}

extension ZaloAPI {
    fileprivate func customStickerPacks() async throws -> [ZaloCustomStickerPack] {
        try await client.get("/v1/zalo/custom-sticker-packs")
    }
    fileprivate func saveCustomStickerPacks(_ packs: [ZaloCustomStickerPack]) async throws -> [ZaloCustomStickerPack] {
        try await client.request("PUT", path: "/v1/zalo/custom-sticker-packs", body: JSONEncoder().encode(packs))
    }
}

struct ZaloCustomStickerSettings: View {
    let api: ZaloAPI
    @State private var json = "[]"
    @State private var status: String?
    @State private var busy = false
    @State private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Bộ nhãn dán riêng dùng ID bộ và ID nhãn dán Zalo. Lưu theo tài khoản.")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $json).font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 150)
                .liquidGlassInputContainer(cornerRadius: 10, isFocused: false)
            HStack {
                Button("Mở JSON…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do {
                        let handle = try FileHandle(forReadingFrom: url)
                        defer { try? handle.close() }
                        let data = try handle.read(upToCount: 1_048_577) ?? Data()
                        guard data.count <= 1_048_576, let text = String(data: data, encoding: .utf8) else {
                            status = "Tệp JSON không hợp lệ hoặc quá lớn."
                            return
                        }
                        json = text
                        status = "Đã mở tệp. Nhấn Lưu để áp dụng."
                    } catch { status = error.localizedDescription }
                }
                Button("Xuất JSON…") {
                    let panel = NSSavePanel()
                    panel.allowedContentTypes = [.json]
                    panel.nameFieldStringValue = "custom_stickers.json"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { try Data(json.utf8).write(to: url, options: .atomic); status = "Đã xuất." }
                    catch { status = error.localizedDescription }
                }
                Button("Lưu") {
                    Task {
                        busy = true
                        defer { busy = false }
                        do {
                            let packs = try JSONDecoder().decode([ZaloCustomStickerPack].self, from: Data(json.utf8))
                            let saved = try await api.saveCustomStickerPacks(packs)
                            json = try formatted(saved)
                            status = "Đã lưu bộ nhãn dán."
                        } catch { status = error.localizedDescription }
                    }
                }.disabled(!loaded)
            }
            Button("Chèn mẫu") {
                let sample = [ZaloCustomStickerPack(cate_id: 99001, name: "Bộ mẫu", sticker_ids: [98930, 98931], sticker_type: 7)]
                if let text = try? formatted(sample) { json = text; status = "Mẫu đã thay nội dung đang soạn." }
            }
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
        .buttonStyle(LiquidGlassCompactButtonStyle())
        .disabled(busy)
        .task {
            do { json = try formatted(await api.customStickerPacks()); loaded = true }
            catch { status = error.localizedDescription }
        }
    }
    private func formatted(_ packs: [ZaloCustomStickerPack]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(packs), as: UTF8.self)
    }
}
