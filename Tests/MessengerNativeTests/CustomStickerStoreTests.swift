import XCTest
@testable import MessengerNative

final class CustomStickerStoreTests: XCTestCase {
    func testSaveLoadRenameDeleteRoundTrip() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("custom-sticker-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = CustomStickerStore(rootURL: tempRoot)
        XCTAssertTrue(store.loadAll().isEmpty)

        // Minimal valid 1x1 PNG bytes.
        let png = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x60, 0x60, 0x60, 0x60,
            0x00, 0x00, 0x00, 0x05, 0x00, 0x01, 0xA5, 0xF6,
            0x45, 0x40, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45,
            0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82
        ])

        let saved = try store.save(
            pngData: png,
            width: 512,
            height: 512,
            name: "Mèo ngủ",
            tags: ["cat", "sleep"],
            style: .default
        )

        XCTAssertTrue(FileManager.default.fileExists(atPath: store.assetURL(for: saved).path))
        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.name, "Mèo ngủ")
        XCTAssertEqual(loaded.first?.tags, ["cat", "sleep"])

        let renamed = try store.rename(id: saved.id, name: "Mèo vui", tags: ["happy"])
        XCTAssertEqual(renamed.name, "Mèo vui")
        XCTAssertEqual(store.loadAll().first?.tags, ["happy"])

        store.delete(id: saved.id)
        XCTAssertTrue(store.loadAll().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.assetURL(for: saved).path))
    }
}
