import AVFoundation
import AudioToolbox
import Foundation

/// Stateful 20 ms mono Opus conversion. Use from a single serial audio queue.
final class ZaloOpusCodec {
    static let sampleRate = 16_000.0
    static let frameSamples = 320
    private let pcm: AVAudioFormat
    private let opus: AVAudioFormat
    private let encoder: AVAudioConverter
    private let decoder: AVAudioConverter

    init?() {
        guard let pcm = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1),
              let opus = AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatOpus,
                  AVSampleRateKey: Self.sampleRate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 24_000]),
              let encoder = AVAudioConverter(from: pcm, to: opus),
              let decoder = AVAudioConverter(from: opus, to: pcm) else { return nil }
        self.pcm = pcm
        self.opus = opus
        self.encoder = encoder
        self.decoder = decoder
    }

    func encode(_ samples: [Float]) -> Data? {
        guard samples.count == Self.frameSamples,
              let input = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = input.floatChannelData?[0] else { return nil }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        let output = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: 4096)
        var supplied = false
        var error: NSError?
        let status = encoder.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, error == nil, output.byteLength > 0, output.packetCount == 1 else { return nil }
        return Data(bytes: output.data, count: Int(output.byteLength))
    }

    func decode(_ packet: Data) -> [Float]? {
        guard !packet.isEmpty, packet.count <= 4096 else { return nil }
        let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: 4096)
        packet.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        input.packetDescriptions?.pointee = AudioStreamPacketDescription(mStartOffset: 0,
            mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
        guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 1920) else { return nil }
        var supplied = false
        var error: NSError?
        let status = decoder.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .noDataNow; return nil }
            supplied = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, error == nil, output.frameLength > 0,
              let channel = output.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
