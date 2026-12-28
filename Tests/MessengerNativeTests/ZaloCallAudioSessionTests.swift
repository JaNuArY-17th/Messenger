@preconcurrency import AVFoundation
import CoreGraphics
import CoreVideo
import Darwin
import Foundation
import Testing
@testable import MessengerNative

private struct UncheckedSendableTap: @unchecked Sendable {
    let block: AVAudioNodeTapBlock
}

struct ZaloCallAudioSessionTests {
    @Test
    @MainActor
    func captureTapRunsSafelyOffMainThreadAndDownmixesStereoToMono() async throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4))
        buffer.frameLength = 4
        let channels = try #require(buffer.floatChannelData)
        // Left: [0.2, 0.4, -0.6, 1.0], Right: [0.6, 0.0, 0.2, -1.0]
        // Expected mono average: [0.4, 0.2, -0.2, 0.0]
        let left: [Float] = [0.2, 0.4, -0.6, 1.0]
        let right: [Float] = [0.6, 0.0, 0.2, -1.0]
        for index in 0..<4 {
            channels[0][index] = left[index]
            channels[1][index] = right[index]
        }
        let audioTime = AVAudioTime(sampleTime: 0, atRate: 48_000)

        let result: ([Float], Double) = await withCheckedContinuation { continuation in
            let tap = UncheckedSendableTap(block: ZaloCallAudioSession.makeCaptureTap { samples, sampleRate in
                continuation.resume(returning: (samples, sampleRate))
            })
            // Invoke from a non-main queue mirroring AVFAudio's RealtimeMessenger.mServiceQueue.
            let realtimeQueue = DispatchQueue(label: "test.realtime.messenger.tap")
            realtimeQueue.async {
                tap.block(buffer, audioTime)
            }
        }

        #expect(result.1 == 48_000)
        #expect(result.0.count == 4)
        let expected: [Float] = [0.4, 0.2, -0.2, 0.0]
        for (actual, target) in zip(result.0, expected) {
            #expect(abs(actual - target) < 0.0001)
        }
    }

    @Test
    func dragGeometryClampsWithinWindowBoundsAndRespectsChatInsets() {
        let bounds = CGSize(width: 1200, height: 800)
        let card = CGSize(width: 286, height: 150)
        let chatBounds = CGRect(x: 340, y: 60, width: 860, height: 740)

        let topInset = ZaloCallCardDragGeometry.defaultTopInset(chatContentBounds: chatBounds)
        let trailingInset = ZaloCallCardDragGeometry.defaultTrailingInset(in: bounds, chatContentBounds: chatBounds)
        #expect(topInset == 72)
        #expect(trailingInset == 16)

        // Drag far off the top-left corner -> should clamp to margin (16, 16)
        let clampedTopLeft = ZaloCallCardDragGeometry.clampedOffset(
            CGSize(width: -2000, height: -500),
            in: bounds,
            card: card,
            chatContentBounds: chatBounds
        )
        // baseLeft = 1200 - 16 - 286 = 898 -> minX = 16 - 898 = -882; minY = 16 - 72 = -56
        #expect(clampedTopLeft.width == -882)
        #expect(clampedTopLeft.height == -56)

        // Drag far off the bottom-right corner -> should clamp to trailing/bottom margin
        let clampedBottomRight = ZaloCallCardDragGeometry.clampedOffset(
            CGSize(width: 500, height: 2000),
            in: bounds,
            card: card,
            chatContentBounds: chatBounds
        )
        // maxX = 0; maxY = 800 - 16 - 72 - 150 = 562
        #expect(clampedBottomRight.width == 0)
        #expect(clampedBottomRight.height == 562)
    }

    @Test
    func dragGeometryPixelAlignsOffsetsForDisplayScale() {
        let raw = CGSize(width: -12.34, height: 45.76)
        let retina = ZaloCallCardDragGeometry.pixelAligned(raw, scale: 2.0)
        #expect(retina.width == -12.5)
        #expect(retina.height == 46.0)

        let nonRetina = ZaloCallCardDragGeometry.pixelAligned(raw, scale: 1.0)
        #expect(nonRetina.width == -12.0)
        #expect(nonRetina.height == 46.0)
    }

    @Test
    func decodeNestedObjectHandlesDirectObjectAndJSONString() {
        let direct = ZaloCallValue.object(["callId": .string("123"), "status": .integer(0)])
        let parsedDirect = ZaloCallController.decodeNestedObject(direct)
        #expect(parsedDirect["callId"]?.text == "123")
        #expect(parsedDirect["status"]?.int == 0)

        let stringified = ZaloCallValue.string(#"{"callId":"456","callType":3}"#)
        let parsedString = ZaloCallController.decodeNestedObject(stringified)
        #expect(parsedString["callId"]?.text == "456")
        #expect(parsedString["callType"]?.int == 3)

        #expect(ZaloCallController.decodeNestedObject(.null).isEmpty)
        #expect(ZaloCallController.decodeNestedObject(nil).isEmpty)
    }

    @Test
    func videoCameraStopClearsDesiredStateSynchronously() {
        let codec = ZaloVideoCodec(onEncoded: { _, _ in }, onImage: { _ in })
        defer { codec.stop() }
        let camera = ZaloVideoCamera(codec: codec)
        #expect(!camera.isDesiredRunning)
        #expect(camera.isEncodingEnabled)
        camera.setEncodingEnabled(false)
        #expect(!camera.isEncodingEnabled)
        camera.stop()
        #expect(!camera.isDesiredRunning)
    }

    @Test
    func videoCameraBuildsLocalPreviewFrameFromPixelBuffer() throws {
        let codec = ZaloVideoCodec(onEncoded: { _, _ in }, onImage: { _ in })
        defer { codec.stop() }
        let camera = ZaloVideoCamera(codec: codec)
        var pixel: CVPixelBuffer?
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess)
        let buffer = try #require(pixel)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            memset(base, 140, CVPixelBufferGetDataSize(buffer))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let preview = try #require(camera.makePreviewFrame(from: buffer))
        #expect(preview.image.width == 320)
        #expect(preview.image.height == 240)
    }

    @Test
    func udpTransportReusesReceiveBufferAcrossDistinctPackets() async throws {
        let first = Data(repeating: 0xAA, count: 512)
        let second = Data([0x01, 0x02, 0x03])
        let (stream, continuation) = AsyncStream<Data>.makeStream()

        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        #expect(sock >= 0)
        defer { Darwin.close(sock) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindResult == 0)
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(sock, $0, &addrLen)
            }
        }
        let senderPeer = try #require(ZaloRelayAddress("127.0.0.1:\(UInt16(bigEndian: addr.sin_port))"))
        let transport = try ZaloCallUDPTransport(peers: [senderPeer]) { data, _ in
            continuation.yield(data)
        }
        defer { transport.close(); continuation.finish() }

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = transport.localPort.bigEndian
        dest.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        for packet in [first, second] {
            let written = withUnsafePointer(to: &dest) { destPtr in
                destPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    packet.withUnsafeBytes { bytes in
                        sendto(sock, bytes.baseAddress, bytes.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            #expect(written == packet.count)
        }

        let received: [Data] = await withTaskGroup(of: [Data].self) { group in
            group.addTask {
                var items: [Data] = []
                for await packet in stream {
                    items.append(packet)
                    if items.count == 2 { break }
                }
                return items
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(3))
                return []
            }
            let result = await group.next() ?? []
            group.cancelAll()
            return result
        }
        #expect(received.count == 2)
        #expect(received.contains(first))
        #expect(received.contains(second))
    }
}
