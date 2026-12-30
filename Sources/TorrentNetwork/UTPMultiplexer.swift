import Foundation
import Darwin
import TorrentCore

/// Lightweight BEP 29 uTP UDP socket multiplexer using `UTPHeader` and `LEDBATController`.
/// Supports multiplexed connection IDs, SYN/STATE/DATA/FIN framing, and delay-based congestion pacing.
public actor UTPMultiplexer {
    public struct ConnectionState: Sendable {
        public let endpoint: PeerEndpoint
        public let recvConnectionID: UInt16
        public let sendConnectionID: UInt16
        public var seqNumber: UInt16
        public var ackNumber: UInt16
        public var ledbat = LEDBATController()
        public var isOpen: Bool = true
        public var lastTimestampDiff: UInt32 = 0
    }

    private var socketFD: Int32 = -1
    private var receiveTask: Task<Void, Never>?
    private var connections: [UInt16: ConnectionState] = [:]
    private let maxConnections = 512
    private var onData: (@Sendable (UInt16, Data) -> Void)?
    public private(set) var boundPort: UInt16 = 0

    public init() {}

    public func start(port: UInt16 = 0, onData: @escaping @Sendable (UInt16, Data) -> Void) -> UInt16 {
        stop()
        self.onData = onData

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return 0 }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return 0
        }

        var local = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        let actualPort = UInt16(bigEndian: local.sin_port)

        var tv = timeval(tv_sec: 0, tv_usec: 300_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        self.socketFD = fd
        self.boundPort = actualPort

        receiveTask = Task.detached(priority: .utility) { [weak self, fd] in
            var buffer = [UInt8](repeating: 0, count: 65_535)
            var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            while !Task.isCancelled {
                var sender = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let count = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.recvfrom(fd, &buffer, buffer.count, 0, $0, &senderLen)
                    }
                }
                if count >= UTPHeader.byteLength {
                    let data = Data(bytes: buffer, count: count)
                    var addrCopy = sender.sin_addr
                    inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                    let host = ipBuf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                    let port = UInt16(bigEndian: sender.sin_port)
                    await self?.handlePacket(data, from: PeerEndpoint(host: host, port: port))
                }
            }
        }
        return actualPort
    }

    public func stop() {
        receiveTask?.cancel()
        receiveTask = nil
        if socketFD >= 0 {
            Darwin.close(socketFD)
            socketFD = -1
        }
        connections.removeAll()
        onData = nil
        boundPort = 0
    }

    public func openConnection(to endpoint: PeerEndpoint) -> UInt16 {
        guard connections.count < maxConnections else { return 0 }
        var recvID = UInt16.random(in: 1...(UInt16.max - 1))
        var attempts = 0
        while connections[recvID] != nil && attempts < 16 {
            recvID = UInt16.random(in: 1...(UInt16.max - 1))
            attempts += 1
        }
        guard connections[recvID] == nil else { return 0 }
        let sendID = recvID &+ 1
        let state = ConnectionState(
            endpoint: endpoint,
            recvConnectionID: recvID,
            sendConnectionID: sendID,
            seqNumber: 1,
            ackNumber: 0
        )
        connections[recvID] = state
        let syn = UTPHeader(
            type: .syn,
            connectionID: recvID,
            timestampMicroseconds: Self.nowMicroseconds(),
            timestampDiffMicroseconds: 0,
            windowSize: UInt32(state.ledbat.windowBytes),
            sequenceNumber: 1,
            ackNumber: 0
        )
        sendRaw(syn.encode(), to: endpoint)
        return recvID
    }

    public func sendData(connectionID: UInt16, payload: Data) {
        guard var conn = connections[connectionID], conn.isOpen else { return }
        conn.seqNumber = conn.seqNumber &+ 1
        let header = UTPHeader(
            type: .data,
            connectionID: conn.sendConnectionID,
            timestampMicroseconds: Self.nowMicroseconds(),
            timestampDiffMicroseconds: conn.lastTimestampDiff,
            windowSize: UInt32(conn.ledbat.windowBytes),
            sequenceNumber: conn.seqNumber,
            ackNumber: conn.ackNumber
        )
        connections[connectionID] = conn
        var packet = header.encode()
        packet.append(payload)
        sendRaw(packet, to: conn.endpoint)
    }

    public func closeConnection(connectionID: UInt16) {
        guard let conn = connections.removeValue(forKey: connectionID) else { return }
        let fin = UTPHeader(
            type: .fin,
            connectionID: conn.sendConnectionID,
            timestampMicroseconds: Self.nowMicroseconds(),
            timestampDiffMicroseconds: conn.lastTimestampDiff,
            windowSize: 0,
            sequenceNumber: conn.seqNumber &+ 1,
            ackNumber: conn.ackNumber
        )
        sendRaw(fin.encode(), to: conn.endpoint)
    }

    public func activeConnectionCount() -> Int {
        connections.count
    }

    private func handlePacket(_ data: Data, from endpoint: PeerEndpoint) {
        guard let header = UTPHeader.decode(from: data) else { return }
        let nowUS = Self.nowMicroseconds()
        let diff = nowUS &- header.timestampMicroseconds

        switch header.type {
        case .syn:
            guard connections.count < maxConnections else { return }
            let recvID = header.connectionID &+ 1
            guard connections[recvID] == nil else { return }
            let state = ConnectionState(
                endpoint: endpoint,
                recvConnectionID: recvID,
                sendConnectionID: header.connectionID,
                seqNumber: UInt16.random(in: 1...5000),
                ackNumber: header.sequenceNumber,
                lastTimestampDiff: diff
            )
            connections[recvID] = state
            let reply = UTPHeader(
                type: .state,
                connectionID: header.connectionID,
                timestampMicroseconds: nowUS,
                timestampDiffMicroseconds: diff,
                windowSize: UInt32(state.ledbat.windowBytes),
                sequenceNumber: state.seqNumber,
                ackNumber: header.sequenceNumber
            )
            sendRaw(reply.encode(), to: endpoint)

        case .state:
            if var conn = connections[header.connectionID] {
                conn.lastTimestampDiff = diff
                conn.ledbat.onAck(oneWayDelayMicroseconds: diff, bytesAcked: 1400)
                connections[header.connectionID] = conn
            }

        case .data:
            if var conn = connections[header.connectionID] {
                conn.ackNumber = header.sequenceNumber
                conn.lastTimestampDiff = diff
                connections[header.connectionID] = conn
                let payload = Data(data.dropFirst(UTPHeader.byteLength))
                let ack = UTPHeader(
                    type: .state,
                    connectionID: conn.sendConnectionID,
                    timestampMicroseconds: nowUS,
                    timestampDiffMicroseconds: diff,
                    windowSize: UInt32(conn.ledbat.windowBytes),
                    sequenceNumber: conn.seqNumber,
                    ackNumber: conn.ackNumber
                )
                sendRaw(ack.encode(), to: conn.endpoint)
                if !payload.isEmpty {
                    onData?(header.connectionID, payload)
                }
            }

        case .fin, .reset:
            connections.removeValue(forKey: header.connectionID)
        }
    }

    private func sendRaw(_ data: Data, to endpoint: PeerEndpoint) {
        guard socketFD >= 0 else { return }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = endpoint.port.bigEndian
        guard inet_pton(AF_INET, endpoint.host, &addr.sin_addr) == 1 else { return }
        let fd = socketFD
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    _ = Darwin.sendto(fd, base, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    private static func nowMicroseconds() -> UInt32 {
        var tv = timeval()
        gettimeofday(&tv, nil)
        let us = UInt64(tv.tv_sec) * 1_000_000 + UInt64(tv.tv_usec)
        return UInt32(truncatingIfNeeded: us)
    }
}
