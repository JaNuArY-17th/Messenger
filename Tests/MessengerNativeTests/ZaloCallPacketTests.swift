import Foundation
import Testing
@testable import MessengerNative

struct ZaloCallPacketTests {
    @Test func groupPacketsCarryRelayHeadersAndRTPMetadata() throws {
        let initPacket = try #require(ZaloCallPackets.groupInit(sender: 1, call: 2, group: 3, session: "x"))
        #expect(Array(initPacket.suffix(17)) == [2, 0, 0, 0, 3, 0, 0, 0, 1, 0, 120, 4, 0, 0, 3, 1, 1])
        let audio = try #require(ZaloCallPackets.groupRTP(payloadType: 112, marker: false, sequence: 7,
            timestamp: 8, source: 9, picture: 10, video: false, payload: Data([42])))
        #expect(Array(audio[12..<16]) == [0xBE, 0xDE, 0, 3])
        #expect(ZaloCallPackets.rtpPayload(audio) == Data([42]))
        #expect(ZaloCallPackets.rtpMetadata(audio)?.source == 9)
        let video = try #require(ZaloCallPackets.groupRTP(payloadType: 98, marker: true, sequence: 7,
            timestamp: 8, source: 9, picture: 10, video: true, payload: Data([43])))
        #expect(Array(video[12..<16]) == [0xBE, 0xDE, 0, 5])
        #expect(ZaloCallPackets.rtpPayload(video) == Data([43]))
        #expect(ZaloCallPackets.groupSubscribe(sender: 1, token: 2, sequence: 3, users: Array(0..<40)).count == 23 + 1 + 32 * 5)
    }
    @Test func directInitUsesLittleEndianAndUTF8Length() throws {
        let packet = try #require(ZaloCallPackets.directInit(caller: true, sender: 0x11223344,
            partner: 0x55667788, call: 0x01020304, session: "é"))
        #expect(Array(packet.prefix(2)) == [1, 0x7E])
        #expect(Array(packet[10..<21]) == [0x44, 0x33, 0x22, 0x11, 0, 0, 0, 0, 11, 0, 2])
        #expect(Array(packet.suffix(12)) == [4, 3, 2, 1, 0x88, 0x77, 0x66, 0x55, 2, 0, 0xC3, 0xA9])
    }

    @Test func rtpHandlesRelayExtensionsAndPadding() throws {
        let packet = try #require(ZaloCallPackets.rtp(payloadType: 112, marker: true,
            sequence: 0x1234, timestamp: 0x01020304, source: 0x11223344, payload: Data([9, 8])))
        #expect(Array(packet.prefix(12)) == [0x80, 0xF0, 0x12, 0x34, 1, 2, 3, 4, 0x11, 0x22, 0x33, 0x44])
        #expect(ZaloCallPackets.rtpPayload(Data([4]) + packet) == Data([9, 8]))
        var extended = packet
        extended[0] = 0xB0
        extended.insert(contentsOf: [0xBE, 0xDE, 0, 1, 1, 2, 3, 4], at: 12)
        extended.append(contentsOf: [0, 2])
        #expect(ZaloCallPackets.rtpPayload(extended) == Data([9, 8]))
        #expect(ZaloCallPackets.rtpPayload(Data(extended.dropLast(5))) == nil)
        #expect(ZaloCallPackets.rtpPayload(Data([0x7F, 0])) == nil)
    }

    @Test func rejectsOversizedSessionAndInvalidPayloadType() {
        #expect(ZaloCallPackets.directInit(caller: false, sender: 1, partner: 2, call: 3,
            session: String(repeating: "a", count: 65536)) == nil)
        #expect(ZaloCallPackets.rtp(payloadType: 128, marker: false, sequence: 0,
            timestamp: 0, source: 0, payload: Data([1])) == nil)
    }
}

struct ZaloOpusCodecTests {
    @Test func encodesAndDecodesAudioWithoutHardware() throws {
        let codec = try #require(ZaloOpusCodec())
        let samples = (0..<320).map { sin(Float($0) * 0.12) * 0.2 }
        #expect(codec.encode([0]) == nil)
        #expect(codec.decode(Data()) == nil)
        var decoded: [Float] = []
        for _ in 0..<5 {
            let packet = try #require(codec.encode(samples))
            decoded += try #require(codec.decode(packet))
        }
        #expect(decoded.count >= 1200)
        #expect(decoded.contains { abs($0) > 0.01 })
    }
}

import CoreVideo

struct ZaloVideoCodecTests {
    @Test func fragmentsReassembleAndRejectMissingPackets() {
        let bytes = Data([0, 0, 0, 1, 0x65]) + Data(repeating: 42, count: 4000)
        let parts = ZaloVideoPackets.fragments(bytes, keyframe: true, limit: 1200)
        #expect(parts.count > 1)
        #expect(parts.allSatisfy { $0.0 == 98 && $0.1.count <= 1200 })
        var assembler = ZaloVideoAssembler()
        var result: Data?
        for (index, part) in parts.enumerated() {
            result = assembler.push(part.1, sequence: UInt16(index))
        }
        #expect(result == bytes)
        var broken = ZaloVideoAssembler()
        _ = broken.push(parts[0].1, sequence: 0)
        #expect(broken.push(parts[1].1, sequence: 2) == nil)
    }

    @Test func videoToolboxRoundTrip() async throws {
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        let decoder = ZaloVideoCodec(onEncoded: { _, _ in }, onImage: { _ in continuation.yield(true) })
        let encoder = ZaloVideoCodec(onEncoded: { data, _ in decoder.decode(data) }, onImage: { _ in })
        defer { encoder.stop(); decoder.stop(); continuation.finish() }
        var pixel: CVPixelBuffer?
        #expect(CVPixelBufferCreate(kCFAllocatorDefault, 320, 240, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess)
        let frame = try #require(pixel)
        CVPixelBufferLockBaseAddress(frame, [])
        if let base = CVPixelBufferGetBaseAddress(frame) {
            memset(base, 90, CVPixelBufferGetDataSize(frame))
        }
        CVPixelBufferUnlockBaseAddress(frame, [])
        encoder.encode(frame)
        let decoded = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await value in stream { return value }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(decoded)
    }
}
