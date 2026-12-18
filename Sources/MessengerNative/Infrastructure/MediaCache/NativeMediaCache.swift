import AppKit
import Foundation
import ImageIO

@MainActor
public final class NativeMediaCache {
    public static let shared = NativeMediaCache()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private var cacheGeneration: UInt64 = 0

    private init() {
        cache.countLimit = 250
        cache.totalCostLimit = 80 * 1024 * 1024 // 80 MB
    }

    func cacheKey(for urlString: String, accountID: String?, generation: UInt64, maxPixelSize: CGFloat?) -> String {
        let accountScope = accountID ?? "signed-out"
        let imageVariant: String
        if let maxPixelSize {
            imageVariant = "\(urlString)#px\(Int(maxPixelSize))"
        } else {
            imageVariant = urlString
        }
        return "account:\(accountScope)#generation:\(generation)#\(imageVariant)"
    }

    public func cachedImage(for urlString: String, maxPixelSize: CGFloat? = nil) -> NSImage? {
        let accountID = BackendProcess.shared.activeAccountID
        let key = cacheKey(
            for: urlString,
            accountID: accountID,
            generation: cacheGeneration,
            maxPixelSize: maxPixelSize
        )
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }
        if maxPixelSize != nil {
            let fullKey = cacheKey(
                for: urlString,
                accountID: accountID,
                generation: cacheGeneration,
                maxPixelSize: nil
            )
            return cache.object(forKey: fullKey as NSString)
        }
        return nil
    }

    nonisolated static func extractAttachmentID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "messengernative-media" else { return nil }
        let rawPath = url.path(percentEncoded: true)
        let trimmed = rawPath.hasPrefix("/") ? String(rawPath.dropFirst()) : rawPath
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        return decoded.isEmpty ? nil : decoded
    }

    public func seedImage(data: Data, for urlString: String, maxPixelSize: CGFloat? = nil) {
        guard let cgImage = Self.decodeCGImage(from: data, maxPixelSize: maxPixelSize) else { return }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let key = cacheKey(
            for: urlString,
            accountID: BackendProcess.shared.activeAccountID,
            generation: cacheGeneration,
            maxPixelSize: maxPixelSize
        )
        cache.setObject(image, forKey: key as NSString, cost: Self.estimatedCost(of: image))
    }

    public func loadImage(from urlString: String, maxPixelSize: CGFloat? = nil) async -> NSImage? {
        let accountID = BackendProcess.shared.activeAccountID
        let generation = cacheGeneration
        let key = cacheKey(for: urlString, accountID: accountID, generation: generation, maxPixelSize: maxPixelSize)
        if let existing = cache.object(forKey: key as NSString) {
            return existing
        }
        if let task = inFlight[key] {
            return await task.value
        }
        guard let url = URL(string: urlString),
              ["http", "https", "messengernative-media", "messengernative-giphy"].contains(url.scheme?.lowercased() ?? "") else { return nil }

        let task = Task<NSImage?, Never> {
            do {
                let data: Data
                if ZaloMediaLoader.shared.contains(url) {
                    data = try await ZaloMediaLoader.shared.data(from: url)
                } else if InstagramCDNLoader.isRegistered(url) {
                    data = try await InstagramCDNLoader.shared.data(from: url)
                } else if url.scheme?.lowercased() == "messengernative-giphy",
                   let socketPath = BackendProcess.shared.socketPath {
                    data = try await BackendAPIClient(socketPath: socketPath, accountID: accountID).giphyPreview(id: url.lastPathComponent)
                } else if url.scheme?.lowercased() == "messengernative-media",
                   let attachmentID = Self.extractAttachmentID(from: url),
                   let socketPath = BackendProcess.shared.socketPath {
                    data = try await BackendAPIClient(socketPath: socketPath, accountID: accountID).media(attachmentID: attachmentID)
                } else if let socketPath = BackendProcess.shared.socketPath {
                    data = try await BackendAPIClient(socketPath: socketPath, accountID: accountID).media(url: url.absoluteString)
                } else {
                    return nil
                }
                let cgImage = await Task.detached(priority: .utility) {
                    Self.decodeCGImage(from: data, maxPixelSize: maxPixelSize)
                }.value
                guard let cgImage else { return nil }
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            } catch {
                return nil
            }
        }
        inFlight[key] = task
        let image = await task.value
        inFlight.removeValue(forKey: key)

        guard generation == cacheGeneration, accountID == BackendProcess.shared.activeAccountID else {
            return nil
        }
        if let image {
            cache.setObject(image, forKey: key as NSString, cost: Self.estimatedCost(of: image))
        }
        return image
    }

    private nonisolated static func decodeCGImage(from data: Data, maxPixelSize: CGFloat?) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if let maxPixelSize, maxPixelSize > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixelSize))
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private nonisolated static func estimatedCost(of image: NSImage) -> Int {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return max(1, cgImage.bytesPerRow * cgImage.height)
        }
        let w = max(1, Int(image.size.width))
        let h = max(1, Int(image.size.height))
        return w * h * 4
    }

    public func clear() {
        cacheGeneration &+= 1
        for task in inFlight.values {
            task.cancel()
        }
        inFlight.removeAll()
        cache.removeAllObjects()
    }
}
