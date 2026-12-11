import AppKit
import Foundation

@MainActor
public final class NativeMediaCache {
    public static let shared = NativeMediaCache()

    private let cache = NSCache<NSString, NSImage>()
    private var inFlight: [String: Task<NSImage?, Never>] = [:]
    private let session: URLSession

    private init() {
        cache.countLimit = 200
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

    public func cachedImage(for urlString: String) -> NSImage? {
        cache.object(forKey: urlString as NSString)
    }

    public func loadImage(from urlString: String) async -> NSImage? {
        if let existing = cache.object(forKey: urlString as NSString) {
            return existing
        }
        if let task = inFlight[urlString] {
            return await task.value
        }
        guard let url = URL(string: urlString) else { return nil }

        let sessionRef = self.session
        let task = Task<NSImage?, Never> {
            do {
                var request = URLRequest(url: url)
                request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await sessionRef.data(for: request)
                return NSImage(data: data)
            } catch {
                return nil
            }
        }
        inFlight[urlString] = task
        let image = await task.value
        inFlight.removeValue(forKey: urlString)

        if let image {
            cache.setObject(image, forKey: urlString as NSString)
        }
        return image
    }

    public func clear() {
        cache.removeAllObjects()
    }
}
