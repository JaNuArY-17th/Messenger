import CryptoKit
import Foundation

public struct VideoCacheStats: Equatable, Sendable {
    public let bytes: Int64
    public let count: Int

    public init(bytes: Int64, count: Int) {
        self.bytes = bytes
        self.count = count
    }
}

public enum VideoDiskCacheSettings {
    public static let maxBytesKey = "messenger.videoCache.maxBytes"
    public static let maxAgeDaysKey = "messenger.videoCache.maxAgeDays"
    public static let defaultMaxBytes: Int64 = 500 * 1024 * 1024 // 500 MB
    public static let defaultMaxBytesInt: Int = 500 * 1024 * 1024 // 500 MB
    public static let defaultMaxAgeDays: Int = 7

    public static let allowedMaxBytesOptions: [Int] = [
        200 * 1024 * 1024,
        500 * 1024 * 1024,
        1024 * 1024 * 1024,
        2 * 1024 * 1024 * 1024
    ]

    public static let allowedMaxAgeDaysOptions: [Int] = [3, 7, 30]

    public static var configuredMaxBytes: Int64 {
        let value = UserDefaults.standard.object(forKey: maxBytesKey) as? Int64
            ?? (UserDefaults.standard.object(forKey: maxBytesKey) as? Int).map(Int64.init)
        guard let value, value > 0 else { return defaultMaxBytes }
        return value
    }

    public static var configuredMaxAgeDays: Int {
        let value = UserDefaults.standard.integer(forKey: maxAgeDaysKey)
        return value > 0 ? value : defaultMaxAgeDays
    }
}

/// Disk-backed LRU + quota + TTL cache for temporary downloaded videos.
/// Stored in `Library/Caches` so macOS excludes it from backups and can reclaim it under pressure.
public actor VideoDiskCache {
    public static let shared = VideoDiskCache()

    private let directory: URL
    private let fileManager: FileManager
    private let maxBytesProvider: @Sendable () -> Int64
    private let maxAgeDaysProvider: @Sendable () -> Int

    public init(
        directory: URL? = nil,
        fileManager: FileManager = .default,
        maxBytesProvider: @escaping @Sendable () -> Int64 = { VideoDiskCacheSettings.configuredMaxBytes },
        maxAgeDaysProvider: @escaping @Sendable () -> Int = { VideoDiskCacheSettings.configuredMaxAgeDays }
    ) {
        self.fileManager = fileManager
        self.maxBytesProvider = maxBytesProvider
        self.maxAgeDaysProvider = maxAgeDaysProvider
        if let directory {
            self.directory = directory
        } else {
            let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directory = caches
                .appendingPathComponent("MessengerNative", isDirectory: true)
                .appendingPathComponent("VideoCache", isDirectory: true)
        }
    }

    public func cacheDirectoryURL() -> URL {
        directory
    }

    public func contains(_ url: URL) -> Bool {
        url.standardizedFileURL.path.hasPrefix(directory.standardizedFileURL.path + "/")
    }

    public func cachedURL(for key: String, now: Date = Date()) -> URL? {
        let file = fileURL(for: key)
        guard fileManager.fileExists(atPath: file.path) else { return nil }
        let maxAge = TimeInterval(max(1, maxAgeDaysProvider()) * 24 * 60 * 60)
        if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           now.timeIntervalSince(modified) > maxAge {
            try? fileManager.removeItem(at: file)
            return nil
        }
        // Touch modification date for LRU ordering.
        try? fileManager.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
        return file
    }

    @discardableResult
    public func store(from tempURL: URL, key: String, fileExtension: String = "mp4", now: Date = Date()) -> URL? {
        ensureDirectory()
        let ext = fileExtension.isEmpty ? "mp4" : fileExtension
        let destination = fileURL(for: key, fileExtension: ext)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            if tempURL.standardizedFileURL.path != destination.standardizedFileURL.path {
                try fileManager.copyItem(at: tempURL, to: destination)
            }
            try? fileManager.setAttributes([.modificationDate: now], ofItemAtPath: destination.path)
            pruneIfNeeded(now: now)
            return destination
        } catch {
            return nil
        }
    }

    @discardableResult
    public func store(data: Data, key: String, fileExtension: String = "mp4", now: Date = Date()) -> URL? {
        ensureDirectory()
        let ext = fileExtension.isEmpty ? "mp4" : fileExtension
        let destination = fileURL(for: key, fileExtension: ext)
        do {
            try data.write(to: destination, options: .atomic)
            try? fileManager.setAttributes([.modificationDate: now], ofItemAtPath: destination.path)
            pruneIfNeeded(now: now)
            return destination
        } catch {
            return nil
        }
    }

    public func pruneIfNeeded(now: Date = Date()) {
        guard let entries = cachedEntries() else { return }
        let maxAge = TimeInterval(max(1, maxAgeDaysProvider()) * 24 * 60 * 60)
        var remaining: [(url: URL, size: Int64, modified: Date)] = []

        for entry in entries {
            if now.timeIntervalSince(entry.modified) > maxAge {
                try? fileManager.removeItem(at: entry.url)
            } else {
                remaining.append(entry)
            }
        }

        let maxBytes = max(1, maxBytesProvider())
        var total = remaining.reduce(Int64(0)) { $0 + $1.size }
        guard total > maxBytes else { return }

        // Evict least-recently-used entries down to 80% of quota (hysteresis).
        let target = Int64(Double(maxBytes) * 0.8)
        remaining.sort { $0.modified < $1.modified }
        for entry in remaining {
            if total <= target { break }
            try? fileManager.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    public func totalSize() -> VideoCacheStats {
        guard let entries = cachedEntries() else {
            return VideoCacheStats(bytes: 0, count: 0)
        }
        let bytes = entries.reduce(Int64(0)) { $0 + $1.size }
        return VideoCacheStats(bytes: bytes, count: entries.count)
    }

    public func clearAll() {
        guard let entries = cachedEntries() else { return }
        for entry in entries {
            try? fileManager.removeItem(at: entry.url)
        }
    }

    /// Removes orphaned temp video files left behind after crashes or force-quits.
    public func cleanupOrphanedTempFiles() {
        let tmp = fileManager.temporaryDirectory
        guard let urls = try? fileManager.contentsOfDirectory(
            at: tmp,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        for url in urls {
            let name = url.lastPathComponent
            if name.hasPrefix("messenger-video-") || name.hasPrefix("zalo-video-") {
                try? fileManager.removeItem(at: url)
            }
        }
    }

    private func ensureDirectory() {
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func fileURL(for key: String, fileExtension: String = "mp4") -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let cleaned = String(fileExtension.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.prefix(16))
        let safeExt = cleaned.isEmpty ? "mp4" : cleaned
        return directory.appendingPathComponent(digest).appendingPathExtension(safeExt)
    }

    private func cachedEntries() -> [(url: URL, size: Int64, modified: Date)]? {
        guard fileManager.fileExists(atPath: directory.path),
              let urls = try? fileManager.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey],
                  options: [.skipsHiddenFiles]
              ) else {
            return nil
        }
        var results: [(url: URL, size: Int64, modified: Date)] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            results.append((
                url: url,
                size: Int64(values.fileSize ?? 0),
                modified: values.contentModificationDate ?? .distantPast
            ))
        }
        return results
    }
}
