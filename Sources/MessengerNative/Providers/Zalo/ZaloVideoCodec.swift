@preconcurrency import AVFoundation
@preconcurrency import VideoToolbox
import CoreImage
import Foundation

/// VideoToolbox H.264 conversion. All codec state stays on the serial queue.
final class ZaloVideoCodec: @unchecked Sendable {
    private let queue = DispatchQueue(label: "zalo.call.video.codec")
    private let onEncoded: @Sendable (Data, Bool) -> Void
    private let onImage: @Sendable (ZaloVideoFrame) -> Void
    private let context = CIContext()
    private var encoder: VTCompressionSession?
    private var decoder: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var sps = Data()
    private var pps = Data()
    private var stopped = false
    private var frameIndex: Int64 = 0

    init(onEncoded: @escaping @Sendable (Data, Bool) -> Void,
         onImage: @escaping @Sendable (ZaloVideoFrame) -> Void) {
        self.onEncoded = onEncoded
        self.onImage = onImage
    }

    func encode(_ buffer: CVPixelBuffer) {
        let retained = ZaloPixelBuffer(buffer)
        queue.async {
            guard !self.stopped else { return }
            let pixel = retained.value
            if self.encoder == nil {
                var session: VTCompressionSession?
                let status = VTCompressionSessionCreate(allocator: kCFAllocatorDefault,
                    width: Int32(CVPixelBufferGetWidth(pixel)), height: Int32(CVPixelBufferGetHeight(pixel)),
                    codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                    imageBufferAttributes: nil, compressedDataAllocator: nil,
                    outputCallback: nil, refcon: nil, compressionSessionOut: &session)
                guard status == noErr, let session else { return }
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel,
                                     value: kVTProfileLevel_H264_Baseline_AutoLevel)
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 15 as CFNumber)
                VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 30 as CFNumber)
                VTCompressionSessionPrepareToEncodeFrames(session)
                self.encoder = session
            }
            guard let encoder = self.encoder else { return }
            let time = CMTime(value: self.frameIndex, timescale: 15)
            self.frameIndex += 1
            VTCompressionSessionEncodeFrame(encoder, imageBuffer: pixel, presentationTimeStamp: time,
                duration: CMTime(value: 1, timescale: 15), frameProperties: nil, infoFlagsOut: nil) { status, _, sample in
                    guard status == noErr, let sample, CMSampleBufferDataIsReady(sample) else { return }
                    self.output(sample)
                }
        }
    }

    private func output(_ sample: CMSampleBuffer) {
        guard let desc = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let keyframe = (attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool) != true
        var annex = Data()
        if keyframe {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: 0,
                parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            for index in 0..<count {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: index,
                    parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let ptr, size > 0 {
                    annex.append(contentsOf: [0, 0, 0, 1]); annex.append(ptr, count: size)
                }
            }
        }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0, length <= 4 * 1024 * 1024 else { return }
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: &bytes) == noErr else { return }
        var offset = 0
        while offset + 4 <= length {
            let size = bytes[offset..<offset + 4].reduce(0) { ($0 << 8) | Int($1) }
            offset += 4
            guard size > 0, size <= length - offset else { return }
            annex.append(contentsOf: [0, 0, 0, 1]); annex.append(contentsOf: bytes[offset..<offset + size])
            offset += size
        }
        if !annex.isEmpty { onEncoded(annex, keyframe) }
    }

    func decode(_ annex: Data) {
        queue.async {
            guard !self.stopped else { return }
            let nals = Self.nalUnits(annex)
            var changed = false
            var pictures: [Data] = []
            for nal in nals {
                guard let first = nal.first else { continue }
                switch first & 31 {
                case 7: if self.sps != nal { self.sps = nal; changed = true }
                case 8: if self.pps != nal { self.pps = nal; changed = true }
                case 1...5: pictures.append(nal)
                default: break
                }
            }
            if changed { self.resetDecoder() }
            guard !pictures.isEmpty, !self.sps.isEmpty, !self.pps.isEmpty else { return }
            if self.decoder == nil, !self.makeDecoder() { return }
            guard let decoder = self.decoder, let format = self.format else { return }
            var avcc = Data()
            for nal in pictures {
                var size = UInt32(nal.count).bigEndian
                withUnsafeBytes(of: &size) { avcc.append(contentsOf: $0) }
                avcc.append(nal)
            }
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                blockLength: avcc.count, blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: avcc.count, flags: 0, blockBufferOut: &block) == noErr, let block else { return }
            let copied = avcc.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                offsetIntoDestination: 0, dataLength: $0.count) }
            guard copied == noErr else { return }
            var sample: CMSampleBuffer?
            var size = avcc.count
            guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return }
            var flags = VTDecodeInfoFlags()
            VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: &flags) { status, _, pixel, _, _ in
                guard status == noErr, let pixel else { return }
                let image = CIImage(cvPixelBuffer: pixel)
                if let cg = self.context.createCGImage(image, from: image.extent) { self.onImage(ZaloVideoFrame(cg)) }
            }
        }
    }

    private func makeDecoder() -> Bool {
        let status = sps.withUnsafeBytes { sp in
            pps.withUnsafeBytes { pp in
                let pointers: [UnsafePointer<UInt8>] = [sp.bindMemory(to: UInt8.self).baseAddress!, pp.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sp.count, pp.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault,
                    parameterSetCount: 2, parameterSetPointers: pointers, parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard status == noErr, let format else { return false }
        let result = VTDecompressionSessionCreate(allocator: kCFAllocatorDefault, formatDescription: format,
            decoderSpecification: nil, imageBufferAttributes: nil, outputCallback: nil, decompressionSessionOut: &decoder)
        return result == noErr && decoder != nil
    }

    private func resetDecoder() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil; format = nil
    }

    func stop() {
        queue.sync {
            stopped = true
            if let encoder { VTCompressionSessionInvalidate(encoder) }
            encoder = nil
            resetDecoder()
        }
    }

    static func nalUnits(_ data: Data) -> [Data] {
        let b = [UInt8](data)
        var starts: [(Int, Int)] = []
        var i = 0
        while i + 2 < b.count {
            if b[i] == 0 && b[i + 1] == 0 {
                if i + 3 < b.count && b[i + 2] == 0 && b[i + 3] == 1 {
                    starts.append((i, i + 4)); i += 4; continue
                }
                if b[i + 2] == 1 { starts.append((i, i + 3)); i += 3; continue }
            }
            i += 1
        }
        return starts.indices.compactMap { index in
            let end = index + 1 < starts.count ? starts[index + 1].0 : b.count
            let start = starts[index].1
            return start < end ? Data(b[start..<end]) : nil
        }
    }
}

private final class ZaloPixelBuffer: @unchecked Sendable {
    let value: CVPixelBuffer
    init(_ value: CVPixelBuffer) { self.value = value }
}

final class ZaloVideoFrame: @unchecked Sendable {
    let image: CGImage
    init(_ image: CGImage) { self.image = image }
}
