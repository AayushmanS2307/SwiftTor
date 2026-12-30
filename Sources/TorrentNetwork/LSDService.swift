import Foundation
import Darwin
import TorrentCore

/// BEP 14 Local Service Discovery (multicast `239.192.152.143:6771`) for LAN peers.
public actor LSDService {
    private static let multicastHost = "239.192.152.143"
    private static let multicastPort: UInt16 = 6771

    private var socketFD: Int32 = -1
    private var receiveTask: Task<Void, Never>?
    private let cookie: String
    private var onDiscovery: (@Sendable (InfoHash, PeerEndpoint) -> Void)?

    public init() {
        self.cookie = String(format: "%08x", UInt32.random(in: 0...UInt32.max))
    }

    public func start(onDiscovery: @escaping @Sendable (InfoHash, PeerEndpoint) -> Void) {
        guard socketFD < 0 else { return }
        self.onDiscovery = onDiscovery

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }

        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = Self.multicastPort.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return
        }

        var mreq = ip_mreq()
        inet_pton(AF_INET, Self.multicastHost, &mreq.imr_multiaddr)
        mreq.imr_interface = in_addr(s_addr: INADDR_ANY)
        setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &mreq, socklen_t(MemoryLayout<ip_mreq>.size))

        var tv = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        self.socketFD = fd

        receiveTask = Task.detached(priority: .utility) { [weak self, fd] in
            var buffer = [UInt8](repeating: 0, count: 2048)
            while !Task.isCancelled {
                var sender = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.recvfrom(fd, &buffer, buffer.count, 0, $0, &senderLen)
                    }
                }
                if count > 0 {
                    let message = String(bytes: buffer.prefix(count), encoding: .utf8) ?? ""
                    var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var addrCopy = sender.sin_addr
                    inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                    let host = String(decoding: ipBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    await self?.handleAnnouncement(message, fromHost: host)
                }
            }
        }
    }

    public func stop() {
        receiveTask?.cancel()
        receiveTask = nil
        if socketFD >= 0 {
            Darwin.close(socketFD)
            socketFD = -1
        }
    }

    public func announce(infoHash: InfoHash, listenPort: UInt16) {
        guard socketFD >= 0, listenPort > 0 else { return }
        let payload = [
            "BT-SEARCH * HTTP/1.1",
            "Host: \(Self.multicastHost):\(Self.multicastPort)",
            "Port: \(listenPort)",
            "Infohash: \(infoHash.hexString)",
            "cookie: \(cookie)",
            "", ""
        ].joined(separator: "\r\n")

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = Self.multicastPort.bigEndian
        inet_pton(AF_INET, Self.multicastHost, &dest.sin_addr)

        let bytes = Data(payload.utf8)
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = Darwin.sendto(socketFD, base, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private func handleAnnouncement(_ text: String, fromHost host: String) {
        guard text.hasPrefix("BT-SEARCH * HTTP/1.1") else { return }
        var port: UInt16?
        var infoHash: InfoHash?
        var incomingCookie: String?

        for line in text.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("port:"), let p = UInt16(line.dropFirst(5).trimmingCharacters(in: .whitespaces)) {
                port = p
            } else if lower.hasPrefix("infohash:") {
                infoHash = InfoHash(string: line.dropFirst(9).trimmingCharacters(in: .whitespaces))
            } else if lower.hasPrefix("cookie:") {
                incomingCookie = line.dropFirst(7).trimmingCharacters(in: .whitespaces)
            }
        }

        if incomingCookie == cookie { return } // Ignore our own echoes
        if let infoHash, let port, port > 0 {
            onDiscovery?(infoHash, PeerEndpoint(host: host, port: port))
        }
    }
}
