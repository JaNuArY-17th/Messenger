@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import SwiftUI

struct ZaloCallDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let audioID: AudioDeviceID?
}

/// Device choices apply to the next Zalo call only.
enum ZaloCallDevices {
    static let microphoneKey = "zalo.calls.microphone"
    static let speakerKey = "zalo.calls.speaker"
    static let cameraKey = "zalo.calls.camera"

    static func audioDevices(input: Bool) -> [ZaloCallDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return [] }
        return ids.compactMap { id in
            var config = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: input ? kAudioDevicePropertyScopeInput : kAudioDevicePropertyScopeOutput,
                mElement: kAudioObjectPropertyElementMain)
            var configSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &config, 0, nil, &configSize) == noErr, configSize > 0 else { return nil }
            let storage = UnsafeMutableRawPointer.allocate(byteCount: Int(configSize), alignment: MemoryLayout<AudioBufferList>.alignment)
            defer { storage.deallocate() }
            guard AudioObjectGetPropertyData(id, &config, 0, nil, &configSize, storage) == noErr else { return nil }
            let buffers = UnsafeMutableAudioBufferListPointer(storage.assumingMemoryBound(to: AudioBufferList.self))
            guard buffers.contains(where: { $0.mNumberChannels > 0 }) else { return nil }
            func property(_ selector: AudioObjectPropertySelector) -> String? {
                var propertyAddress = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain)
                var value: Unmanaged<CFString>?
                var valueSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                let status = withUnsafeMutablePointer(to: &value) {
                    AudioObjectGetPropertyData(id, &propertyAddress, 0, nil, &valueSize, UnsafeMutableRawPointer($0))
                }
                guard status == noErr, let value else { return nil }
                return value.takeRetainedValue() as String
            }
            guard let uid = property(kAudioDevicePropertyDeviceUID), let name = property(kAudioObjectPropertyName),
                  !uid.isEmpty, !name.isEmpty else { return nil }
            return ZaloCallDevice(id: uid, name: name, audioID: id)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func cameras() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external],
            mediaType: .video, position: .unspecified).devices
    }

    static func configure(_ node: AVAudioIONode, input: Bool) throws {
        let key = input ? microphoneKey : speakerKey
        guard let uid = UserDefaults.standard.string(forKey: key), !uid.isEmpty else { return }
        guard var id = audioDevices(input: input).first(where: { $0.id == uid })?.audioID,
              let unit = node.audioUnit else { throw ZaloCallAudioError.deviceUnavailable }
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else { throw ZaloCallAudioError.deviceUnavailable }
    }

    static func selectedCamera() throws -> AVCaptureDevice {
        guard let id = UserDefaults.standard.string(forKey: cameraKey), !id.isEmpty else {
            guard let device = AVCaptureDevice.default(for: .video) else { throw ZaloCallAudioError.deviceUnavailable }
            return device
        }
        guard let device = AVCaptureDevice(uniqueID: id), device.hasMediaType(.video) else {
            throw ZaloCallAudioError.deviceUnavailable
        }
        return device
    }
}

struct ZaloCallDeviceSettings: View {
    @AppStorage(ZaloCallDevices.microphoneKey) private var microphone = ""
    @AppStorage(ZaloCallDevices.speakerKey) private var speaker = ""
    @AppStorage(ZaloCallDevices.cameraKey) private var camera = ""
    @State private var inputs: [ZaloCallDevice] = []
    @State private var outputs: [ZaloCallDevice] = []
    @State private var cameras: [ZaloCallDevice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            devicePicker("Micro", selection: $microphone, devices: inputs)
            devicePicker("Loa", selection: $speaker, devices: outputs)
            devicePicker("Camera", selection: $camera, devices: cameras)
            Text("Áp dụng cho cuộc gọi Zalo tiếp theo.").font(.caption).foregroundStyle(.secondary)
            Button("Quét lại thiết bị") { refresh() }
        }
        .onAppear { refresh() }
    }

    private func devicePicker(_ title: String, selection: Binding<String>, devices: [ZaloCallDevice]) -> some View {
        Picker(title, selection: selection) {
            Text("Mặc định macOS").tag("")
            if !selection.wrappedValue.isEmpty && !devices.contains(where: { $0.id == selection.wrappedValue }) {
                Text("Thiết bị không còn kết nối").tag(selection.wrappedValue)
            }
            ForEach(devices) { device in Text(device.name).tag(device.id) }
        }
    }

    private func refresh() {
        inputs = ZaloCallDevices.audioDevices(input: true)
        outputs = ZaloCallDevices.audioDevices(input: false)
        cameras = ZaloCallDevices.cameras().map { ZaloCallDevice(id: $0.uniqueID, name: $0.localizedName, audioID: nil) }
    }
}
