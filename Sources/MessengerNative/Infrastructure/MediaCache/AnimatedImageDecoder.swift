import CoreGraphics
import Foundation
import ImageIO

public struct DecodedAnimatedImage: Sendable {
    public let frames: [CGImage]
    public let delays: [TimeInterval]
    public let size: CGSize

    public var frameCount: Int { frames.count }

    public var estimatedByteCost: Int {
        frames.reduce(0) { partial, frame in
            partial + max(1, frame.bytesPerRow * frame.height)
        }
    }

    public init(frames: [CGImage], delays: [TimeInterval]) {
        self.frames = frames
        self.delays = delays
        if let first = frames.first {
            self.size = CGSize(width: first.width, height: first.height)
        } else {
            self.size = .zero
        }
    }
}

public enum AnimatedImageDecoder {
    public static let maxFrameCount = 120
    public static let defaultFrameDelay: TimeInterval = 0.1
    public static let minimumFrameDelay: TimeInterval = 0.02

    public static func decodeSpriteStrip(data: Data, totalFrames: Int, frameDurationMs: Int) -> DecodedAnimatedImage? {
        guard !data.isEmpty,
              totalFrames > 1,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let count = min(totalFrames, maxFrameCount)
        let frameWidth = sheet.width / totalFrames
        let frameHeight = sheet.height
        guard frameWidth > 0, frameHeight > 0 else { return nil }
        let delay = max(minimumFrameDelay, TimeInterval(frameDurationMs > 0 ? frameDurationMs : 250) / 1000.0)
        var frames: [CGImage] = []
        var delays: [TimeInterval] = []
        frames.reserveCapacity(count)
        delays.reserveCapacity(count)
        for index in 0..<count {
            let rect = CGRect(x: index * frameWidth, y: 0, width: frameWidth, height: frameHeight)
            if let cropped = sheet.cropping(to: rect) {
                frames.append(cropped)
                delays.append(delay)
            }
        }
        guard frames.count > 1 else { return nil }
        return DecodedAnimatedImage(frames: frames, delays: delays)
    }

    public static func decode(data: Data, maxPixelSize: CGFloat?) -> DecodedAnimatedImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let totalCount = CGImageSourceGetCount(source)
        guard totalCount > 1 else {
            return nil
        }

        let frameLimit = min(totalCount, maxFrameCount)
        var frames: [CGImage] = []
        var delays: [TimeInterval] = []
        frames.reserveCapacity(frameLimit)
        delays.reserveCapacity(frameLimit)

        let thumbnailOptions: CFDictionary?
        if let maxPixelSize, maxPixelSize > 0 {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(ceil(maxPixelSize))
            ]
            thumbnailOptions = options as CFDictionary
        } else {
            thumbnailOptions = nil
        }
        let fullOptions = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary

        for index in 0..<frameLimit {
            let image: CGImage?
            if let thumbnailOptions {
                image = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions)
            } else {
                image = CGImageSourceCreateImageAtIndex(source, index, fullOptions)
            }
            guard let image else { continue }
            frames.append(image)
            delays.append(frameDelay(for: source, at: index))
        }

        guard frames.count > 1 else {
            return nil
        }
        return DecodedAnimatedImage(frames: frames, delays: delays)
    }

    public static func frameDelay(for source: CGImageSource, at index: Int) -> TimeInterval {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            return defaultFrameDelay
        }

        let candidates: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime)
        ]

        for (dictKey, unclampedKey, clampedKey) in candidates {
            guard let dict = properties[dictKey] as? [CFString: Any] else { continue }
            if let value = doubleValue(dict[unclampedKey]), value > 0 {
                return max(minimumFrameDelay, value)
            }
            if let value = doubleValue(dict[clampedKey]), value > 0 {
                return max(minimumFrameDelay, value)
            }
            if doubleValue(dict[unclampedKey]) == 0 || doubleValue(dict[clampedKey]) == 0 {
                return minimumFrameDelay
            }
        }

        return defaultFrameDelay
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        switch raw {
        case let value as Double:
            return value
        case let value as NSNumber:
            return value.doubleValue
        default:
            return nil
        }
    }
}
