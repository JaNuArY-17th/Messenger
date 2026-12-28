@preconcurrency import AVFoundation
import Foundation

/// Capture runs on its own queue so starting a device never blocks the UI.
final class ZaloVideoCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "zalo.call.camera")
    private let lock = NSLock()
    private let session = AVCaptureSession()
    private let codec: ZaloVideoCodec
    private var configured = false
    private var wantRunning = false

    init(codec: ZaloVideoCodec) { self.codec = codec }

    var isDesiredRunning: Bool { lock.withLock { wantRunning } }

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
            guard !self.lock.withLock({ self.wantRunning }) else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) { codec.encode(pixel) }
    }
}
