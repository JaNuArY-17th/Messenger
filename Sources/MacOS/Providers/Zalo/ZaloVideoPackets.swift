import Foundation

enum ZaloVideoPackets {
    /// Split an Annex-B access unit into the fragment format used by Zalo.
    static func fragments(_ unit: Data, keyframe: Bool, limit: Int = 1200) -> [(UInt8, Data)] {
        guard !unit.isEmpty, limit >= 3 else { return [] }
        let type: UInt8 = keyframe ? 98 : 97
        if unit.count <= limit { return [(type, unit)] }
        let parts = (unit.count + limit - 3) / (limit - 2)
        let chunk = (unit.count + parts - 1) / parts
        let count = (unit.count + chunk - 1) / chunk
        return (0..<count).map { index in
            let start = index * chunk
            let end = min(start + chunk, unit.count)
            let flags: UInt8 = (index == 0 ? 0x80 : 0) | (index == count - 1 ? 0x40 : 0)
            return (type, Data([0x1C, flags]) + unit.subdata(in: start..<end))
        }
    }
}

struct ZaloVideoAssembler {
    private var partial = Data()
    private var lastSequence: UInt16?
    private let maxBytes = 4 * 1024 * 1024

    mutating func push(_ payload: Data, sequence: UInt16) -> Data? {
        let bytes = [UInt8](payload)
        guard !bytes.isEmpty else { return nil }
        if bytes.starts(with: [0, 0, 0, 1]) || bytes.starts(with: [0, 0, 1]) {
            partial.removeAll(); lastSequence = nil
            return payload
        }
        guard bytes.count > 2, bytes[0] & 0x1F == 28, bytes[1] & 0x1F == 0 else { return nil }
        let flags = bytes[1]
        if flags & 0x80 != 0 { partial = Data(bytes.dropFirst(2)) }
        else {
            guard !partial.isEmpty, let lastSequence, lastSequence &+ 1 == sequence else {
                partial.removeAll(); self.lastSequence = nil; return nil
            }
            partial.append(contentsOf: bytes.dropFirst(2))
        }
        lastSequence = sequence
        guard partial.count <= maxBytes else { partial.removeAll(); return nil }
        if flags & 0x40 != 0 {
            let result = partial
            partial.removeAll(); lastSequence = nil
            return result
        }
        return nil
    }
}

final class ZaloVideoReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "zalo.call.video.assembly")
    private var assemblers: [UInt32: ZaloVideoAssembler] = [:]
    private var codecs: [UInt32: ZaloVideoCodec] = [:]
    private let onImage: @Sendable (UInt32, ZaloVideoFrame) -> Void
    private var stopped = false

    init(onImage: @escaping @Sendable (UInt32, ZaloVideoFrame) -> Void) {
        self.onImage = onImage
    }

    func receive(_ data: Data, sequence: UInt16, source: UInt32) {
        queue.async {
            guard !self.stopped, self.assemblers[source] != nil || self.assemblers.count < 64 else { return }
            var assembler = self.assemblers[source] ?? ZaloVideoAssembler()
            let unit = assembler.push(data, sequence: sequence)
            self.assemblers[source] = assembler
            guard let unit else { return }
            if self.codecs[source] == nil {
                let callback = self.onImage
                self.codecs[source] = ZaloVideoCodec(onEncoded: { _, _ in }, onImage: { callback(source, $0) })
            }
            self.codecs[source]?.decode(unit)
        }
    }

    func stop() {
        queue.sync {
            stopped = true
            for codec in codecs.values { codec.stop() }
            codecs.removeAll(); assemblers.removeAll()
        }
    }
}
