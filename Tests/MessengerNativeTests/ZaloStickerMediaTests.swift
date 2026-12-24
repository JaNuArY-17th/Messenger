import Foundation
import Testing
@testable import MessengerNative

struct ZaloStickerMediaTests {
    @Test func decodesPackAndSearchStickerResponses() throws {
        let packJSON = Data("""
        [{"packID":"12676","stickerID":"50753","label":"Hello","url":"https://zalo-api.zadn.vn/sticker.webp","width":130,"height":130,"cateID":12676,"stickerType":7,"spriteURL":"https://zalo-api.zadn.vn/sprite.webp","totalFrames":12,"frameDurationMs":120}]
        """.utf8)
        let packItems = try JSONDecoder().decode([PackSticker].self, from: packJSON)
        #expect(packItems.first?.stickerID == "50753")
        #expect(packItems.first?.cateID == 12676)
        #expect(packItems.first?.spriteURL?.hasSuffix("sprite.webp") == true)

        let searchJSON = Data("""
        {"items":[{"packID":"12676","stickerID":"50754","label":"Hi","url":"https://zalo-api.zadn.vn/hi.webp","width":130,"height":130,"cateID":12676,"stickerType":7}],"partial":false}
        """.utf8)
        let result = try JSONDecoder().decode(StickerSearchResult.self, from: searchJSON)
        #expect(result.items.map(\.stickerID) == ["50754"])
        #expect(!result.partial)
    }

    @Test @MainActor func registersZaloStickerURLsWithNativeMediaLoader() {
        let api = ZaloAPI(path: "/tmp/zalo-sticker-media-test.sock", account: "zalo-sticker-test")
        let sticker = "https://zalo-api.zadn.vn/api/emoticon/sticker/webpc?eid=50753&size=130"
        let sprite = "https://zalo-api.zadn.vn/api/emoticon/sprite?eid=50753"
        let item = PackSticker(
            packID: "12676", stickerID: "50753", label: "Hello", url: sticker,
            width: 130, height: 130, cateID: 12676, stickerType: 7,
            spriteURL: sprite, totalFrames: 12, frameDurationMs: 120
        )

        api.registerStickerMedia(item)
        api.registerStickerMediaURL("https://zalo-api.zadn.vn/pack.png")

        #expect(ZaloMediaLoader.shared.contains(URL(string: sticker)!))
        #expect(ZaloMediaLoader.shared.contains(URL(string: sprite)!))
        #expect(ZaloMediaLoader.shared.contains(URL(string: "https://zalo-api.zadn.vn/pack.png")!))
    }
}
