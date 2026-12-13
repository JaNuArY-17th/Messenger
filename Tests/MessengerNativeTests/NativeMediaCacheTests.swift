import XCTest
@testable import MessengerNative

@MainActor
final class NativeMediaCacheTests: XCTestCase {
    func testCacheKeysAreIsolatedByAccountAndClearGeneration() {
        let cache = NativeMediaCache.shared
        let url = "messengernative-media://attachment/123"
        let accountA = cache.cacheKey(for: url, accountID: "100", generation: 1, maxPixelSize: 128)
        let accountB = cache.cacheKey(for: url, accountID: "200", generation: 1, maxPixelSize: 128)
        let afterClear = cache.cacheKey(for: url, accountID: "100", generation: 2, maxPixelSize: 128)

        XCTAssertNotEqual(accountA, accountB)
        XCTAssertNotEqual(accountA, afterClear)
        XCTAssertEqual(accountA, cache.cacheKey(for: url, accountID: "100", generation: 1, maxPixelSize: 128))
    }
}
