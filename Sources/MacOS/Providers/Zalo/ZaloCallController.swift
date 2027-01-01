@preconcurrency import AVFoundation
import AppKit
import OSLog
import Observation
import SwiftUI

private let zaloCallLogger = Logger(subsystem: "MessengerNative", category: "ZaloCalls")

@MainActor @Observable
final class ZaloCallController {
    enum Phase: Equatable { case idle, dialing, ringing, connecting, connected, failed(String) }
    private(set) var phase: Phase = .idle
    private(set) var title = ""
    private(set) var avatarURL = ""
    private(set) var connectedAt: Date?
    private(set) var muted = false
    private(set) var incoming = false
    private(set) var video = false
    private(set) var cameraOn = false
    private(set) var localFrame: ZaloVideoFrame?
    private(set) var remoteFrames: [UInt32: ZaloVideoFrame] = [:]
    private var videoReceiver: ZaloVideoReceiver?
    private var groupID = ""
    private var hostCall = ""
    private var partners: [String] = []
    private var activeMembers: Set<UInt32> = []
    private var pendingMembers: Set<UInt32> = []
    private var callToken = UUID()
    private var videoCodec: ZaloVideoCodec?
    private var camera: ZaloVideoCamera?
    private var cameraStarting = false
    private var api: ZaloAPI?
    private var account = ""
    private var callID = ""
    private var partner = ""
    private var session = ""
    private var sender: UInt32 = 0
    private var partner32: UInt32 = 0
    private var relays: [ZaloCallRelay] = []
    private var selected: ZaloRelayAddress?
    private var tokens: [String: UInt32] = [:]
    private var audio: ZaloCallAudioSession?
    private var polling: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var keepalive: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var generation = UUID()
    private var pendingAnswer = false
    private var isGroup: Bool { !groupID.isEmpty }
    var activeThreadID: String {
        if !groupID.isEmpty { return "g-\(groupID)" }
        if !partner.isEmpty { return "u-\(partner)" }
        return ""
    }

    func startListening(api: ZaloAPI, account: String) {
        stop()
        self.api = api
        self.account = account
        let generation = self.generation
        polling = Task { [weak self] in
            var cursor: ZaloCallCursor?
            while !Task.isCancelled {
                do {
                    let batch = try await api.callControls(cursor: cursor)
                    guard let self, self.generation == generation, !Task.isCancelled else { return }
                    cursor = batch.cursor
                    for event in batch.events { self.handle(event) }
                } catch {
                    guard !Task.isCancelled else { return }
                    zaloCallLogger.error("callControls poll error: \(error.localizedDescription, privacy: .public)")
                    try? await Task.sleep(for: .seconds(5))
                }
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    func stop() {
        generation = UUID()
        callToken = UUID()
        polling?.cancel(); polling = nil
        operation?.cancel(); operation = nil
        clearMedia()
        api = nil; account = ""; phase = .idle; title = ""; avatarURL = ""; connectedAt = nil
        callID = ""; partner = ""; session = ""; incoming = false
        groupID = ""; hostCall = ""; partners = []; activeMembers = []; pendingMembers = []
    }

    func dial(threadID: String, title: String, avatar: String = "", video: Bool = false) {
        if threadID.hasPrefix("g-") {
            dialGroup(threadID: threadID, title: title, avatar: avatar, video: video)
            return
        }
        guard phase == .idle || isFailure, threadID.hasPrefix("u-"), let api else { return }
        let target = String(threadID.dropFirst(2))
        guard UInt64(target) != nil, UInt64(account) != nil else { return }
        operation?.cancel(); operation = nil
        pendingAnswer = false
        callToken = UUID()
        groupID = ""; hostCall = ""; partners = []; activeMembers = []; pendingMembers = []
        self.title = title; self.avatarURL = avatar; self.connectedAt = nil
        partner = target; incoming = false; phase = .dialing
        self.video = video; cameraOn = video
        sender = UInt32(truncatingIfNeeded: UInt64(account) ?? 0)
        partner32 = UInt32(truncatingIfNeeded: UInt64(target) ?? 0)
        let generation = self.generation, token = callToken
        operation = Task {
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { throw ZaloCallAudioError.microphoneDenied }
                if video, !(await AVCaptureDevice.requestAccess(for: .video)) { throw ZaloCallAudioError.unavailable }
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else { return }
                let requested = Int64.random(in: 1_000_000_000...2_000_000_000)
                let response = try await api.callSignal(401, payload: [
                    "calleeId": .string(target), "callId": .integer(requested),
                    "codec": .string("[]"), "type": .integer(video ? 3 : 1)
                ])
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else {
                    let staleID = response["id"] ?? .integer(requested)
                    Task {
                        _ = try? await api.callSignal(405, payload: ["toId": .string(target), "callId": staleID, "callType": .integer(video ? 3 : 1)])
                    }
                    return
                }
                guard (response["status"]?.int ?? 0) == 0 else { throw ZaloCallAudioError.unavailable }
                callID = response["id"]?.text ?? String(requested)
                zaloCallLogger.info("Zalo call 401 ok callID=\(self.callID, privacy: .public)")
                sender = UInt32(truncatingIfNeeded: UInt64(response["fromId"]?.text ?? "") ?? UInt64(sender))
                partner32 = UInt32(truncatingIfNeeded: UInt64(response["toId"]?.text ?? "") ?? UInt64(partner32))
                session = response["sessId"]?.text ?? response["session"]?.text ?? response["callSetting"]?.object["session"]?.text ?? ""
                relays = ZaloCallRelay.extract(response)
                try prepareRelay()
                if video { startLocalPreviewIfNeeded(generation: generation, token: token) }
                try await Task.sleep(for: .milliseconds(320))
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else { return }
                guard let relay = relays.first, let ip = ZaloCallRelay.localIPv4(),
                      let port = audio?.transport.localPort,
                      let ext = ZaloCallRelay.extensionData(relays: relays, localPort: port, localIP: ip, video: video, callee: false) else {
                    throw ZaloCallAudioError.unavailable
                }
                let result = try await api.callSignal(416, payload: [
                    "calleeId": .string(target), "callId": idValue, "codec": .string(ZaloCallRelay.codec),
                    "rtcpAddress": .string(address(relay.rtcp)), "rtpAddress": .string(address(relay.rtp)),
                    "session": .string(session), "extendData": .string(ext)
                ])
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else { return }
                guard (result["status"]?.int ?? 0) == 0 else { throw ZaloCallAudioError.unavailable }
                zaloCallLogger.info("Zalo call 416 ok callID=\(self.callID, privacy: .public)")
                if pendingAnswer {
                    pendingAnswer = false
                    connectAudio()
                } else if phase == .dialing {
                    phase = .ringing
                    scheduleTimeout()
                }
            } catch {
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else { return }
                await fail(error)
            }
        }
    }

    private func dialGroup(threadID: String, title: String, avatar: String, video: Bool) {
        guard phase == .idle || isFailure, let api else { return }
        let gid = String(threadID.dropFirst(2))
        guard UInt64(gid) != nil, let selfNumber = UInt64(account) else { return }
        operation?.cancel(); operation = nil
        pendingAnswer = false
        callToken = UUID()
        partner = ""
        self.title = title; self.avatarURL = avatar; self.connectedAt = nil
        groupID = gid; incoming = false; phase = .dialing
        self.video = video; cameraOn = video
        sender = UInt32(truncatingIfNeeded: selfNumber)
        let generation = self.generation, token = callToken
        operation = Task {
            do {
                guard await AVCaptureDevice.requestAccess(for: .audio) else { throw ZaloCallAudioError.microphoneDenied }
                if video, !(await AVCaptureDevice.requestAccess(for: .video)) { throw ZaloCallAudioError.unavailable }
                let members = try await api.members(threadID)
                guard self.generation == generation, callToken == token, !Task.isCancelled else { return }
                partners = Array(Set(members.filter { !$0.isSelf && $0.contactID != account }.compactMap {
                    UInt64($0.contactID).map(String.init)
                })).sorted()
                guard !partners.isEmpty else { throw ZaloCallAudioError.unavailable }
                pendingMembers = Set(partners.compactMap { UInt64($0).map(UInt32.init(truncatingIfNeeded:)) })
                let ids = partners.compactMap { UInt64($0) }.map(ZaloCallValue.unsigned)
                let idsJSON = ZaloCallValue.array(ids).jsonString ?? "[]"
                let requested = Int64.random(in: 1_000_000_000...2_000_000_000)
                let meta = ZaloCallValue.object(["extraData": .string(""), "groupAvatar": .string(avatar),
                    "groupId": .string(gid), "groupName": .string(title),
                    "maxUsers": .integer(Int64(max(2, members.count))), "noiseId": .array(ids)])
                let request: [String: ZaloCallValue] = [
                    "groupId": .string(gid), "callId": .integer(requested), "typeRequest": .integer(video ? 1 : 0),
                    "data": .string(meta.jsonString ?? "{}"), "partners": .string(idsJSON)
                ]
                var response = try await api.callSignal(12433, payload: request)
                if response["status"]?.int == 2 {
                    do { try await api.prepareGroupCallSession() }
                    catch { throw ZaloCallAudioError.groupSessionRequired }
                    guard self.generation == generation, callToken == token, !Task.isCancelled else { return }
                    response = try await api.callSignal(12433, payload: request)
                    if response["status"]?.int == 2 { throw ZaloCallAudioError.groupSessionRequired }
                }
                let nested = Self.decodeNestedObject(response["params"])
                response.merge(nested) { old, new in old == .null || old.text == "" ? new : old }
                guard self.generation == generation, callToken == token, !Task.isCancelled else {
                    let staleID = response["callId"] ?? response["id"] ?? .integer(requested)
                    Task {
                        _ = try? await api.callSignal(12437, payload: ["callId": staleID, "groupId": .string(gid),
                            "callType": .integer(video ? 1 : 0), "hostCall": .unsigned(selfNumber),
                            "calleeId": .unsigned(selfNumber), "partners": .string(idsJSON)])
                    }
                    return
                }
                guard (response["status"]?.int ?? ((response["callSetting"] != nil || response["callId"] != nil) ? 0 : -1)) == 0 else {
                    throw ZaloCallAudioError.unavailable
                }
                callID = (response["callId"] ?? response["id"])?.text ?? String(requested)
                hostCall = (response["hostCall"] ?? response["fromId"])?.text ?? account
                session = (response["callSetting"]?.object["session"] ?? response["session"] ?? response["sessId"])?.text ?? ""
                relays = ZaloCallRelay.extract(response)
                try prepareRelay()
                if video { startLocalPreviewIfNeeded(generation: generation, token: token) }
                try await Task.sleep(for: .milliseconds(320))
                guard self.generation == generation, callToken == token, !Task.isCancelled else { return }
                guard let relay = relays.first, let ip = ZaloCallRelay.localIPv4(), let port = audio?.transport.localPort,
                      let ext = ZaloCallRelay.extensionData(relays: relays, localPort: port, localIP: ip, video: video, callee: false) else {
                    throw ZaloCallAudioError.unavailable
                }
                let meta2 = ZaloCallValue.object(["extraData": .string(""), "groupAvatar": .string(avatar),
                    "groupName": .string(title), "hostCall": numberValue(hostCall),
                    "maxUsers": response["maxUsers"] ?? .integer(Int64(max(2, members.count))), "noiseId": .array(ids)])
                let data = ZaloCallValue.object(["codec": .string(ZaloCallRelay.codec), "data": .string(meta2.jsonString ?? "{}"),
                    "extendData": .string(ext), "rtcpAddress": .string(address(relay.rtcp)), "rtpAddress": .string(address(relay.rtp)),
                    "rtcpAddressIPv6": .string(""), "rtpAddressIPv6": .string("")])
                let result = try await api.callSignal(12434, payload: ["calleeId": numberValue(hostCall), "callId": idValue,
                    "callType": .integer(video ? 1 : 0), "data": .string(data.jsonString ?? "{}"),
                    "session": .string(session), "partners": .string(idsJSON), "groupId": .string(gid)])
                guard self.generation == generation, callToken == token, !Task.isCancelled else { return }
                guard (result["status"]?.int ?? 0) == 0 else { throw ZaloCallAudioError.unavailable }
                if pendingAnswer {
                    pendingAnswer = false
                    connectAudio()
                } else if phase == .dialing {
                    phase = .ringing
                    scheduleTimeout()
                }
            } catch {
                guard self.generation == generation, callToken == token, !Task.isCancelled else { return }
                await fail(error)
            }
        }
    }

    private func numberValue(_ text: String) -> ZaloCallValue {
        UInt64(text).map(ZaloCallValue.unsigned) ?? .string(text)
    }

    nonisolated static func decodeNestedObject(_ value: ZaloCallValue?) -> [String: ZaloCallValue] {
        guard let value else { return [:] }
        if case .object(let obj) = value, !obj.isEmpty { return obj }
        return ZaloCallValue.parse(value.text).object
    }

    private var isFailure: Bool { if case .failed = phase { true } else { false } }
    private var idValue: ZaloCallValue { Int64(callID).map(ZaloCallValue.integer) ?? .string(callID) }
    private func address(_ peer: ZaloRelayAddress) -> String { "\(peer.host):\(peer.port)" }

    private func prepareRelay() throws {
        guard let first = relays.first?.rtp, !session.isEmpty, UInt64(callID) != nil else { throw ZaloCallAudioError.unavailable }
        let peers = Array(Set(relays.flatMap { [address($0.rtp), address($0.rtcp)] })).compactMap(ZaloRelayAddress.init)
        let generation = self.generation, token = callToken
        let codec = ZaloVideoCodec(onEncoded: { [weak self] unit, keyframe in
            Task { @MainActor in
                guard let self, self.generation == generation, self.callToken == token, self.cameraOn else { return }
                self.audio?.sendVideo(unit, keyframe: keyframe)
            }
        }, onImage: { _ in })
        videoCodec = codec
        let localCamera = ZaloVideoCamera(codec: codec) { [weak self] frame in
            Task { @MainActor in
                guard let self, self.generation == generation, self.callToken == token,
                      self.cameraOn || self.cameraStarting else { return }
                self.localFrame = frame
            }
        }
        localCamera.setEncodingEnabled(false)
        camera = localCamera
        let receiver = ZaloVideoReceiver { [weak self] source, frame in
            Task { @MainActor in
                guard let self, self.generation == generation, self.callToken == token, self.phase == .connected else { return }
                self.remoteFrames[source] = frame
            }
        }
        videoReceiver = receiver
        audio = try ZaloCallAudioSession(peers: peers, selected: first, token: 0, group: isGroup, sender: sender,
            onVideo: { data, sequence, source in receiver.receive(data, sequence: sequence, source: source) }) { [weak self] packet, peer in
            Task { @MainActor in
                guard self?.callToken == token else { return }
                self?.handleControl(packet, peer: peer, generation: generation)
            }
        }
        guard let audio, let call = UInt64(callID) else { throw ZaloCallAudioError.unavailable }
        selected = first
        for relay in relays {
            let packet = isGroup
                ? ZaloCallPackets.groupInit(sender: sender, call: UInt32(truncatingIfNeeded: call),
                    group: UInt32(truncatingIfNeeded: UInt64(groupID) ?? 0), session: session)
                : ZaloCallPackets.directInit(caller: !incoming, sender: sender, partner: partner32,
                    call: UInt32(truncatingIfNeeded: call), session: session)
            if let packet {
                try? audio.transport.send(packet, to: relay.rtp)
                if relay.rtcp != relay.rtp { try? audio.transport.send(packet, to: relay.rtcp) }
            }
        }
    }

    private func startLocalPreviewIfNeeded(generation: UUID, token: UUID) {
        guard cameraOn, let camera else { return }
        camera.setEncodingEnabled(false)
        cameraStarting = true
        Task { [weak self] in
            do {
                try await camera.start()
                guard let self, self.generation == generation, self.callToken == token,
                      self.cameraOn, !Task.isCancelled else {
                    camera.stop()
                    return
                }
                self.cameraStarting = false
            } catch {
                guard let self, self.generation == generation, self.callToken == token else { return }
                self.cameraStarting = false
                self.cameraOn = false
                self.localFrame = nil
            }
        }
    }

    private func handleControl(_ packet: Data, peer: ZaloRelayAddress, generation: UUID) {
        guard generation == self.generation, let call = UInt64(callID),
              let token = ZaloCallRelay.probeToken(packet, callID: UInt32(truncatingIfNeeded: call)),
              let audio else { return }
        tokens[address(peer)] = token
        if relays.contains(where: { $0.rtp == peer }), tokens[selected.map(address) ?? ""] == nil {
            selected = peer
        }
        if let selected, let chosenToken = tokens[address(selected)] {
            zaloCallLogger.debug("Relay control token received for \(self.address(selected), privacy: .public)")
            audio.selectPeer(selected, token: chosenToken)
        }
        let ping = isGroup
            ? ZaloCallPackets.groupPing(sender: sender, token: token, call: UInt32(truncatingIfNeeded: call),
                group: UInt32(truncatingIfNeeded: UInt64(groupID) ?? 0), session: session)
            : ZaloCallPackets.ping(sender: sender, call: token, session: session)
        if let ping {
            try? audio.transport.send(ping, to: peer)
        }
        if isGroup && video && peer == selected { sendGroupSubscriptions(token: token, peer: peer, audio: audio) }
    }

    private func sendGroupSubscriptions(token: UInt32, peer: ZaloRelayAddress, audio: ZaloCallAudioSession) {
        try? audio.transport.send(ZaloCallPackets.groupLayers(sender: sender, token: token, sequence: 1), to: peer)
        if !activeMembers.isEmpty {
            try? audio.transport.send(ZaloCallPackets.groupSubscribe(sender: sender, token: token, sequence: 2,
                users: activeMembers.sorted()), to: peer)
        }
    }

    private func handle(_ event: [String: ZaloCallValue]) {
        guard let act = event["act"]?.text else { return }
        let data = event["data"]?.object ?? [:]
        let media = Self.decodeNestedObject(data["params"])
        let eventID = (data["callId"] ?? data["id"] ?? data["call_id"] ?? media["callId"] ?? media["id"])?.text ?? ""
        zaloCallLogger.debug("handle control act=\(act, privacy: .public) eventID=\(eventID, privacy: .public) callID=\(self.callID, privacy: .public)")
        if act == "request" || act == "group_request" {
            guard phase == .idle || isFailure, let api, !eventID.isEmpty else { return }
            guard data["uidTo"]?.text != nil || media["zrtc_config"] != nil,
                  let caller = (data["uidN"] ?? data["uidFrom"])?.text, UInt64(caller) != nil else { return }
            if let ts = data["ts"]?.int {
                let ms = ts < 10_000_000_000 ? ts * 1000 : ts
                let now = Int64(Date().timeIntervalSince1970 * 1000)
                guard ms <= now + 30_000, now - ms <= 90_000 else { return }
            }
            callToken = UUID()
            callID = eventID; partner = caller; incoming = true
            let type = media["zrtc_config"]?.object["callType"]?.int ?? data["callType"]?.int ?? 1
            let group = act == "group_request" || type >= 5
            video = type == 3 || type == 6 || Self.decodeNestedObject(media["extendData"])["callType"]?.int == 1
            cameraOn = false
            title = (group ? (data["groupName"] ?? media["groupName"])?.text : nil) ?? media["Dname"]?.text ?? data["Dname"]?.text ?? "Người dùng Zalo"
            avatarURL = (group
                ? (data["groupAvatar"] ?? media["groupAvatar"] ?? data["avt"] ?? media["avt"])?.text
                : (data["avt"] ?? media["avt"] ?? data["avatar"] ?? media["avatar"])?.text) ?? ""
            connectedAt = nil
            sender = UInt32(truncatingIfNeeded: UInt64(data["uidTo"]?.text ?? account) ?? 0)
            partner32 = UInt32(truncatingIfNeeded: UInt64(data["uidFrom"]?.text ?? caller) ?? 0)
            if group {
                groupID = (data["groupId"] ?? media["groupId"])?.text ?? ""
                guard UInt64(groupID) != nil else { callID = ""; partner = ""; incoming = false; return }
                hostCall = (data["hostCall"] ?? media["hostCall"])?.text ?? caller
                if let hostNum = UInt64(hostCall) {
                    let host32 = UInt32(truncatingIfNeeded: hostNum)
                    if host32 != 0 && host32 != sender { activeMembers.insert(host32) }
                }
            }
            session = (media["sessId"] ?? media["session"] ?? data["sessId"])?.text ?? ""
            relays = ZaloCallRelay.extract(media.isEmpty ? data : media)
            phase = .ringing
            if !NSApp.isActive, NotificationManager.shared.isEnabled(for: .zalo) {
                NotificationManager.shared.notifyIncomingCall(account: MessagingAccountID(provider: .zalo, value: account))
            }
            let id = idValue
            if group {
                let host = numberValue(hostCall)
                let callType = video ? 1 : 0
                Task {
                    _ = try? await api.callSignal(12439, payload: [
                        "calleeId": host,
                        "callId": id,
                        "callType": .integer(Int64(callType)),
                        "hostCall": host,
                        "data": .string(""),
                        "partners": .string("[]")
                    ])
                }
            } else {
                Task { _ = try? await api.callSignal(407, payload: ["callerId": .string(caller), "callId": id]) }
            }
            scheduleTimeout()
            return
        }
        guard !callID.isEmpty, eventID == callID || (act == "answer" && eventID.isEmpty && !incoming && (phase == .ringing || phase == .dialing)) else {
            zaloCallLogger.debug("Ignoring control act=\(act, privacy: .public) eventID=\(eventID, privacy: .public) callID=\(self.callID, privacy: .public)")
            return
        }
        if isGroup && act == "group_answer" {
            let status = ZaloCallValue.parse(data["extraData"]?.text).object["status"]?.int ?? data["status"]?.int ?? 0
            if status == 0, let id = UInt64(data["fromId"]?.text ?? "") {
                let member = UInt32(truncatingIfNeeded: id)
                if member != sender && member != 0 {
                    activeMembers.insert(member); pendingMembers.remove(member)
                    if video, let peer = selected, let audio, let token = tokens[address(peer)] {
                        sendGroupSubscriptions(token: token, peer: peer, audio: audio)
                    }
                }
            }
            if phase == .ringing && !incoming && status == 0 { connectAudio() }
            return
        }
        if isGroup && act == "group_end_call", let id = UInt64(data["fromId"]?.text ?? ""),
           UInt32(truncatingIfNeeded: id) != sender {
            let member = UInt32(truncatingIfNeeded: id)
            activeMembers.remove(member); pendingMembers.remove(member)
            remoteFrames[member] = nil; remoteFrames[member &+ 1] = nil
            if hostCall == account || !activeMembers.isEmpty || !pendingMembers.isEmpty {
                if video, let peer = selected, let audio, let token = tokens[address(peer)] {
                    sendGroupSubscriptions(token: token, peer: peer, audio: audio)
                }
                return
            }
        }
        if act == "cancel" || act == "end_call" || act == "group_cancel" || act == "group_end_call" {
            finish()
        } else if act == "answer" {
            if incoming && phase == .ringing { finish(); return }
            guard !incoming, phase == .ringing || phase == .dialing else { return }
            let status = (data["status"] ?? media["status"])?.int ?? 0
            guard status == 0 else { finish(); return }
            if audio == nil {
                pendingAnswer = true
                phase = .connecting
                timeout?.cancel()
            } else {
                connectAudio()
            }
        }
    }

    func answer(accept: Bool) {
        guard incoming, phase == .ringing, let api else { return }
        timeout?.cancel()
        phase = .connecting
        let generation = self.generation, token = callToken, id = idValue, caller = partner
        let group = isGroup, gid = groupID, host = numberValue(hostCall), isVideo = video
        operation = Task {
            do {
                if !accept {
                    if group {
                        let rejectData = ZaloCallValue.object(["status": .integer(3)]).jsonString ?? "{\"status\":3}"
                        _ = try await api.callSignal(12436, payload: [
                            "calleeId": host,
                            "hostCall": host,
                            "callId": id,
                            "callType": .integer(isVideo ? 1 : 0),
                            "groupId": .string(gid),
                            "data": .string(rejectData),
                            "partners": .string("[]")
                        ])
                    } else {
                        _ = try await api.callSignal(402, payload: ["callerId": .string(caller), "callId": id, "status": .integer(3)])
                    }
                    if self.generation == generation, self.callToken == token { finish() }
                    return
                }
                guard await AVCaptureDevice.requestAccess(for: .audio) else { throw ZaloCallAudioError.microphoneDenied }
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else { return }
                try prepareRelay()
                try await Task.sleep(for: .milliseconds(320))
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else { return }
                guard let relay = relays.first, let ip = ZaloCallRelay.localIPv4(), let port = audio?.transport.localPort,
                      let ext = ZaloCallRelay.extensionData(relays: [relay], localPort: port, localIP: ip, video: video, callee: true) else {
                    throw ZaloCallAudioError.unavailable
                }
                let result: [String: ZaloCallValue]
                if group {
                    let answerData = ZaloCallValue.object([
                        "status": .integer(0),
                        "codec": .string(ZaloCallRelay.codec),
                        "extendData": .string(ext),
                        "rtcpAddress": .string(address(relay.rtcp)),
                        "rtpAddress": .string(address(relay.rtp)),
                        "rtcpAddressIPv6": .string(""),
                        "rtpAddressIPv6": .string(""),
                        "session_id": .string(session)
                    ]).jsonString ?? "{}"
                    result = try await api.callSignal(12436, payload: [
                        "calleeId": host,
                        "hostCall": host,
                        "callId": id,
                        "callType": .integer(isVideo ? 1 : 0),
                        "groupId": .string(gid),
                        "data": .string(answerData),
                        "partners": .string("[]")
                    ])
                } else {
                    result = try await api.callSignal(402, payload: [
                        "callerId": .string(caller), "callId": id, "status": .integer(0),
                        "codec": .string(ZaloCallRelay.codec), "rtcpAddress": .string(address(relay.rtcp)),
                        "rtpAddress": .string(address(relay.rtp)), "session_id": .string(session), "extendData": .string(ext)
                    ])
                }
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else { return }
                guard (result["status"]?.int ?? 0) == 0 else { throw ZaloCallAudioError.unavailable }
                connectAudio()
            } catch {
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else { return }
                await fail(error)
            }
        }
    }

    private func connectAudio() {
        guard let audio, let api else { return }
        operation?.cancel()
        pendingAnswer = false
        phase = .connecting
        timeout?.cancel()
        let generation = self.generation, token = callToken
        operation = Task {
            do {
                try await audio.start()
                guard self.generation == generation, self.callToken == token, !Task.isCancelled else {
                    audio.stop()
                    return
                }
                zaloCallLogger.info("Zalo call audio started callID=\(self.callID, privacy: .public)")
                connectedAt = Date()
                phase = .connected
                if cameraOn {
                    camera?.setEncodingEnabled(true)
                    cameraStarting = true
                    do {
                        try await camera?.start()
                    } catch {
                        cameraOn = false
                        localFrame = nil
                    }
                    cameraStarting = false
                    guard self.generation == generation, self.callToken == token, !Task.isCancelled, phase == .connected else {
                        camera?.stop()
                        return
                    }
                }
                if !incoming && !isGroup {
                    zaloCallLogger.info("Sending Zalo 408 answerack callID=\(self.callID, privacy: .public)")
                    _ = try? await api.callSignal(408, payload: ["calleeId": .string(partner), "callId": idValue])
                }
                guard self.generation == generation, self.callToken == token, !Task.isCancelled, phase == .connected else { return }
                keepalive?.cancel()
                keepalive = Task { [weak self = self] in
                    while !Task.isCancelled {
                        guard let self, self.generation == generation, self.callToken == token else { return }
                        if let peer = self.selected, let peerToken = self.tokens[self.address(peer)],
                           let ping = self.isGroup
                            ? ZaloCallPackets.groupPing(sender: self.sender, token: peerToken, call: UInt32(truncatingIfNeeded: UInt64(self.callID) ?? 0),
                                group: UInt32(truncatingIfNeeded: UInt64(self.groupID) ?? 0), session: self.session)
                            : ZaloCallPackets.ping(sender: self.sender, call: peerToken, session: self.session) {
                            try? audio.transport.send(ping, to: peer)
                        }
                        try? await Task.sleep(for: .seconds(5))
                    }
                }
            } catch {
                guard self.generation == generation, self.callToken == token else { return }
                zaloCallLogger.error("connectAudio failed: \(error.localizedDescription, privacy: .public)")
                await fail(error)
            }
        }
    }

    func toggleMute() {
        guard phase == .connected else { return }
        muted.toggle(); audio?.setMuted(muted)
        guard let api else { return }
        let payload: [String: ZaloCallValue] = ["calleeId": .string(partner), "callId": idValue,
            "isOnCam": .integer(cameraOn ? 1 : 0), "isOnMic": .integer(muted ? 0 : 1), "data": .string("")]
        if isGroup { sendMediaState(api) }
        else { Task { _ = try? await api.callSignal(12006, payload: payload) } }
    }

    func toggleCamera() {
        guard phase == .connected, let camera, let api else { return }
        if cameraOn || cameraStarting {
            let wasOn = cameraOn
            cameraStarting = false
            camera.setEncodingEnabled(false)
            camera.stop(); cameraOn = false; localFrame = nil
            if wasOn { sendMediaState(api) }
        } else {
            cameraStarting = true
            camera.setEncodingEnabled(true)
            let generation = self.generation, token = callToken
            Task {
                do {
                    try await camera.start()
                    guard self.generation == generation, self.callToken == token,
                          phase == .connected, cameraStarting else {
                        camera.stop()
                        return
                    }
                    cameraStarting = false
                    cameraOn = true; video = true
                    sendMediaState(api)
                } catch {
                    if self.generation == generation, self.callToken == token {
                        cameraStarting = false
                        cameraOn = false
                        localFrame = nil
                    }
                }
            }
        }
    }

    private func sendMediaState(_ api: ZaloAPI) {
        if isGroup {
            let params = ZaloCallValue.object(["isOnCam": .integer(cameraOn ? 1 : 0),
                "isOnMic": .integer(muted ? 0 : 1)]).jsonString ?? "{}"
            let payload: [String: ZaloCallValue] = ["callId": idValue, "hostCall": numberValue(hostCall),
                "callType": .integer(video ? 1 : 0), "status": .integer(0), "data": .string(params)]
            Task { _ = try? await api.callSignal(12447, payload: payload) }
            return
        }
        let payload: [String: ZaloCallValue] = ["calleeId": .string(partner), "callId": idValue,
            "isOnCam": .integer(cameraOn ? 1 : 0), "isOnMic": .integer(muted ? 0 : 1), "data": .string("")]
        Task { _ = try? await api.callSignal(12006, payload: payload) }
    }

    func end() {
        guard let api, !callID.isEmpty else { finish(); return }
        let cmd = isGroup ? (phase == .connected ? 12438 : 12437) : (phase == .connected ? 409 : (incoming ? 402 : 405))
        var payload: [String: ZaloCallValue] = ["toId": .string(partner), "callerId": .string(partner),
            "callId": idValue, "callType": .integer(video ? 3 : 1), "status": .integer(3)]
        if isGroup {
            let host = numberValue(hostCall)
            let isIncomingReject = incoming && phase != .connected
            let rejectData = ZaloCallValue.object(["status": .integer(3)]).jsonString ?? "{\"status\":3}"
            payload = ["calleeId": host, "hostCall": host, "callId": idValue, "callType": .integer(video ? 1 : 0),
                "groupId": .string(groupID), "data": .string(isIncomingReject ? rejectData : ""),
                "partners": .string(ZaloCallValue.array(partners.map(numberValue)).jsonString ?? "[]")]
        }
        if let audio, let peer = selected, let call = UInt64(callID) {
            let packet = isGroup
                ? ZaloCallPackets.groupEnd(sender: sender, token: tokens[address(peer)] ?? 0, call: UInt32(truncatingIfNeeded: call))
                : ZaloCallPackets.end(sender: sender, call: UInt32(truncatingIfNeeded: call), session: session)
            if let packet { try? audio.transport.send(packet, to: peer) }
        }
        let command = isGroup && incoming && cmd == 12437 ? 12436 : cmd
        finish()
        let body = payload
        Task { _ = try? await api.callSignal(command, payload: body) }
    }

    private func scheduleTimeout() {
        timeout?.cancel()
        timeout = Task {
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard phase == .ringing else { return }
            end()
        }
    }

    private func fail(_ error: Error) async {
        let token = callToken
        let preservedTitle = title
        let preservedAvatar = avatarURL
        if let api, !callID.isEmpty {
            if isGroup || incoming {
                end()
                title = preservedTitle
                avatarURL = preservedAvatar
                phase = .failed(callFailureMessage(error))
                return
            }
            _ = try? await api.callSignal(405, payload: ["toId": .string(partner), "callId": idValue, "callType": .integer(video ? 3 : 1)])
        }
        guard callToken == token else { return }
        callToken = UUID()
        clearMedia()
        connectedAt = nil
        callID = ""; partner = ""; session = ""; incoming = false
        groupID = ""; hostCall = ""; partners = []; activeMembers = []; pendingMembers = []
        title = preservedTitle
        avatarURL = preservedAvatar
        phase = .failed(callFailureMessage(error))
    }

    private func callFailureMessage(_ error: Error) -> String {
        if error is DecodingError {
            return "Dữ liệu cuộc gọi Zalo không đúng định dạng. Vui lòng thử lại."
        }
        if let audioError = error as? ZaloCallAudioError { return audioError.localizedDescription }
        if case BackendTransportError.httpFailure(let status, _) = error {
            return status == 401 ? "Phiên Zalo đã hết hạn. Vui lòng kết nối lại." : "Không kết nối được cuộc gọi Zalo. Vui lòng thử lại."
        }
        return "Không thể hoàn tất cuộc gọi Zalo. Vui lòng kiểm tra kết nối và thử lại."
    }

    func dismissFailure() { if isFailure { finish() } }
    private func clearMedia() {
        timeout?.cancel(); timeout = nil
        keepalive?.cancel(); keepalive = nil
        camera?.stop(); camera = nil
        cameraStarting = false
        videoCodec?.stop(); videoCodec = nil
        videoReceiver?.stop(); videoReceiver = nil
        audio?.stop(); audio = nil
        localFrame = nil; remoteFrames = [:]; cameraOn = false; video = false
        selected = nil; tokens = [:]; relays = []; muted = false
    }
    private func finish() {
        callToken = UUID()
        pendingAnswer = false
        operation?.cancel(); operation = nil
        clearMedia()
        phase = .idle; title = ""; avatarURL = ""; connectedAt = nil
        callID = ""; partner = ""; session = ""; incoming = false
        groupID = ""; hostCall = ""; partners = []; activeMembers = []; pendingMembers = []
    }
}
