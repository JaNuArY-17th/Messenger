import XCTest
@testable import MessengerNative

final class StickerGifCatalogTests: XCTestCase {
    func testStickerCatalogDecodingMatchesBackendJSON() throws {
        let json = #"""
        [{"stickerID":"8877","attachmentID":"stk_1","mimeType":"image/webp","width":256,"height":256,"updatedAt":1734000000000}]
        """#
        let items = try JSONDecoder().decode([BackendStickerItem].self, from: Data(json.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.stickerID, "8877")
        XCTAssertEqual(items.first?.attachmentID, "stk_1")
        XCTAssertEqual(items.first?.id, "8877")
        XCTAssertEqual(items.first?.mimeType, "image/webp")
        XCTAssertEqual(items.first?.aspectRatio, 1.0)
    }

    func testGifCatalogDecodingMatchesBackendJSON() throws {
        let json = #"""
        [{"attachmentID":"gif_1","filename":"fun.gif","mimeType":"image/gif","width":480,"height":480,"fileSize":12345,"hasLocalData":false,"updatedAt":1734000000000}]
        """#
        let items = try JSONDecoder().decode([BackendGifItem].self, from: Data(json.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.attachmentID, "gif_1")
        XCTAssertEqual(items.first?.id, "gif_1")
        XCTAssertEqual(items.first?.hasLocalData, false)
        XCTAssertEqual(items.first?.aspectRatio, 1.0)
    }

    func testCatalogAspectRatioIsNilForMissingDimensions() throws {
        let json = #"""
        {"stickerID":"1","attachmentID":"a","mimeType":null,"width":0,"height":null,"updatedAt":null}
        """#
        let item = try JSONDecoder().decode(BackendStickerItem.self, from: Data(json.utf8))
        XCTAssertNil(item.aspectRatio)
        XCTAssertNil(item.mimeType)
    }
}
