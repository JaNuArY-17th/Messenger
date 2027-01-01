@preconcurrency import AVFoundation
import Foundation

enum ZaloCallAudioError: LocalizedError {
    case microphoneDenied, unavailable, invalidInput, groupSessionRequired, deviceUnavailable
    var errorDescription: String? {
        switch self {
        case .microphoneDenied: "Cần quyền micro để gọi Zalo."
        case .unavailable: "Không khởi tạo được âm thanh Zalo."
        case .invalidInput: "Định dạng micro không được hỗ trợ."
        case .groupSessionRequired: "Không thể mở phiên Zalo máy tính cần thiết cho cuộc gọi nhóm."
        case .deviceUnavailable: "Thiết bị gọi Zalo đã chọn không khả dụng. Hãy chọn thiết bị khác."
        }
    }
}

/// Owns the microphone and speaker only while a call is connected.
@MainActor
final class ZaloCallAudioSession {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let playbackFormat: AVAudioFormat
    private let worker: ZaloCallAudioWorker
    let transport: ZaloCallUDPTransport
    private var running = false
    private var stopped = false
    private var groupPlayers: [UInt32: AVAudioPlayerNode] = [:]
    private var configObserver: NSObjectProtocol?

    init?(peers: [ZaloRelayAddress], selected: ZaloRelayAddress, token: UInt32, group: Bool = false, sender: UInt32 = 0,
          onVideo: @escaping @Sendable (Data, UInt16, UInt32) -> Void,
          onControl: @escaping @Sendable (Data, ZaloRelayAddress) -> Void) throws {
        guard peers.contains(selected),
              let format = AVAudioFormat(standardFormatWithSampleRate: ZaloOpusCodec.sampleRate, channels: 1),
              let worker = ZaloCallAudioWorker(player: player, peer: selected, token: token, group: group, sender: sender, onVideo: onVideo, onControl: onControl) else { return nil }
        self.playbackFormat = format
        self.worker = worker
        transport = try ZaloCallUDPTransport(peers: peers) { [weak worker] data, peer in
            worker?.receive(data, from: peer)
        }
        worker.transport = transport
        if group {
            worker.setGroupPlayback { [weak self] source, samples in
                Task { @MainActor in self?.playGroup(source: source, samples: samples) }
            }
        }
    }

    func start() async throws {
        guard !running, !stopped else { return }
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard allowed else { throw ZaloCallAudioError.microphoneDenied }
        guard !running, !stopped else { return }
        try ZaloCallDevices.configure(engine.inputNode, input: true)
        try ZaloCallDevices.configure(engine.outputNode, input: false)
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              inputFormat.commonFormat == .pcmFormatFloat32, !inputFormat.isInterleaved else {
            throw ZaloCallAudioError.invalidInput
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
        let worker = self.worker
        let tapBlock = Self.makeCaptureTap { samples, sampleRate in
            worker.capture(samples, sampleRate: sampleRate)
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: tapBlock)
        do {
            engine.prepare()
            try engine.start()
            player.play()
            worker.setPlaying(true)
            running = true
            observeConfigurationChanges()
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            engine.detach(player)
            throw error
        }
    }

    private func observeConfigurationChanges() {
        if let existing = configObserver {
            NotificationCenter.default.removeObserver(existing)
            configObserver = nil
        }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recoverFromConfigurationChange()
            }
        }
    }

    private func recoverFromConfigurationChange() {
        guard running, !stopped else { return }
        worker.pausePlaybackSync()
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        let inputFormat = input.outputFormat(forBus: 0)
        if inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
           inputFormat.commonFormat == .pcmFormatFloat32, !inputFormat.isInterleaved {
            let worker = self.worker
            let tapBlock = Self.makeCaptureTap { samples, sampleRate in
                worker.capture(samples, sampleRate: sampleRate)
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat, block: tapBlock)
        }
        engine.prepare()
        do {
            try engine.start()
            if !player.isPlaying { player.play() }
            for node in groupPlayers.values where !node.isPlaying {
                node.play()
            }
            worker.setPlaying(true)
        } catch {
            // Keep session alive so the user can end cleanly rather than crashing on transient route switches.
        }
    }

    /// Creates the audio input tap callback outside `@MainActor` isolation so
    /// Swift 6 does not assert the main queue when AVFAudio invokes the tap on
    /// `RealtimeMessenger.mServiceQueue`.
    nonisolated static func makeCaptureTap(
        capture: @escaping @Sendable ([Float], Double) -> Void
    ) -> AVAudioNodeTapBlock {
        { buffer, _ in
            guard let channels = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            let channelCount = Int(buffer.format.channelCount)
            guard count > 0, channelCount > 0 else { return }
            var mono = [Float](repeating: 0, count: count)
            let scale = 1.0 / Float(channelCount)
            for channel in 0..<channelCount {
                let source = channels[channel]
                for index in 0..<count { mono[index] += source[index] * scale }
            }
            capture(mono, buffer.format.sampleRate)
        }
    }

    func sendVideo(_ unit: Data, keyframe: Bool) { worker.sendVideo(unit, keyframe: keyframe) }
    func setMuted(_ muted: Bool) { worker.setMuted(muted) }
    func selectPeer(_ peer: ZaloRelayAddress, token: UInt32) { worker.selectPeer(peer, token: token) }

    private func playGroup(source: UInt32, samples: [Float]) {
        guard running, !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { return }
        let player: AVAudioPlayerNode
        if let existing = groupPlayers[source] { player = existing }
        else {
            guard groupPlayers.count < 64 else { return }
            player = AVAudioPlayerNode()
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)
            player.play()
            groupPlayers[source] = player
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
        player.scheduleBuffer(buffer)
    }

    func stop() {
        stopped = true
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        if running {
            worker.stop()
            engine.inputNode.removeTap(onBus: 0)
            player.stop()
            for node in groupPlayers.values { node.stop(); engine.detach(node) }
            groupPlayers.removeAll()
            engine.stop()
            engine.detach(player)
            running = false
        }
        worker.stop()
        transport.close()
    }
}

/// Codec, resampler and RTP counters are confined to the serial queue.
private final class ZaloCallAudioWorker: @unchecked Sendable {
    private let queue = DispatchQueue(label: "zalo.call.audio")
    private let codec: ZaloOpusCodec
    private var groupCodecs: [UInt32: ZaloOpusCodec] = [:]
    private var groupPlayback: (@Sendable (UInt32, [Float]) -> Void)?
    private let player: AVAudioPlayerNode
    private var peer: ZaloRelayAddress
    private var token: UInt32
    private let onControl: @Sendable (Data, ZaloRelayAddress) -> Void
    private let onVideo: @Sendable (Data, UInt16, UInt32) -> Void
    private let group: Bool
    private var picture = UInt16.random(in: .min ... .max)
    private var videoSequence = UInt16.random(in: .min ... .max)
    private var videoTimestamp = UInt32.random(in: .min ... .max)
    private let videoSource: UInt32
    weak var transport: ZaloCallUDPTransport?
    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private let outputFormat: AVAudioFormat
    private var pending: [Float] = []
    private var sequence = UInt16.random(in: .min ... .max)
    private var timestamp = UInt32.random(in: .min ... .max)
    private let source: UInt32
    private var muted = false
    private var stopped = false
    private var playing = false

    init?(player: AVAudioPlayerNode, peer: ZaloRelayAddress, token: UInt32, group: Bool, sender: UInt32,
          onVideo: @escaping @Sendable (Data, UInt16, UInt32) -> Void,
          onControl: @escaping @Sendable (Data, ZaloRelayAddress) -> Void) {
        guard let codec = ZaloOpusCodec(),
              let format = AVAudioFormat(standardFormatWithSampleRate: ZaloOpusCodec.sampleRate, channels: 1) else { return nil }
        self.codec = codec
        self.player = player
        self.peer = peer
        self.token = token
        self.group = group
        let source = group && sender != 0 ? sender : UInt32.random(in: 1 ... .max)
        self.source = source
        self.videoSource = source &+ 1
        self.onControl = onControl
        self.onVideo = onVideo
        outputFormat = format
    }

    func setMuted(_ value: Bool) { queue.async { self.muted = value } }
    func setGroupPlayback(_ callback: @escaping @Sendable (UInt32, [Float]) -> Void) {
        queue.async { self.groupPlayback = callback }
    }
    func setPlaying(_ value: Bool) { queue.async { self.playing = value } }
    func pausePlaybackSync() { queue.sync { self.playing = false } }
    func selectPeer(_ peer: ZaloRelayAddress, token: UInt32) {
        queue.async { self.peer = peer; self.token = token }
    }
    func stop() { queue.sync { stopped = true; pending.removeAll(); converter = nil; groupCodecs.removeAll(); groupPlayback = nil } }

    func capture(_ samples: [Float], sampleRate: Double) {
        queue.async {
            guard !self.stopped, !samples.isEmpty else { return }
            if self.inputFormat?.sampleRate != sampleRate {
                self.inputFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
                if let format = self.inputFormat { self.converter = AVAudioConverter(from: format, to: self.outputFormat) }
            }
            guard let format = self.inputFormat, let converter = self.converter,
                  let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = input.floatChannelData?[0] else { return }
            input.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
            let capacity = AVAudioFrameCount(ceil(Double(samples.count) * ZaloOpusCodec.sampleRate / sampleRate) + 64)
            guard let output = AVAudioPCMBuffer(pcmFormat: self.outputFormat, frameCapacity: capacity) else { return }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if supplied { state.pointee = .noDataNow; return nil }
                supplied = true
                state.pointee = .haveData
                return input
            }
            guard status != .error, let converted = output.floatChannelData?[0] else { return }
            self.pending.append(contentsOf: UnsafeBufferPointer(start: converted, count: Int(output.frameLength)))
            while self.pending.count >= ZaloOpusCodec.frameSamples {
                var frame = Array(self.pending.prefix(ZaloOpusCodec.frameSamples))
                self.pending.removeFirst(ZaloOpusCodec.frameSamples)
                if self.muted { frame = Array(repeating: 0, count: frame.count) }
                if let opus = self.codec.encode(frame),
                   let rtp = self.group
                    ? ZaloCallPackets.groupRTP(payloadType: 112, marker: false, sequence: self.sequence,
                        timestamp: self.timestamp, source: self.source, picture: self.picture, video: false, payload: opus)
                    : ZaloCallPackets.rtp(payloadType: 112, marker: false, sequence: self.sequence,
                        timestamp: self.timestamp, source: self.source, payload: opus) {
                    var wire = Data()
                    if self.token != 0 && !self.group {
                        wire.append(3)
                        var token = self.token.littleEndian
                        withUnsafeBytes(of: &token) { wire.append(contentsOf: $0) }
                    }
                    wire.append(rtp)
                    try? self.transport?.send(wire, to: self.peer)
                }
                self.sequence &+= 1
                self.timestamp &+= UInt32(ZaloOpusCodec.frameSamples)
            }
        }
    }

    func sendVideo(_ unit: Data, keyframe: Bool) {
        queue.async {
            guard !self.stopped, self.playing else { return }
            let parts = ZaloVideoPackets.fragments(unit, keyframe: keyframe)
            for (index, part) in parts.enumerated() {
                let packet = self.group
                    ? ZaloCallPackets.groupRTP(payloadType: part.0, marker: index == parts.count - 1,
                        sequence: self.videoSequence, timestamp: self.videoTimestamp, source: self.videoSource,
                        picture: self.picture, video: true, payload: part.1)
                    : ZaloCallPackets.rtp(payloadType: part.0, marker: index == parts.count - 1,
                        sequence: self.videoSequence, timestamp: self.videoTimestamp, source: self.videoSource, payload: part.1)
                if let packet {
                    var wire = Data()
                    if self.token != 0 && !self.group {
                        wire.append(0x0D)
                        var token = self.token.littleEndian
                        withUnsafeBytes(of: &token) { wire.append(contentsOf: $0) }
                    }
                    wire.append(packet)
                    try? self.transport?.send(wire, to: self.peer)
                }
                self.videoSequence &+= 1
            }
            self.videoTimestamp &+= 6000
            self.picture &+= 1
        }
    }

    func receive(_ data: Data, from peer: ZaloRelayAddress) {
        queue.async {
            guard !self.stopped else { return }
            guard let payload = ZaloCallPackets.rtpPayload(data) else {
                self.onControl(data, peer)
                return
            }
            if let meta = ZaloCallPackets.rtpMetadata(data), [96, 97, 98, 121, 122].contains(meta.type) {
                if self.playing { self.onVideo(payload, meta.sequence, meta.source) }
                return
            }
            if self.group, let meta = ZaloCallPackets.rtpMetadata(data) {
                guard self.playing, meta.type == 112 else { return }
                if self.groupCodecs[meta.source] == nil {
                    guard self.groupCodecs.count < 64, let codec = ZaloOpusCodec() else { return }
                    self.groupCodecs[meta.source] = codec
                }
                if let samples = self.groupCodecs[meta.source]?.decode(payload), !samples.isEmpty {
                    self.groupPlayback?(meta.source, samples)
                }
                return
            }
            guard self.playing, let samples = self.codec.decode(payload), !samples.isEmpty,
                  let buffer = AVAudioPCMBuffer(pcmFormat: self.outputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
                  let channel = buffer.floatChannelData?[0] else { return }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: $0.count) }
            self.player.scheduleBuffer(buffer)
        }
    }
}
