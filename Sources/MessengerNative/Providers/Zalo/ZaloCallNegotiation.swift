import Darwin
import Foundation

struct ZaloCallRelay: Sendable {
    let rtp: ZaloRelayAddress
    let rtcp: ZaloRelayAddress
    let type: Int64

    static func extract(_ value: [String: ZaloCallValue]) -> [Self] {
        let setting = value["callSetting"]?.object ?? [:]
        let ext = ZaloCallValue.parse(value["extendData"]?.text).object
        let servers = value["servers"]?.array ?? setting["servers"]?.array ?? ext["serverAddr"]?.array ?? []
        var result: [Self] = []
        for server in servers {
            let obj = server.object
            guard let raw = (obj["rtpaddr"] ?? obj["rtp"])?.text, let rtp = ZaloRelayAddress(raw) else { continue }
            let rtcp = (obj["rtcpaddr"] ?? obj["rtcp"])?.text.flatMap(ZaloRelayAddress.init) ?? rtp
            if !result.contains(where: { $0.rtp == rtp }) {
                result.append(Self(rtp: rtp, rtcp: rtcp, type: obj["tpType"]?.int ?? 0))
            }
        }
        if result.isEmpty {
            let rtp = (value["rtpIP"] ?? value["rtpAddress"] ?? value["rtpSerIp"])?.text.flatMap(ZaloRelayAddress.init)
            if let rtp {
                let rtcp = (value["rtcpIP"] ?? value["rtcpAddress"])?.text.flatMap(ZaloRelayAddress.init) ?? rtp
                result.append(Self(rtp: rtp, rtcp: rtcp, type: 0))
            }
        }
        return result
    }

    static func probeToken(_ packet: Data, callID: UInt32) -> UInt32? {
        let b = [UInt8](packet)
        guard b.count >= 33, (b[0] == 1 || b[0] == 2), (b[1] == 0x7E || b[1] == 0x7F),
              b[18] == 11 || b[18] == 12, b[19] == 0,
              b[21...24].allSatisfy({ $0 == 0 }) else { return nil }
        func word(_ offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(b[offset + $1]) << (8 * $1) }
        }
        guard word(25) == callID else { return nil }
        return word(29)
    }

    static func localIPv4() -> String? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let item = current {
            defer { current = item.pointee.ifa_next }
            guard let addr = item.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  item.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  item.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(MemoryLayout<sockaddr_in>.size), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return nil
    }

    static func extensionData(relays: [Self], localPort: UInt16, localIP: String,
                              video: Bool, callee: Bool) -> String? {
        let addresses: [ZaloCallValue] = relays.map {
            .object(["rtp": .string("\($0.rtp.host):\($0.rtp.port)"),
                     "rtcp": .string("\($0.rtcp.host):\($0.rtcp.port)"),
                     "rtpIPv6": .string(""), "rtcpIPv6": .string(""), "tpType": .integer($0.type)])
        }
        let results: [ZaloCallValue] = addresses.map {
            var obj = $0.object
            obj["recv"] = .integer(0); obj["rtt"] = .integer(0); obj["spTcp"] = .integer(1)
            return .object(obj)
        }
        var obj: [String: ZaloCallValue] = [
            "callType": .integer(video ? 1 : 0), "fecTP": .integer(0), "gccAudio": .integer(1),
            "gccEarlyCall": .integer(0), "gccMode": .integer(1), "gccSVLR": .integer(1),
            "maxFT": .integer(60), "newZrtc": .integer(1), "numServers": .integer(callee ? 0 : Int64(relays.count)),
            "p2p": .array([.object(["ip": .string(localIP), "port": .integer(Int64(localPort)), "type": .integer(0)])]),
            "packetMode": .integer(2), "platform": .integer(2), "sP2P": .integer(0),
            "serverAddr": .array(callee ? Array(addresses.prefix(1)) : addresses),
            "spTcp": .integer(1), "srtcp": .integer(0), "srtpMode": .integer(0),
            "supportCallBusy": .integer(1), "supportHevcDecode": .integer(0), "tpType": .integer(0),
            "video": .object(["codec": .array([.object(["name": .string("h264"), "payload": .integer(97)])])])
        ]
        if callee { obj["select2side"] = .integer(1) } else { obj["serverResult"] = .array(results) }
        return ZaloCallValue.object(obj).jsonString.map { $0 + "\n" }
    }

    static let codec = "[{\"dynamicFptime\":0,\"frmPtime\":20,\"name\":\"opus/16000/1\",\"payload\":112}]\n"
}
