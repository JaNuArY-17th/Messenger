import AppKit
import AVFoundation
import Foundation
import ImageIO
import QuickLookThumbnailing

private final class AnimatedImageBox {
    let value: DecodedAnimatedImage
    init(_ value: DecodedAnimatedImage) { self.value = value }
}

@MainActor
public final class NativeMediaCache {
    public static let shared = NativeMediaCache()

    private let cache = NSCache<NSString, NSImage>()
    private let animatedCache = NSCache<NSString, AnimatedImageBox>()
    private let rawDataCache = NSCache<NSString, NSData>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private var inFlightAnimated: [String: Task<DecodedAnimatedImage?, Never>] = [:]
    private var cacheGeneration: UInt64 = 0
    private static let maxCachedRawDataBytes = 2 * 1024 * 1024

    private init() {
        cache.countLimit = 250
        cache.totalCostLimit = 80 * 1024 * 1024 // 80 MB
        animatedCache.countLimit = 40
        animatedCache.totalCostLimit = 32 * 1024 * 1024 // 32 MB
        rawDataCache.countLimit = 100
        rawDataCache.totalCostLimit = 24 * 1024 * 1024 // 24 MB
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

    private func accountScope(for urlString: String) -> String? {
        let lower = urlString.lowercased()
        if lower.hasPrefix("\(WhatsAppMediaLoader.scheme)://") {
            return WhatsAppMediaLoader.shared.activeAccountKey
        }
        if lower.hasPrefix("\(TelegramMediaLoader.scheme)://") {
            return TelegramMediaLoader.shared.activeAccountKey
        }
        return BackendProcess.shared.activeAccountID
    }

    public func cachedImage(for urlString: String, maxPixelSize: CGFloat? = nil) -> NSImage? {
        let accountID = accountScope(for: urlString)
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

    nonisolated static func extractAttachmentVariant(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "messengernative-media",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let value = components.queryItems?.first(where: { $0.name == "variant" })?.value
        return (value?.isEmpty == false) ? value : nil
    }

    public func loadVideoThumbnail(from localURL: URL, cacheKey rawKey: String, maxPixelSize: CGFloat = 560) async -> NSImage? {
        guard localURL.isFileURL else { return nil }
        let accountID = BackendProcess.shared.activeAccountID
        let generation = cacheGeneration
        let key = cacheKey(for: "video-thumb#\(rawKey)", accountID: accountID, generation: generation, maxPixelSize: maxPixelSize)
        if let existing = cache.object(forKey: key as NSString) {
            return existing
        }
        if let task = inFlight[key] {
            let image = await task.value
            guard generation == cacheGeneration, accountID == BackendProcess.shared.activeAccountID else { return nil }
            return image
        }

        let task = Task<NSImage?, Never> {
            if let qlImage = await Self.quickLookThumbnail(for: localURL, maxPixelSize: maxPixelSize) {
                return qlImage
            }
            return await Self.assetFrameThumbnail(for: localURL, maxPixelSize: maxPixelSize)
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

    public func cachedVideoThumbnail(for rawKey: String, maxPixelSize: CGFloat = 560) -> NSImage? {
        let accountID = BackendProcess.shared.activeAccountID
        let key = cacheKey(for: "video-thumb#\(rawKey)", accountID: accountID, generation: cacheGeneration, maxPixelSize: maxPixelSize)
        return cache.object(forKey: key as NSString)
    }

    private nonisolated static func quickLookThumbnail(for localURL: URL, maxPixelSize: CGFloat) async -> NSImage? {
        let side = max(64, maxPixelSize)
        let request = QLThumbnailGenerator.Request(
            fileAt: localURL,
            size: CGSize(width: side, height: side),
            scale: 1.0,
            representationTypes: .thumbnail
        )
        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
                continuation.resume(returning: rep?.nsImage)
            }
        }
    }

    private nonisolated static func assetFrameThumbnail(for localURL: URL, maxPixelSize: CGFloat) async -> NSImage? {
        let asset = AVURLAsset(url: localURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let side = max(64, maxPixelSize)
        generator.maximumSize = CGSize(width: side, height: side)
        let candidateTimes = [
            CMTime(seconds: 0.1, preferredTimescale: 600),
            .zero
        ]
        for time in candidateTimes {
            if let cgImage = try? await generator.image(at: time).image {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
        return nil
    }

    public func seedImage(data: Data, for urlString: String, maxPixelSize: CGFloat? = nil) {
        guard let cgImage = Self.decodeCGImage(from: data, maxPixelSize: maxPixelSize) else { return }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        let accountID = accountScope(for: urlString)
        let key = cacheKey(
            for: urlString,
            accountID: accountID,
            generation: cacheGeneration,
            maxPixelSize: maxPixelSize
        )
        cache.setObject(image, forKey: key as NSString, cost: Self.estimatedCost(of: image))
        if data.count <= Self.maxCachedRawDataBytes {
            let rawKey = cacheKey(for: urlString, accountID: accountID, generation: cacheGeneration, maxPixelSize: nil)
            rawDataCache.setObject(data as NSData, forKey: rawKey as NSString, cost: data.count)
        }
    }

    public func loadImage(from urlString: String, maxPixelSize: CGFloat? = nil) async -> NSImage? {
        let accountID = accountScope(for: urlString)
        let socketPath = BackendProcess.shared.socketPath
        let generation = cacheGeneration
        let key = cacheKey(for: urlString, accountID: accountID, generation: generation, maxPixelSize: maxPixelSize)
        if let existing = cache.object(forKey: key as NSString) {
            return existing
        }
        if let task = inFlight[key] {
            let image = await task.value
            guard generation == cacheGeneration, accountID == accountScope(for: urlString) else { return nil }
            return image
        }
        guard let url = URL(string: urlString),
              ["http", "https", "messengernative-media", "messengernative-giphy", WhatsAppMediaLoader.scheme, TelegramMediaLoader.scheme].contains(url.scheme?.lowercased() ?? "") ||
                ZaloMediaLoader.shared.isImportedFile(url) else { return nil }
        let rawKey = cacheKey(for: urlString, accountID: accountID, generation: generation, maxPixelSize: nil)
        let cachedRaw = rawDataCache.object(forKey: rawKey as NSString) as Data?

        let task = Task<NSImage?, Never> {
            do {
                let data: Data
                if let cachedRaw {
                    data = cachedRaw
                } else if let fetched = try await Self.fetchData(from: url, accountID: accountID, socketPath: socketPath) {
                    data = fetched
                } else {
                    return nil
                }
                let currentAccountID = accountScope(for: urlString)
                if cachedRaw == nil, data.count <= Self.maxCachedRawDataBytes,
                   generation == cacheGeneration, accountID == currentAccountID {
                    rawDataCache.setObject(data as NSData, forKey: rawKey as NSString, cost: data.count)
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

        let currentAccountID = accountScope(for: urlString)
        guard generation == cacheGeneration, accountID == currentAccountID else {
            return nil
        }
        if let image {
            cache.setObject(image, forKey: key as NSString, cost: Self.estimatedCost(of: image))
        }
        return image
    }

    public func loadAnimatedImage(from urlString: String, maxPixelSize: CGFloat? = nil) async -> DecodedAnimatedImage? {
        let accountID = accountScope(for: urlString)
        let socketPath = BackendProcess.shared.socketPath
        let generation = cacheGeneration
        let key = cacheKey(for: urlString, accountID: accountID, generation: generation, maxPixelSize: maxPixelSize)
        if let existing = animatedCache.object(forKey: key as NSString) {
            return existing.value
        }
        if let task = inFlightAnimated[key] {
            let image = await task.value
            guard generation == cacheGeneration, accountID == accountScope(for: urlString) else { return nil }
            return image
        }
        guard let url = URL(string: urlString),
              ["http", "https", "messengernative-media", "messengernative-giphy", WhatsAppMediaLoader.scheme, TelegramMediaLoader.scheme].contains(url.scheme?.lowercased() ?? "") ||
                ZaloMediaLoader.shared.isImportedFile(url) else { return nil }
        let rawKey = cacheKey(for: urlString, accountID: accountID, generation: generation, maxPixelSize: nil)
        let cachedRaw = rawDataCache.object(forKey: rawKey as NSString) as Data?

        let task = Task<DecodedAnimatedImage?, Never> {
            do {
                let data: Data
                if let cachedRaw {
                    data = cachedRaw
                } else if let fetched = try await Self.fetchData(from: url, accountID: accountID, socketPath: socketPath) {
                    data = fetched
                } else {
                    return nil
                }
                let currentAccountID = accountScope(for: urlString)
                if cachedRaw == nil, data.count <= Self.maxCachedRawDataBytes,
                   generation == cacheGeneration, accountID == currentAccountID {
                    rawDataCache.setObject(data as NSData, forKey: rawKey as NSString, cost: data.count)
                }
                return await Task.detached(priority: .utility) {
                    AnimatedImageDecoder.decode(data: data, maxPixelSize: maxPixelSize)
                }.value
            } catch {
                return nil
            }
        }
        inFlightAnimated[key] = task
        let decoded = await task.value
        inFlightAnimated.removeValue(forKey: key)

        let currentAccountID = accountScope(for: urlString)
        guard generation == cacheGeneration, accountID == currentAccountID else {
            return nil
        }
        if let decoded {
            animatedCache.setObject(AnimatedImageBox(decoded), forKey: key as NSString, cost: decoded.estimatedByteCost)
        }
        return decoded
    }

    public func loadSpriteSheet(from urlString: String, totalFrames: Int, frameDurationMs: Int) async -> DecodedAnimatedImage? {
        guard totalFrames > 1, !urlString.isEmpty else { return nil }
        let accountID = BackendProcess.shared.activeAccountID
        let socketPath = BackendProcess.shared.socketPath
        let generation = cacheGeneration
        let key = cacheKey(for: "\(urlString)#sprite#\(totalFrames)#\(frameDurationMs)", accountID: accountID, generation: generation, maxPixelSize: nil)
        if let existing = animatedCache.object(forKey: key as NSString) {
            return existing.value
        }
        if let task = inFlightAnimated[key] {
            let image = await task.value
            guard generation == cacheGeneration, accountID == BackendProcess.shared.activeAccountID else { return nil }
            return image
        }
        guard let url = URL(string: urlString),
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let rawKey = cacheKey(for: urlString, accountID: accountID, generation: generation, maxPixelSize: nil)
        let cachedRaw = rawDataCache.object(forKey: rawKey as NSString) as Data?
        let task = Task<DecodedAnimatedImage?, Never> {
            do {
                let data: Data
                if let cachedRaw {
                    data = cachedRaw
                } else if let fetched = try await Self.fetchData(from: url, accountID: accountID, socketPath: socketPath) {
                    data = fetched
                } else {
                    return nil
                }
                if cachedRaw == nil, data.count <= Self.maxCachedRawDataBytes,
                   generation == cacheGeneration, accountID == BackendProcess.shared.activeAccountID {
                    rawDataCache.setObject(data as NSData, forKey: rawKey as NSString, cost: data.count)
                }
                return await Task.detached(priority: .utility) {
                    AnimatedImageDecoder.decodeSpriteStrip(data: data, totalFrames: totalFrames, frameDurationMs: frameDurationMs)
                }.value
            } catch {
                return nil
            }
        }
        inFlightAnimated[key] = task
        let decoded = await task.value
        inFlightAnimated.removeValue(forKey: key)
        guard generation == cacheGeneration, accountID == BackendProcess.shared.activeAccountID else {
            return nil
        }
        if let decoded {
            animatedCache.setObject(AnimatedImageBox(decoded), forKey: key as NSString, cost: decoded.estimatedByteCost)
        }
        return decoded
    }

    private nonisolated static func fetchData(from url: URL, accountID: String?, socketPath: String?) async throws -> Data? {
        if ZaloMediaLoader.shared.isImportedFile(url) {
            return try ZaloMediaLoader.shared.importedImageData(url)
        } else if ZaloMediaLoader.shared.contains(url) {
            return try await ZaloMediaLoader.shared.data(from: url)
        } else if WhatsAppMediaLoader.accepts(url) {
            return try await WhatsAppMediaLoader.shared.data(from: url)
        } else if TelegramMediaLoader.accepts(url) {
            return try await TelegramMediaLoader.shared.data(from: url)
        } else if InstagramCDNLoader.isRegistered(url) {
            return try await InstagramCDNLoader.shared.data(from: url)
        } else if url.scheme?.lowercased() == "messengernative-giphy",
                  let socketPath {
            return try await BackendAPIClient(socketPath: socketPath, accountID: accountID).giphyPreview(id: url.lastPathComponent)
        } else if url.scheme?.lowercased() == "messengernative-media",
                  let attachmentID = Self.extractAttachmentID(from: url),
                  let socketPath {
            let variant = Self.extractAttachmentVariant(from: url)
            return try await BackendAPIClient(socketPath: socketPath, accountID: accountID).media(attachmentID: attachmentID, variant: variant)
        } else if let socketPath {
            return try await BackendAPIClient(socketPath: socketPath, accountID: accountID).media(url: url.absoluteString)
        }
        return nil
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
        for task in inFlightAnimated.values {
            task.cancel()
        }
        inFlight.removeAll()
        inFlightAnimated.removeAll()
        cache.removeAllObjects()
        animatedCache.removeAllObjects()
        rawDataCache.removeAllObjects()
    }
}
