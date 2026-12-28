@preconcurrency import AVFoundation
import CoreImage
import Foundation
import QuartzCore

/// Capture runs on its own queue so starting a device never blocks the UI.
final class ZaloVideoCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private static let previewFrameInterval: CFTimeInterval = 1.0 / 20.0

    private let queue = DispatchQueue(label: "zalo.call.camera")
    private let lock = NSLock()
    private let session = AVCaptureSession()
    private let codec: ZaloVideoCodec
    private let onPreview: (@Sendable (ZaloVideoFrame) -> Void)?
    private let previewContext = CIContext(options: [.cacheIntermediates: false])
    private var lastPreviewTimestamp: CFTimeInterval = 0
    private var configured = false
    private var wantRunning = false
    private var encodingEnabled = true

    init(codec: ZaloVideoCodec, onPreview: (@Sendable (ZaloVideoFrame) -> Void)? = nil) {
        self.codec = codec
        self.onPreview = onPreview
    }

    var isDesiredRunning: Bool { lock.withLock { wantRunning } }
    var isEncodingEnabled: Bool { lock.withLock { encodingEnabled } }

    func setEncodingEnabled(_ enabled: Bool) {
        lock.withLock { encodingEnabled = enabled }
    }

    func makePreviewFrame(from pixel: CVPixelBuffer) -> ZaloVideoFrame? {
        let image = CIImage(cvPixelBuffer: pixel)
        guard let cg = previewContext.createCGImage(image, from: image.extent) else { return nil }
        return ZaloVideoFrame(cg)
    }

    @MainActor
    func start() async throws {
        lock.withLock { wantRunning = true }
        let allowed = await AVCaptureDevice.requestAccess(for: .video)
        guard allowed else {
            lock.withLock { wantRunning = false }
            throw ZaloCallAudioError.unavailable
        }
        guard lock.withLock({ wantRunning }) else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    guard self.lock.withLock({ self.wantRunning }) else {
                        continuation.resume()
                        return
                    }
                    if !self.configured {
                        let device = try ZaloCallDevices.selectedCamera()
                        let input = try AVCaptureDeviceInput(device: device)
                        let output = AVCaptureVideoDataOutput()
                        output.alwaysDiscardsLateVideoFrames = true
                        output.setSampleBufferDelegate(self, queue: self.queue)
                        self.session.beginConfiguration()
                        self.session.sessionPreset = .vga640x480
                        guard self.session.canAddInput(input), self.session.canAddOutput(output) else {
                            self.session.commitConfiguration()
                            throw ZaloCallAudioError.unavailable
                        }
                        self.session.addInput(input)
                        self.session.addOutput(output)
                        self.session.commitConfiguration()
                        self.configured = true
                    }
                    guard self.lock.withLock({ self.wantRunning }) else {
                        continuation.resume()
                        return
                    }
                    if !self.session.isRunning { self.session.startRunning() }
                    continuation.resume()
                } catch {
                    self.lock.withLock { self.wantRunning = false }
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func stop() {
        lock.withLock { wantRunning = false }
        queue.async {
            self.lastPreviewTimestamp = 0
            guard !self.lock.withLock({ self.wantRunning }) else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard lock.withLock({ wantRunning }),
              let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if lock.withLock({ encodingEnabled }) {
            codec.encode(pixel)
        }
        if let onPreview {
            let now = CACurrentMediaTime()
            if now - lastPreviewTimestamp >= Self.previewFrameInterval,
               let frame = makePreviewFrame(from: pixel) {
                lastPreviewTimestamp = now
                onPreview(frame)
            }
        }
    }
}
