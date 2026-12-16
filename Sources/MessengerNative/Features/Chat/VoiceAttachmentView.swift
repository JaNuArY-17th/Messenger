import AVFoundation
import SwiftUI

struct VoiceAttachmentView: View {
    let store: MessengerStore
    @Environment(\.dismiss) private var dismiss
    @State private var threadID: String?
    @State private var recorder: AVAudioRecorder?
    @State private var player: AVAudioPlayer?
    @State private var requestingPermission = false
    @State private var failure: String?
    @State private var file = FileManager.default.temporaryDirectory
        .appendingPathComponent("voice-\(UUID().uuidString).m4a")

    #if DEBUG && INJECTION
    @ObservedObject var injection = InjectionObserver.shared
    #endif

    private var l10n: L10n { store.l10n }

    var body: some View {
        VStack(spacing: 18) {
            Text(l10n.text("Gửi bản ghi âm", "Send recording")).font(.headline)
            if let failure {
                Text(failure).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            if let recorder {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let seconds = Int(recorder.currentTime)
                    Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                        .font(.title.monospacedDigit()).foregroundStyle(.red)
                }
                Button(l10n.text("Dừng", "Stop"), systemImage: "stop.fill", action: finish)
            } else {
                HStack {
                    Button(player == nil ? l10n.text("Ghi âm", "Record") : l10n.text("Ghi lại", "Record again"),
                           systemImage: "mic.fill") {
                        requestingPermission = true
                    }
                    .disabled(requestingPermission)
                    if let player {
                        Button(l10n.text("Nghe lại", "Play"), systemImage: "play.fill") {
                            player.currentTime = 0
                            player.play()
                        }
                    }
                }
            }
            HStack {
                Button(l10n.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(l10n.text("Gửi", "Send")) {
                    guard let threadID, store.selectedThreadID == threadID,
                          store.activeHeader?.threadId == threadID,
                          let data = try? Data(contentsOf: file), !data.isEmpty else { return }
                    store.sendFile(data: data, filename: file.lastPathComponent, mimeType: "audio/mp4")
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(player == nil || requestingPermission || store.isSendingFile || store.activeHeader?.threadId != threadID)
            }
        }
        .padding(24)
        .frame(width: 340)
        .onAppear { threadID = store.selectedThreadID }
        .onChange(of: store.selectedThreadID) { _, _ in dismiss() }
        .task(id: requestingPermission) {
            guard requestingPermission else { return }
            defer { requestingPermission = false }
            guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
                  await AVCaptureDevice.requestAccess(for: .audio) else {
                failure = l10n.text("Cần quyền truy cập micrô để ghi âm.", "Microphone access is required to record.")
                return
            }
            guard !Task.isCancelled else { return }
            player?.stop()
            player = nil
            failure = nil
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                           AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1]
            guard let audio = try? AVAudioRecorder(url: file, settings: settings), audio.record() else {
                failure = l10n.text("Không thể ghi âm.", "Could not start recording.")
                return
            }
            recorder = audio
        }
        .onDisappear {
            recorder?.stop()
            player?.stop()
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func finish() {
        recorder?.stop()
        recorder = nil
        player = try? AVAudioPlayer(contentsOf: file)
        if player == nil { failure = l10n.text("Không đọc được bản ghi.", "Could not read recording.") }
    }
}
