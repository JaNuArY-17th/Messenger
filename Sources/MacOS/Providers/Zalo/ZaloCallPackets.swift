import Foundation

/// Wire formats used by Zalo's call relay. Integer byte order differs between
/// relay control packets and the RTP carried inside relay frames.
enum ZaloCallPackets {
    private static func little<T: FixedWidthInteger>(_ value: T) -> Data {
        var value = value.littleEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }

    private static func big<T: FixedWidthInteger>(_ value: T) -> Data {
        var value = value.bigEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }

    private static func header(type: UInt8, sequence: UInt32 = 0, sender: UInt32,
                               token: UInt32 = 0, command: UInt16, subcommand: UInt8) -> Data {
        var data = Data([1, type])
        data.append(little(UInt32(0)))
        data.append(little(sequence))
        data.append(little(sender))
        data.append(little(token))
        data.append(little(command))
        data.append(subcommand)
        return data
    }

    private static func shortString(_ string: String) -> Data? {
        let bytes = Data(string.utf8)
        guard bytes.count <= Int(UInt16.max) else { return nil }
        return little(UInt16(bytes.count)) + bytes
    }

    static func directInit(caller: Bool, sender: UInt32, partner: UInt32,
                           call: UInt32, session: String, subcommand: UInt8 = 2) -> Data? {
        guard let text = shortString(session) else { return nil }
        return header(type: 0x7E, sender: sender, command: caller ? 11 : 12, subcommand: subcommand)
            + little(call) + little(partner) + text
    }

    static func groupInit(sender: UInt32, call: UInt32, group: UInt32, session: String) -> Data? {
        guard let text = shortString(session) else { return nil }
        return header(type: 0x7E, sender: sender, command: 11, subcommand: 4)
            + little(call) + little(group) + text + Data([4, 0, 0, 3, 1, 1])
    }

    static func groupPing(sender: UInt32, token: UInt32, call: UInt32, group: UInt32, session: String) -> Data? {
        guard let text = shortString(session) else { return nil }
        return header(type: 0x7E, sender: sender, token: token, command: 0x33, subcommand: 1)
            + little(call) + little(group) + text + Data([3, 0, 0, 3, 1])
    }

    static func groupEnd(sender: UInt32, token: UInt32, call: UInt32) -> Data {
        header(type: 0x7E, sender: sender, token: token, command: 3, subcommand: 1) + little(call)
    }

    static func groupSubscribe(sender: UInt32, token: UInt32, sequence: UInt32, users: [UInt32]) -> Data {
        let ids = Array(users.prefix(32))
        var body = Data([UInt8(ids.count)])
        for id in ids { body.append(little(id)); body.append(0) }
        return header(type: 1, sequence: sequence, sender: sender, token: token, command: 32, subcommand: 13)
            + little(UInt16(body.count)) + body
    }

    static func groupLayers(sender: UInt32, token: UInt32, sequence: UInt32) -> Data {
        var body = Data([3])
        for (quality, rate, width, height) in [(UInt8(0), UInt32(120), UInt16(160), UInt16(120)),
                                             (3, 300, 320, 240), (6, 600, 640, 480)] {
            body.append(quality); body.append(little(rate)); body.append(little(width)); body.append(little(height))
        }
        return header(type: 1, sequence: sequence, sender: sender, token: token, command: 32, subcommand: 12)
            + little(UInt16(body.count)) + body
    }

    static func ping(sender: UInt32, call: UInt32, session: String) -> Data? {
        guard let text = shortString(session) else { return nil }
        return header(type: 1, sender: sender, token: call, command: 2, subcommand: 1) + text
    }

    static func echo(sequence: UInt32, timestamp: String) -> Data? {
        guard let text = shortString(timestamp) else { return nil }
        return header(type: 1, sequence: sequence, sender: 0x003E9765,
                      token: 0x012F833C, command: 5, subcommand: 0) + text
    }

    static func end(sender: UInt32, call: UInt32, session: String) -> Data? {
        let text = Data(session.utf8)
        guard text.count <= Int(UInt32.max) else { return nil }
        return header(type: 1, sender: sender, token: call, command: 32, subcommand: 9)
            + little(UInt32(text.count)) + text
    }

    static func groupRTP(payloadType: UInt8, marker: Bool, sequence: UInt16, timestamp: UInt32,
                         source: UInt32, picture: UInt16, video: Bool, payload: Data) -> Data? {
        guard payloadType < 128, !payload.isEmpty else { return nil }
        var packet = Data([0x90, payloadType | (marker ? 0x80 : 0)])
            + big(sequence) + big(timestamp) + big(source)
        let seconds = Date().timeIntervalSince1970 + 2_208_988_800
        let whole = UInt32(truncatingIfNeeded: UInt64(seconds))
        let frac = min(max(seconds - floor(seconds), 0), 1 - 1e-12)
        let fraction = UInt32(truncatingIfNeeded: UInt64(frac * 4_294_967_296))
        packet.append(contentsOf: [0xBE, 0xDE, 0, video ? 5 : 3])
        if video {
            let abs = (timestamp / 3) & 0x00FF_FFFF
            packet.append(0x32); packet.append(contentsOf: big(abs).suffix(3))
            packet.append(0x51); packet.append(big(sequence &+ 1))
            packet.append(contentsOf: [0xC2, 0]); packet.append(big(picture))
        } else {
            packet.append(contentsOf: [0x20, 0x4A])
        }
        packet.append(0xD6); packet.append(contentsOf: big(whole).suffix(3))
        packet.append(big(fraction))
        packet.append(contentsOf: video ? [0] : [0, 0])
        packet.append(payload)
        return packet
    }

    static func rtp(payloadType: UInt8, marker: Bool, sequence: UInt16,
                    timestamp: UInt32, source: UInt32, payload: Data) -> Data? {
        guard payloadType < 128, !payload.isEmpty else { return nil }
        return Data([0x80, payloadType | (marker ? 0x80 : 0)])
            + big(sequence) + big(timestamp) + big(source) + payload
    }

    static func rtpMetadata(_ wire: Data) -> (type: UInt8, sequence: UInt16, source: UInt32)? {
        let bytes = [UInt8](wire)
        guard rtpPayload(wire) != nil else { return nil }
        let offset: Int
        switch bytes[0] {
        case 4, 7, 14: offset = 1
        case 3, 5, 13, 15: offset = 5
        case 0x7F: offset = 9
        case 2: offset = 25
        default: offset = 0
        }
        guard bytes.count >= offset + 12 else { return nil }
        let source = (8..<12).reduce(UInt32(0)) { ($0 << 8) | UInt32(bytes[offset + $1]) }
        return (bytes[offset + 1] & 0x7F, UInt16(bytes[offset + 2]) << 8 | UInt16(bytes[offset + 3]), source)
    }

    /// Reject truncated extensions, CSRC lists and invalid padding before
    /// returning an encoded audio/video payload.
    static func rtpPayload(_ wire: Data) -> Data? {
        let bytes = [UInt8](wire)
        guard bytes.count >= 12 else { return nil }
        let offset: Int
        switch bytes[0] {
        case 4, 7, 14: offset = 1
        case 3, 5, 13, 15: offset = 5
        case 0x7F:
            guard bytes.count > 9, (6...10).contains(Int(bytes[7]) | Int(bytes[8]) << 8) else { return nil }
            offset = 9
        case 2:
            guard bytes.count > 25, bytes[18] == 0x32, bytes[19] == 0 else { return nil }
            offset = 25
        default: offset = 0
        }
        guard bytes.count >= offset + 12, bytes[offset] & 0xC0 == 0x80 else { return nil }
        let flags = bytes[offset]
        var start = offset + 12 + Int(flags & 15) * 4
        guard start <= bytes.count else { return nil }
        if flags & 0x10 != 0 {
            guard start + 4 <= bytes.count else { return nil }
            let words = Int(bytes[start + 2]) << 8 | Int(bytes[start + 3])
            start += 4 + words * 4
        }
        var end = bytes.count
        guard start < end else { return nil }
        if flags & 0x20 != 0 {
            let padding = Int(bytes[end - 1])
            guard padding > 0, padding < end - start else { return nil }
            end -= padding
        }
        return Data(bytes[start..<end])
    }
}
