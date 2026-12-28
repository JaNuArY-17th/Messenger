import Darwin
import Foundation

struct ZaloRelayAddress: Equatable, Sendable {
    let host: String
    let port: UInt16

    init?(_ address: String) {
        let parts = address.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let port = UInt16(parts[1]), port > 0 else { return nil }
        var ip = in_addr()
        guard inet_pton(AF_INET, String(parts[0]), &ip) == 1 else { return nil }
        self.host = String(parts[0])
        self.port = port
    }

    fileprivate var socketAddress: sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        _ = inet_pton(AF_INET, host, &address.sin_addr)
        return address
    }
}

enum ZaloUDPError: Error { case socket, bind, address, closed, send }

// One socket is retained from the relay probe through the media session so
// the relay observes the same local port. Received packets are restricted to
// the negotiated relay addresses.
final class ZaloCallUDPTransport: @unchecked Sendable {
    let localPort: UInt16
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "zalo.call.udp")
    private let source: DispatchSourceRead
    private var descriptor: Int32
    private let peers: Set<String>

    init(peers: [ZaloRelayAddress], receive: @escaping @Sendable (Data, ZaloRelayAddress) -> Void) throws {
        guard !peers.isEmpty else { throw ZaloUDPError.address }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw ZaloUDPError.socket }
        var local = sockaddr_in()
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        local.sin_family = sa_family_t(AF_INET)
        local.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { Darwin.close(fd); throw ZaloUDPError.bind }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else { Darwin.close(fd); throw ZaloUDPError.address }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        localPort = UInt16(bigEndian: local.sin_port)
        descriptor = fd
        self.peers = Set(peers.map { "\($0.host):\($0.port)" })
        let allowed = self.peers
        let receiveBuffer = UDPReceiveBuffer()
        let readSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source = readSource
        readSource.setEventHandler {
            while true {
                var remote = sockaddr_in()
                var size = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &remote) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { addressPtr in
                        receiveBuffer.bytes.withUnsafeMutableBytes { bufPtr in
                            recvfrom(fd, bufPtr.baseAddress, bufPtr.count, 0, addressPtr, &size)
                        }
                    }
                }
                guard count > 0 else { break }
                var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var ip = remote.sin_addr
                guard inet_ntop(AF_INET, &ip, &buffer, socklen_t(buffer.count)) != nil else { continue }
                let host = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                let port = UInt16(bigEndian: remote.sin_port)
                let key = "\(host):\(port)"
                guard allowed.contains(key), let peer = ZaloRelayAddress(key) else { continue }
                receive(Data(receiveBuffer.bytes.prefix(count)), peer)
            }
        }
        readSource.setCancelHandler { Darwin.close(fd) }
        readSource.resume()
    }

    func send(_ data: Data, to peer: ZaloRelayAddress) throws {
        let key = "\(peer.host):\(peer.port)"
        guard peers.contains(key), !data.isEmpty, data.count <= 65507 else { throw ZaloUDPError.address }
        try lock.withLock {
            guard descriptor >= 0 else { throw ZaloUDPError.closed }
            var address = peer.socketAddress
            let written = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                    data.withUnsafeBytes { sendto(descriptor, $0.baseAddress, $0.count, 0, pointer,
                                                   socklen_t(MemoryLayout<sockaddr_in>.size)) }
                }
            }
            guard written == data.count else { throw ZaloUDPError.send }
        }
    }

    func close() {
        lock.withLock {
            guard descriptor >= 0 else { return }
            descriptor = -1
            source.cancel()
        }
    }

    deinit { close() }
}

/// Reusable 64 KB packet buffer confined to `ZaloCallUDPTransport`'s serial read queue.
private final class UDPReceiveBuffer: @unchecked Sendable {
    var bytes = [UInt8](repeating: 0, count: 65535)
}
