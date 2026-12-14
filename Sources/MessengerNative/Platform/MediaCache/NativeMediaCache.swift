import AppKit
import Foundation
import ImageIO

@MainActor
public final class NativeMediaCache {
    public static let shared = NativeMediaCache()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private let session: URLSession

    private init() {
        cache.countLimit = 250
        cache.totalCostLimit = 80 * 1024 * 1024 // 80 MB
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.urlCache = URLCache(memoryCapacity: 24 * 1024 * 1024, diskCapacity: 100 * 1024 * 1024)
        self.session = URLSession(configuration: config)
    }

    public func updateCookies(_ cookies: [HTTPCookie]) {
        for cookie in cookies {
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    private func cacheKey(for urlString: String, maxPixelSize: CGFloat?) -> String {
        if let maxPixelSize {
            return "\(urlString)#px\(Int(maxPixelSize))"
        }
        return urlString
    }

    public func cachedImage(for urlString: String, maxPixelSize: CGFloat? = nil) -> NSImage? {
        cache.object(forKey: cacheKey(for: urlString, maxPixelSize: maxPixelSize) as NSString)
    }

    public func loadImage(from urlString: String, maxPixelSize: CGFloat? = nil) async -> NSImage? {
        let key = cacheKey(for: urlString, maxPixelSize: maxPixelSize)
        if let existing = cache.object(forKey: key as NSString) {
            return existing
        }
        if let task = inFlight[key] {
            return await task.value
        }

        // Fast-path for decrypted E2EE images converted from WebKit blob: URLs to data: URLs
        if urlString.hasPrefix("data:") {
            let task = Task<NSImage?, Never>.detached(priority: .userInitiated) {
                guard let commaIdx = urlString.firstIndex(of: ",") else { return nil }
                let header = urlString[..<commaIdx]
                let payload = String(urlString[urlString.index(after: commaIdx)...])
                let rawData: Data?
                if header.contains(";base64") {
                    rawData = Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
                } else {
                    rawData = payload.removingPercentEncoding?.data(using: .utf8)
                }
                guard let rawData else { return nil }
                return Self.decodeImage(from: rawData, maxPixelSize: maxPixelSize)
            }
            inFlight[key] = task
            let image = await task.value
            inFlight.removeValue(forKey: key)
            if let image {
                cache.setObject(image, forKey: key as NSString, cost: Self.estimatedCost(of: image))
            }
            return image
        }

        guard let url = URL(string: urlString) else { return nil }

        let sessionRef = self.session
        let task = Task<NSImage?, Never>.detached(priority: .userInitiated) {
            do {
                var request = URLRequest(url: url)
                request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await sessionRef.data(for: request)
                return Self.decodeImage(from: data, maxPixelSize: maxPixelSize)
            } catch {
                return nil
            }
        }
        inFlight[key] = task
        let image = await task.value
        inFlight.removeValue(forKey: key)

        if let image {
            cache.setObject(image, forKey: key as NSString, cost: Self.estimatedCost(of: image))
        }
        return image
    }

    private nonisolated static func decodeImage(from data: Data, maxPixelSize: CGFloat?) -> NSImage? {
        if let maxPixelSize, maxPixelSize > 0,
           let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixelSize))
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
        return NSImage(data: data)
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
        cache.removeAllObjects()
    }
}
