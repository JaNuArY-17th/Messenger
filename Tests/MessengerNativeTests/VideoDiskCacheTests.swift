import Foundation
import Testing
@testable import MessengerNative

struct VideoDiskCacheTests {
    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("video-cache-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func storeHitAndClearAll() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = VideoDiskCache(directory: dir, maxBytesProvider: { 1024 * 1024 }, maxAgeDaysProvider: { 7 })
        let payload = Data(repeating: 0x42, count: 128)
        let stored = await cache.store(data: payload, key: "video-1")
        #expect(stored != nil)

        let hit = await cache.cachedURL(for: "video-1")
        #expect(hit != nil)
        #expect((await cache.totalSize()) == VideoCacheStats(bytes: 128, count: 1))

        await cache.clearAll()
        #expect((await cache.cachedURL(for: "video-1")) == nil)
        #expect((await cache.totalSize()) == VideoCacheStats(bytes: 0, count: 0))
    }

    @Test func lruEvictionRemovesOldestEntriesWhenOverQuota() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Quota = 250 bytes; hysteresis target = 200 bytes.
        let cache = VideoDiskCache(directory: dir, maxBytesProvider: { 250 }, maxAgeDaysProvider: { 7 })
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        await cache.store(data: Data(repeating: 1, count: 100), key: "old", now: base)
        await cache.store(data: Data(repeating: 2, count: 100), key: "mid", now: base.addingTimeInterval(10))
        // Touch "old" so "mid" becomes least recently used.
        _ = await cache.cachedURL(for: "old", now: base.addingTimeInterval(20))
        // Adding "new" (100 bytes) brings total to 300 > 250, evicting "mid" down to 200 bytes.
        await cache.store(data: Data(repeating: 3, count: 100), key: "new", now: base.addingTimeInterval(30))

        #expect((await cache.cachedURL(for: "mid", now: base.addingTimeInterval(35))) == nil)
        #expect((await cache.cachedURL(for: "old", now: base.addingTimeInterval(35))) != nil)
        #expect((await cache.cachedURL(for: "new", now: base.addingTimeInterval(35))) != nil)
    }

    @Test func expiredEntriesAreRemovedByTTL() async throws {
        let dir = makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = VideoDiskCache(directory: dir, maxBytesProvider: { 1024 * 1024 }, maxAgeDaysProvider: { 7 })
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        await cache.store(data: Data(repeating: 7, count: 64), key: "expiring", now: base)

        let eightDaysLater = base.addingTimeInterval(8 * 24 * 60 * 60)
        #expect((await cache.cachedURL(for: "expiring", now: eightDaysLater)) == nil)
        #expect((await cache.totalSize()) == VideoCacheStats(bytes: 0, count: 0))
    }
}
