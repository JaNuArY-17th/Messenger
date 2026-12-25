@preconcurrency import AVFoundation
import Foundation

/// Capture runs on its own queue so starting a device never blocks the UI.
final class ZaloVideoCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "zalo.call.camera")
    private let session = AVCaptureSession()
    private let codec: ZaloVideoCodec
    private var configured = false

    init(codec: ZaloVideoCodec) { self.codec = codec }

    @MainActor
    func start() async throws {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw ZaloCallAudioError.unavailable }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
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
                    if !self.session.isRunning { self.session.startRunning() }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        if let pixel = CMSampleBufferGetImageBuffer(sampleBuffer) { codec.encode(pixel) }
    }
}
