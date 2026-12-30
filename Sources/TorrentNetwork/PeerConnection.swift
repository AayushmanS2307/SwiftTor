import Foundation
import Network
import TorrentCore

public enum PeerConnectionError: Error, Sendable, LocalizedError {
    case closed
    case handshakeFailed
    case infoHashMismatch
    case frameTooLarge(Int)
    case connectionFailed(String)
    case proxyFailed(String)

    public var errorDescription: String? {
        switch self {
        case .closed: "Peer connection closed."
        case .handshakeFailed: "Invalid BitTorrent handshake."
        case .infoHashMismatch: "Peer info hash mismatch."
        case .frameTooLarge(let size): "Peer frame exceeded safety cap (\(size) bytes)."
        case .connectionFailed(let msg): msg
        case .proxyFailed(let msg): "SOCKS5 proxy error: \(msg)"
        }
    }
}

/// Async framed TCP BitTorrent peer socket built on `Network.framework`.
/// Supports fail-closed VPN interface binding, optional SOCKS5 remote-DNS tunneling,
/// and optional RC4 stream obfuscation (MSE/PE).
public actor PeerConnection {
    private final class QueuePool: @unchecked Sendable {
        private let lock = NSLock()
        private var index = 0
        private let queues: [DispatchQueue] = (0..<4).map {
            DispatchQueue(label: "com.swifttor.peer.\($0)", qos: .utility)
        }

        func next() -> DispatchQueue {
            lock.lock()
            defer { lock.unlock() }
            let q = queues[index]
            index = (index + 1) % queues.count
            return q
        }
    }

    private static let queuePool = QueuePool()

    private static func nextSharedQueue() -> DispatchQueue {
        queuePool.next()
    }

    public nonisolated let endpoint: PeerEndpoint
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let socks5Config: SOCKS5Config?
    private var buffer = Data()
    private var recvOffset = 0
    private var isStarted = false
    private var isClosed = false
    private var sendCipher: RC4Cipher?
    private var recvCipher: RC4Cipher?

    public init(
        endpoint: PeerEndpoint,
        bindInterfaceName: String? = nil,
        socks5Config: SOCKS5Config? = nil
    ) {
        self.endpoint = endpoint
        self.socks5Config = socks5Config
        self.queue = Self.nextSharedQueue()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let bindingOK = NetworkInterfaceHelper.applyBinding(to: params, interfaceName: bindInterfaceName)
        self.bindingFailed = !bindingOK

        let connectHost = socks5Config?.host ?? endpoint.host
        let connectPort = socks5Config?.port ?? endpoint.port
        let nwPort = NWEndpoint.Port(rawValue: connectPort) ?? .any
        self.connection = NWConnection(host: NWEndpoint.Host(connectHost), port: nwPort, using: params)
    }

    public init(acceptedConnection: NWConnection, endpoint: PeerEndpoint) {
        self.endpoint = endpoint
        self.socks5Config = nil
        self.queue = Self.nextSharedQueue()
        self.connection = acceptedConnection
        self.isStarted = true
        self.bindingFailed = false
    }

    /// Enables symmetric RC4 stream cipher obfuscation (MSE/PE) after key agreement.
    public func enableStreamEncryption(sendKey: Data, recvKey: Data, discardBytes: Int = 1024) {
        var enc = RC4Cipher(key: sendKey)
        enc.discard(discardBytes)
        var dec = RC4Cipher(key: recvKey)
        dec.discard(discardBytes)
        self.sendCipher = enc
        self.recvCipher = dec
    }

    private let bindingFailed: Bool

    public func connect(timeout: TimeInterval = 10) async throws {
        if bindingFailed {
            throw PeerConnectionError.connectionFailed("Bound VPN/network interface is offline (kill switch active).")
        }
        if isStarted { return }
        isStarted = true

        final class ResumeOnce: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            private var timeoutItem: DispatchWorkItem?

            func setTimeoutItem(_ item: DispatchWorkItem) {
                lock.lock()
                if done {
                    lock.unlock()
                    item.cancel()
                    return
                }
                timeoutItem = item
                lock.unlock()
            }

            func fire(_ body: () -> Void) {
                lock.lock()
                guard !done else {
                    lock.unlock()
                    return
                }
                done = true
                let item = timeoutItem
                timeoutItem = nil
                lock.unlock()
                item?.cancel()
                body()
            }
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = ResumeOnce()
            let timeoutItem = DispatchWorkItem {
                once.fire { cont.resume(throwing: PeerConnectionError.connectionFailed("Connection timed out")) }
            }
            once.setTimeoutItem(timeoutItem)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.fire { cont.resume() }
                case .failed(let error):
                    once.fire { cont.resume(throwing: PeerConnectionError.connectionFailed(error.localizedDescription)) }
                case .cancelled:
                    once.fire { cont.resume(throwing: PeerConnectionError.closed) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
        }

        // Perform RFC 1928 / RFC 1929 SOCKS5 remote-DNS CONNECT handshake if configured
        if let socks = socks5Config {
            try await performSOCKS5Handshake(config: socks)
        }
    }

    private func performSOCKS5Handshake(config: SOCKS5Config) async throws {
        let hasAuth = !(config.username ?? "").isEmpty
        try await sendRawUnencrypted(SOCKS5Handshake.buildGreeting(supportsAuth: hasAuth))
        let methodReply = try await readExactlyUnencrypted(2)
        guard methodReply[0] == 0x05 else {
            throw PeerConnectionError.proxyFailed("Invalid SOCKS5 version reply.")
        }
        let chosen = methodReply[1]
        if chosen == 0x02 {
            let authPacket = SOCKS5Handshake.buildAuthPacket(
                username: config.username ?? "",
                password: config.password ?? ""
            )
            try await sendRawUnencrypted(authPacket)
            let authReply = try await readExactlyUnencrypted(2)
            guard authReply[1] == 0x00 else {
                throw PeerConnectionError.proxyFailed("Authentication rejected.")
            }
        } else if chosen != 0x00 {
            throw PeerConnectionError.proxyFailed("No acceptable auth method (\(chosen)).")
        }

        try await sendRawUnencrypted(SOCKS5Handshake.buildConnectRequest(target: endpoint))
        let head = try await readExactlyUnencrypted(4)
        guard SOCKS5Handshake.isConnectReplySuccess(head) else {
            throw PeerConnectionError.proxyFailed("CONNECT rejected (\(head[1])).")
        }
        // Drain bound address bytes depending on ATYP
        switch head[3] {
        case 0x01: _ = try await readExactlyUnencrypted(6) // IPv4 + port
        case 0x04: _ = try await readExactlyUnencrypted(18) // IPv6 + port
        case 0x03:
            let lenByte = try await readExactlyUnencrypted(1)
            _ = try await readExactlyUnencrypted(Int(lenByte[0]) + 2)
        default:
            throw PeerConnectionError.proxyFailed("Unknown ATYP \(head[3]).")
        }
    }

    public func sendHandshake(_ handshake: PeerHandshake) async throws {
        try await sendRaw(handshake.encode())
    }

    public func receiveHandshake() async throws -> PeerHandshake {
        let data = try await readExactly(PeerProtocolConstants.handshakeLength)
        guard let handshake = PeerHandshake.decode(from: data) else {
            throw PeerConnectionError.handshakeFailed
        }
        return handshake
    }

    public func send(_ message: PeerMessage) async throws {
        try await sendRaw(message.encode())
    }

    public func receiveMessage() async throws -> PeerMessage {
        let lenData = try await readExactly(4)
        guard let lengthU32 = lenData.readUInt32BigEndian(at: 0) else {
            throw PeerConnectionError.closed
        }
        let length = Int(lengthU32)
        if length == 0 {
            return .keepAlive
        }
        guard length <= PeerProtocolConstants.maxFrameLength else {
            throw PeerConnectionError.frameTooLarge(length)
        }
        let body = try await readExactly(length)
        guard let msg = PeerMessage.decode(body: body) else {
            return .keepAlive // Ignore unknown message IDs gracefully
        }
        return msg
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
    }

    private func sendRaw(_ data: Data) async throws {
        if sendCipher != nil {
            var wire = data
            sendCipher?.processInPlace(&wire)
            try await sendRawUnencrypted(wire)
        } else {
            try await sendRawUnencrypted(data)
        }
    }

    private func sendRawUnencrypted(_ data: Data) async throws {
        guard !isClosed else { throw PeerConnectionError.closed }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: PeerConnectionError.connectionFailed(error.localizedDescription))
                } else {
                    cont.resume()
                }
            })
        }
    }

    private func readExactly(_ count: Int) async throws -> Data {
        var raw = try await readExactlyUnencrypted(count)
        if recvCipher != nil {
            recvCipher?.processInPlace(&raw)
        }
        return raw
    }

    private func readExactlyUnencrypted(_ count: Int) async throws -> Data {
        while (buffer.count - recvOffset) < count {
            guard !isClosed else { throw PeerConnectionError.closed }
            let needed = max(count - (buffer.count - recvOffset), 1)
            let chunk: Data = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: max(65_536, needed)) { data, _, isComplete, error in
                    if let error {
                        cont.resume(throwing: PeerConnectionError.connectionFailed(error.localizedDescription))
                    } else if let data, !data.isEmpty {
                        cont.resume(returning: data)
                    } else if isComplete {
                        cont.resume(throwing: PeerConnectionError.closed)
                    } else {
                        cont.resume(throwing: PeerConnectionError.closed)
                    }
                }
            }
            buffer.append(chunk)
        }

        let start = buffer.index(buffer.startIndex, offsetBy: recvOffset)
        let end = buffer.index(start, offsetBy: count)
        let slice = Data(buffer[start..<end])
        recvOffset += count
        if recvOffset == buffer.count {
            buffer.removeAll(keepingCapacity: buffer.count <= 262_144)
            recvOffset = 0
        } else if recvOffset >= 65_536 && recvOffset * 2 >= buffer.count {
            buffer.removeSubrange(buffer.startIndex..<buffer.index(buffer.startIndex, offsetBy: recvOffset))
            recvOffset = 0
        }
        return slice
    }
}

/// Incoming TCP peer listener built on `Network.framework`.
public actor PeerListener {
    private var listener: NWListener?
    public private(set) var boundPort: UInt16 = 0
    private let queue = DispatchQueue(label: "com.swifttor.listener", qos: .utility)

    public init() {}

    public func start(
        preferredPort: UInt16 = 0,
        onConnection: @escaping @Sendable (PeerConnection) -> Void
    ) async throws -> UInt16 {
        stop()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = preferredPort == 0 ? .any : (NWEndpoint.Port(rawValue: preferredPort) ?? .any)
        let listener = try NWListener(using: params, on: nwPort)
        self.listener = listener

        listener.newConnectionHandler = { [queue] nwConn in
            let endpoint: PeerEndpoint
            if case .hostPort(let host, let port) = nwConn.endpoint {
                endpoint = PeerEndpoint(host: "\(host)", port: port.rawValue)
            } else {
                endpoint = PeerEndpoint(host: "0.0.0.0", port: 0)
            }
            nwConn.start(queue: queue)
            onConnection(PeerConnection(acceptedConnection: nwConn, endpoint: endpoint))
        }

        let port = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            final class Once: @unchecked Sendable {
                private let lock = NSLock()
                private var fired = false
                func run(_ body: () -> Void) {
                    lock.lock()
                    defer { lock.unlock() }
                    guard !fired else { return }
                    fired = true
                    body()
                }
            }
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run { cont.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let err):
                    once.run { cont.resume(throwing: err) }
                case .cancelled:
                    once.run { cont.resume(throwing: PeerConnectionError.closed) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        self.boundPort = port
        return port
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        boundPort = 0
    }
}
