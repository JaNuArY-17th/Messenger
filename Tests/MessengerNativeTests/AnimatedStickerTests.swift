import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import MessengerNative

final class AnimatedStickerTests: XCTestCase {
    func testDecodesMultiFrameAnimatedGIFWithDelays() throws {
        let data = try makeTestGIF(frameCount: 3, width: 64, height: 64, delay: 0.08)
        let decoded = try XCTUnwrap(AnimatedImageDecoder.decode(data: data, maxPixelSize: nil))
        XCTAssertEqual(decoded.frameCount, 3)
        XCTAssertEqual(decoded.size, CGSize(width: 64, height: 64))
        XCTAssertEqual(decoded.delays.count, 3)
        for delay in decoded.delays {
            XCTAssertEqual(delay, 0.08, accuracy: 0.015)
        }
        XCTAssertGreaterThan(decoded.estimatedByteCost, 0)
    }

    func testStaticSingleFrameImageReturnsNil() throws {
        let data = try makeTestGIF(frameCount: 1, width: 32, height: 32, delay: 0.1)
        XCTAssertNil(AnimatedImageDecoder.decode(data: data, maxPixelSize: nil))
    }

    func testEmptyOrCorruptDataReturnsNil() {
        XCTAssertNil(AnimatedImageDecoder.decode(data: Data(), maxPixelSize: nil))
        XCTAssertNil(AnimatedImageDecoder.decode(data: Data("not-an-image".utf8), maxPixelSize: nil))
    }

    func testZeroFrameDelayClampsToMinimum() throws {
        let data = try makeTestGIF(frameCount: 2, width: 16, height: 16, delay: 0.0)
        let decoded = try XCTUnwrap(AnimatedImageDecoder.decode(data: data, maxPixelSize: nil))
        XCTAssertEqual(decoded.frameCount, 2)
        for delay in decoded.delays {
            XCTAssertGreaterThanOrEqual(delay, AnimatedImageDecoder.minimumFrameDelay)
        }
    }

    func testMaxPixelSizeDownscalesFrames() throws {
        let data = try makeTestGIF(frameCount: 2, width: 120, height: 60, delay: 0.1)
        let decoded = try XCTUnwrap(AnimatedImageDecoder.decode(data: data, maxPixelSize: 40))
        XCTAssertEqual(decoded.frameCount, 2)
        XCTAssertLessThanOrEqual(decoded.size.width, 40)
        XCTAssertLessThanOrEqual(decoded.size.height, 40)
    }

    private func makeTestGIF(frameCount: Int, width: Int, height: Int, delay: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else {
            throw XCTSkip("GIF destination unavailable")
        }
        let fileProperties = [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary
        CGImageDestinationSetProperties(destination, fileProperties)

        let colors: [(UInt8, UInt8, UInt8, UInt8)] = [
            (255, 0, 0, 255),
            (0, 255, 0, 255),
            (0, 0, 255, 255)
        ]

        for index in 0..<frameCount {
            let color = colors[index % colors.count]
            let image = try makeSolidCGImage(width: width, height: height, rgba: color)
            let frameProperties = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay
                ]
            ] as CFDictionary
            CGImageDestinationAddImage(destination, image, frameProperties)
        }

        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func makeSolidCGImage(width: Int, height: Int, rgba: (UInt8, UInt8, UInt8, UInt8)) throws -> CGImage {
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        for i in stride(from: 0, to: buffer.count, by: 4) {
            buffer[i] = rgba.0
            buffer[i + 1] = rgba.1
            buffer[i + 2] = rgba.2
            buffer[i + 3] = rgba.3
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(buffer) as CFData))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        return try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }
}
