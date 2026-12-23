import AppKit
import CoreGraphics
import Foundation
import ImageIO

struct MetaEmojiSheetMap: Decodable, Sendable {
    let cellSize: Int
    let imageSize: Int
    let padding: Int
    let columns: Int
    let rows: Int
    let entries: [String: [Int]]
}

/// Thread-safe loader and cropper for the bundled Meta/Facebook emoji sprite sheet.
/// Keeps all underlying message data as standard Unicode strings while rendering
/// Meta artwork with automatic fallback to `Apple Color Emoji` for unmapped code points.
final class MetaEmojiStore: @unchecked Sendable {
    static let shared = MetaEmojiStore()

    private let lock = NSLock()
    private var didLoad = false
    private var sheetMap: MetaEmojiSheetMap?
    private var spriteSheet: CGImage?
    private let imageCache = NSCache<NSString, NSImage>()

    private init() {
        imageCache.countLimit = 1024
    }

    /// Preloads the sprite sheet map and image off the main thread.
    static func preloadInBackground() {
        Task.detached(priority: .utility) {
            _ = MetaEmojiStore.shared.ensureLoaded()
        }
    }

    /// Normalized candidate keys for looking up an emoji string in `emoji_facebook_map.json`.
    static func lookupKeys(for emoji: String) -> [String] {
        let scalars = emoji.unicodeScalars
        guard !scalars.isEmpty else { return [] }
        let full = scalars.map { String(format: "%04x", $0.value) }.joined(separator: "-")
        let stripped = scalars
            .filter { $0.value != 0xFE0F }
            .map { String(format: "%04x", $0.value) }
            .joined(separator: "-")
        if stripped.isEmpty || stripped == full {
            return [full]
        }
        return [full, stripped]
    }

    /// Returns the sheet coordinate `[sheetX, sheetY]` if present in the Meta emoji map.
    func coordinate(for emoji: String) -> (x: Int, y: Int)? {
        guard !emoji.isEmpty else { return nil }
        guard let map = ensureLoaded().map else { return nil }
        for key in Self.lookupKeys(for: emoji) {
            if let pair = map.entries[key], pair.count == 2 {
                return (pair[0], pair[1])
            }
        }
        return nil
    }

    /// Fast reject for ordinary ASCII, Latin Extended, and Vietnamese characters
    /// before touching the store lock or lookup dictionary.
    static func mightBeEmoji(_ ch: Character) -> Bool {
        var hasPotentialEmoji = false
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if v < 0x00A0 || (v >= 0x00C0 && v <= 0x024F) || (v >= 0x1E00 && v <= 0x1EFF) {
                continue
            }
            if scalar.properties.isEmojiPresentation || scalar.properties.isEmoji {
                hasPotentialEmoji = true
                break
            }
        }
        return hasPotentialEmoji
    }

    /// Fast membership test for whether a grapheme cluster has a bundled Meta emoji image.
    func hasImage(for emoji: String) -> Bool {
        guard let first = emoji.first, Self.mightBeEmoji(first) else { return false }
        return coordinate(for: emoji) != nil
    }

    /// Returns a cached cropped `NSImage` for the given emoji, or `nil` to trigger system fallback.
    func image(for emoji: String) -> NSImage? {
        guard !emoji.isEmpty else { return nil }
        let loaded = ensureLoaded()
        guard let map = loaded.map, let sheet = loaded.sheet else { return nil }

        var matchedKey: String?
        var coord: (x: Int, y: Int)?
        for key in Self.lookupKeys(for: emoji) {
            if let pair = map.entries[key], pair.count == 2 {
                matchedKey = key
                coord = (pair[0], pair[1])
                break
            }
        }
        guard let key = matchedKey, let coord else { return nil }

        if let cached = imageCache.object(forKey: key as NSString) {
            return cached
        }

        let rect = CGRect(
            x: coord.x * map.cellSize + map.padding,
            y: coord.y * map.cellSize + map.padding,
            width: map.imageSize,
            height: map.imageSize
        )
        guard rect.maxX <= CGFloat(sheet.width),
              rect.maxY <= CGFloat(sheet.height),
              let cropped = sheet.cropping(to: rect) else {
            return nil
        }

        let image = NSImage(cgImage: cropped, size: NSSize(width: map.imageSize, height: map.imageSize))
        imageCache.setObject(image, forKey: key as NSString)
        return image
    }

    /// Convenience for tests and diagnostics.
    var loadedEntryCount: Int {
        ensureLoaded().map?.entries.count ?? 0
    }

    @discardableResult
    private func ensureLoaded() -> (map: MetaEmojiSheetMap?, sheet: CGImage?) {
        lock.lock()
        defer { lock.unlock() }
        if didLoad {
            return (sheetMap, spriteSheet)
        }
        didLoad = true

        guard let mapURL = Bundle.module.url(
            forResource: "emoji_facebook_map",
            withExtension: "json",
            subdirectory: "Emoji"
        ),
        let mapData = try? Data(contentsOf: mapURL),
        let decoded = try? JSONDecoder().decode(MetaEmojiSheetMap.self, from: mapData) else {
            return (nil, nil)
        }
        sheetMap = decoded

        let sheetURL =
            Bundle.module.url(forResource: "sheet_facebook_64", withExtension: "webp", subdirectory: "Emoji")
            ?? Bundle.module.url(forResource: "sheet_facebook_64", withExtension: "png", subdirectory: "Emoji")

        if let sheetURL,
           let source = CGImageSourceCreateWithURL(sheetURL as CFURL, nil),
           let raw = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            // Flatten the WebP image once into an uncompressed RGBA bitmap so
            // subsequent `cropping(to:)` calls are O(1) instead of re-decoding WebP.
            let width = raw.width
            let height = raw.height
            if let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))
                spriteSheet = ctx.makeImage()
            } else {
                spriteSheet = raw
            }
        }

        return (sheetMap, spriteSheet)
    }
}
