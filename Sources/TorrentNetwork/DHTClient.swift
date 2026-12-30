import Foundation
import CryptoKit
import Darwin
import Bencode
import TorrentCore

/// Lightweight BEP 5 Kademlia DHT node for trackerless peer discovery and magnet links.
public actor DHTClient {
    public struct NodeEntry: Sendable, Hashable {
        public let id: Data
        public let endpoint: PeerEndpoint
    }

    public static let defaultBootstrapNodes: [PeerEndpoint] = [
        PeerEndpoint(host: "router.bittorrent.com", port: 6881),
        PeerEndpoint(host: "dht.transmissionbt.com", port: 6881),
        PeerEndpoint(host: "router.utorrent.com", port: 6881)
    ]

    public private(set) var nodeID: Data
    public private(set) var isRunning = false
    public private(set) var routingNodeCount = 0
    public private(set) var bep42RejectedCount = 0
    public var enforceBEP42: Bool = false

    private var socketFD: Int32 = -1
    private var socketGeneration: UInt64 = 0
    private var receiveTask: Task<Void, Never>?
    private var nodes: [NodeEntry] = []
    private var nodeSet: Set<NodeEntry> = []
    private var nodeHead: Int = 0
    private let maxNodes = 256
    private let maxWaiters = 512
    private let maxTokens = 512
    private let maxStoredItems = 256
    private var pendingPeerWaiters: [Data: (InfoHash, @Sendable ([PeerEndpoint]) -> Void)] = [:]
    private var activeTokens: [String: Data] = [:]
    private var storedItems: [Data: DHTStoredItem] = [:]
    private var pendingItemWaiters: [Data: @Sendable (DHTStoredItem?) -> Void] = [:]

    public init(nodeID: Data? = nil) {
        if let nodeID, nodeID.count == 20 {
            self.nodeID = nodeID
        } else {
            self.nodeID = Data((0..<20).map { _ in UInt8.random(in: 0...255) })
        }
    }

    public func start(port: UInt16 = 0) {
        guard !isRunning else { return }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            Darwin.close(fd)
            return
        }

        // Set 500ms receive timeout so cancellation stops cleanly
        var tv = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        self.socketFD = fd
        self.socketGeneration &+= 1
        self.isRunning = true

        receiveTask = Task.detached(priority: .utility) { [weak self, fd] in
            var buffer = [UInt8](repeating: 0, count: 65_535)
            while !Task.isCancelled {
                var sender = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let received = withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.recvfrom(fd, &buffer, buffer.count, 0, $0, &senderLen)
                    }
                }
                if received > 0 {
                    let data = Data(bytes: buffer, count: received)
                    var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var addrCopy = sender.sin_addr
                    inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                    let host = ipBuf.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
                    let port = UInt16(bigEndian: sender.sin_port)
                    await self?.handlePacket(data, from: PeerEndpoint(host: host, port: port))
                }
            }
        }

        // Bootstrap asynchronously
        Task.detached(priority: .utility) { [weak self] in
            await self?.bootstrap()
        }
    }

    public func stop() {
        isRunning = false
        socketGeneration &+= 1
        receiveTask?.cancel()
        receiveTask = nil
        if socketFD >= 0 {
            Darwin.close(socketFD)
            socketFD = -1
        }
        pendingPeerWaiters.removeAll()
        pendingItemWaiters.removeAll()
        activeTokens.removeAll()
    }

    public func findPeers(for infoHash: InfoHash, onPeers: @escaping @Sendable ([PeerEndpoint]) -> Void) {
        guard isRunning else { return }
        if nodes.isEmpty {
            for boot in Self.defaultBootstrapNodes {
                sendGetPeers(infoHash: infoHash, to: boot, onPeers: onPeers)
            }
        } else {
            let closest = closestNodes(to: infoHash.bytes, limit: 16)
            for node in closest {
                sendGetPeers(infoHash: infoHash, to: node.endpoint, onPeers: onPeers)
            }
        }
    }

    private func bootstrap() {
        for boot in Self.defaultBootstrapNodes {
            let tx = randomTxID()
            let msg: BencodeValue = .dictionary([
                Data("t".utf8): .bytes(tx),
                Data("y".utf8): .bytes(Data("q".utf8)),
                Data("q".utf8): .bytes(Data("find_node".utf8)),
                Data("a".utf8): .dictionary([
                    Data("id".utf8): .bytes(nodeID),
                    Data("target".utf8): .bytes(nodeID)
                ])
            ])
            sendPacket(BencodeEncoder().encode(msg), to: boot)
        }
    }

    private func sendGetPeers(
        infoHash: InfoHash,
        to endpoint: PeerEndpoint,
        onPeers: @escaping @Sendable ([PeerEndpoint]) -> Void
    ) {
        let tx = randomTxID()
        if pendingPeerWaiters.count >= maxWaiters {
            if let oldestKey = pendingPeerWaiters.keys.first {
                pendingPeerWaiters.removeValue(forKey: oldestKey)
            }
        }
        pendingPeerWaiters[tx] = (infoHash, onPeers)
        let msg: BencodeValue = .dictionary([
            Data("t".utf8): .bytes(tx),
            Data("y".utf8): .bytes(Data("q".utf8)),
            Data("q".utf8): .bytes(Data("get_peers".utf8)),
            Data("a".utf8): .dictionary([
                Data("id".utf8): .bytes(nodeID),
                Data("info_hash".utf8): .bytes(infoHash.bytes)
            ])
        ])
        sendPacket(BencodeEncoder().encode(msg), to: endpoint)
    }

    private func handlePacket(_ data: Data, from endpoint: PeerEndpoint) {
        guard let decoded = try? BencodeDecoder().decode(data),
              let y = decoded["y"]?.stringValue else { return }

        if y == "r", let r = decoded["r"], let tx = decoded["t"]?.dataValue {
            // Remember responder node
            if let remoteID = r["id"]?.dataValue, remoteID.count == 20 {
                insertNode(NodeEntry(id: remoteID, endpoint: endpoint))
            }
            if let token = r["token"]?.dataValue {
                if activeTokens.count >= maxTokens, activeTokens[endpoint.description] == nil,
                   let victim = activeTokens.keys.first {
                    activeTokens.removeValue(forKey: victim)
                }
                activeTokens[endpoint.description] = token
            }

            let waiter = pendingPeerWaiters.removeValue(forKey: tx)
            let itemWaiter = pendingItemWaiters.removeValue(forKey: tx)

            // BEP 44 `get` response handling
            if let v = r["v"] {
                let seq = r["seq"]?.integerValue
                let pub = r["k"]?.dataValue
                let sig = r["sig"]?.dataValue
                let encoded = BencodeEncoder().encode(v)
                var target = Data()
                if let pub {
                    var keyInput = Data()
                    keyInput.append(pub)
                    target = Data(Insecure.SHA1.hash(data: keyInput))
                } else {
                    target = Data(Insecure.SHA1.hash(data: encoded))
                }
                let item = DHTStoredItem(target: target, value: v, sequence: seq, publicKey: pub, signature: sig)
                if item.verify() {
                    if storedItems.count >= maxStoredItems, storedItems[target] == nil,
                       let victim = storedItems.keys.first {
                        storedItems.removeValue(forKey: victim)
                    }
                    storedItems[target] = item
                    itemWaiter?(item)
                } else {
                    itemWaiter?(nil)
                }
            }

            // Parse discovered peers
            if let values = r["values"]?.listValue {
                var discovered: [PeerEndpoint] = []
                for entry in values {
                    if let compact = entry.dataValue, compact.count == 6 {
                        discovered.append(contentsOf: ExtendedProtocol.parseCompactIPv4Peers(compact))
                    }
                }
                if !discovered.isEmpty {
                    waiter?.1(discovered)
                }
            }

            // Parse compact closer nodes (`nodes` = 26 bytes each: 20 id + 4 ip + 2 port)
            if let compactNodes = r["nodes"]?.dataValue {
                let newNodes = Self.parseCompactNodes(compactNodes)
                for node in newNodes {
                    insertNode(node)
                }
                if let (infoHash, callback) = waiter {
                    let next = newNodes.sorted {
                        Self.xorDistanceLess(a: $0.id, b: $1.id, target: infoHash.bytes)
                    }.prefix(4)
                    for candidate in next {
                        sendGetPeers(infoHash: infoHash, to: candidate.endpoint, onPeers: callback)
                    }
                }
            }
        } else if y == "q", let q = decoded["q"]?.stringValue, let tx = decoded["t"]?.dataValue {
            // Minimal polite KRPC responses for ping / find_node
            if q == "ping" {
                let reply: BencodeValue = .dictionary([
                    Data("t".utf8): .bytes(tx),
                    Data("y".utf8): .bytes(Data("r".utf8)),
                    Data("r".utf8): .dictionary([Data("id".utf8): .bytes(nodeID)])
                ])
                sendPacket(BencodeEncoder().encode(reply), to: endpoint)
            } else if q == "find_node", let target = decoded["a"]?["target"]?.dataValue, target.count == 20 {
                let closest = closestNodes(to: target, limit: 8)
                let reply: BencodeValue = .dictionary([
                    Data("t".utf8): .bytes(tx),
                    Data("y".utf8): .bytes(Data("r".utf8)),
                    Data("r".utf8): .dictionary([
                        Data("id".utf8): .bytes(nodeID),
                        Data("nodes".utf8): .bytes(Self.encodeCompactNodes(closest))
                    ])
                ])
                sendPacket(BencodeEncoder().encode(reply), to: endpoint)
            }
        }
    }

    private func sendPacket(_ data: Data, to endpoint: PeerEndpoint) {
        guard socketFD >= 0 else { return }
        let fd = socketFD
        let gen = socketGeneration

        // Fast-path dotted IPv4 literals synchronously via inet_pton without blocking on getaddrinfo.
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = endpoint.port.bigEndian
        if inet_pton(AF_INET, endpoint.host, &addr.sin_addr) == 1 {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        _ = Darwin.sendto(fd, base, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            return
        }

        Task.detached(priority: .utility) { [weak self] in
            var hints = addrinfo()
            hints.ai_family = AF_INET
            hints.ai_socktype = SOCK_DGRAM
            var res: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(endpoint.host, String(endpoint.port), &hints, &res)
            guard status == 0, let addrInfo = res, let rawAddr = addrInfo.pointee.ai_addr else {
                if res != nil { freeaddrinfo(res) }
                return
            }
            let addrBytes = Data(bytes: rawAddr, count: Int(addrInfo.pointee.ai_addrlen))
            freeaddrinfo(res)
            guard let self else { return }
            await self.sendResolvedPacket(data, generation: gen, fd: fd, addrBytes: addrBytes)
        }
    }

    private func sendResolvedPacket(_ data: Data, generation: UInt64, fd: Int32, addrBytes: Data) {
        guard isRunning, socketGeneration == generation, socketFD == fd, !addrBytes.isEmpty else { return }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            addrBytes.withUnsafeBytes { addrRaw in
                guard let addrPtr = addrRaw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return }
                _ = Darwin.sendto(fd, base, data.count, 0, addrPtr, socklen_t(addrBytes.count))
            }
        }
    }

    public func setEnforceBEP42(_ enabled: Bool) {
        self.enforceBEP42 = enabled
    }

    /// Re-keys the local DHT node ID per BEP 42 once external IPv4 is detected.
    public func applyBEP42Identity(externalIPv4: String) {
        if let secureID = DHTSecurity.generateNodeID(forIPv4: externalIPv4) {
            self.nodeID = secureID
        }
    }

    /// Stores a verified BEP 44 item locally and announces it to the closest known DHT nodes.
    public func putItem(_ item: DHTStoredItem) {
        guard item.verify() else { return }
        if storedItems.count >= maxStoredItems, storedItems[item.target] == nil,
           let victim = storedItems.keys.first {
            storedItems.removeValue(forKey: victim)
        }
        storedItems[item.target] = item
        guard isRunning else { return }
        let closest = closestNodes(to: item.target, limit: 8)
        for node in closest {
            guard let token = activeTokens[node.endpoint.description] else { continue }
            var args: [Data: BencodeValue] = [
                Data("id".utf8): .bytes(nodeID),
                Data("token".utf8): .bytes(token),
                Data("v".utf8): item.value
            ]
            if let seq = item.sequence, let pub = item.publicKey, let sig = item.signature {
                args[Data("seq".utf8)] = .integer(seq)
                args[Data("k".utf8)] = .bytes(pub)
                args[Data("sig".utf8)] = .bytes(sig)
                if let salt = item.salt {
                    args[Data("salt".utf8)] = .bytes(salt)
                }
            }
            let msg: BencodeValue = .dictionary([
                Data("t".utf8): .bytes(randomTxID()),
                Data("y".utf8): .bytes(Data("q".utf8)),
                Data("q".utf8): .bytes(Data("put".utf8)),
                Data("a".utf8): .dictionary(args)
            ])
            sendPacket(BencodeEncoder().encode(msg), to: node.endpoint)
        }
    }

    /// Retrieves a BEP 44 item (local cache first, otherwise queries closest DHT nodes).
    public func getItem(target: Data, onResult: @escaping @Sendable (DHTStoredItem?) -> Void) {
        if let cached = storedItems[target] {
            onResult(cached)
            return
        }
        guard isRunning else {
            onResult(nil)
            return
        }
        let closest = closestNodes(to: target, limit: 8)
        guard !closest.isEmpty else {
            onResult(nil)
            return
        }
        for node in closest {
            let tx = randomTxID()
            if pendingItemWaiters.count >= maxWaiters,
               let victim = pendingItemWaiters.keys.first {
                pendingItemWaiters.removeValue(forKey: victim)
            }
            pendingItemWaiters[tx] = onResult
            let msg: BencodeValue = .dictionary([
                Data("t".utf8): .bytes(tx),
                Data("y".utf8): .bytes(Data("q".utf8)),
                Data("q".utf8): .bytes(Data("get".utf8)),
                Data("a".utf8): .dictionary([
                    Data("id".utf8): .bytes(nodeID),
                    Data("target".utf8): .bytes(target)
                ])
            ])
            sendPacket(BencodeEncoder().encode(msg), to: node.endpoint)
        }
    }

    private func insertNode(_ entry: NodeEntry) {
        guard entry.id != nodeID else { return }
        if enforceBEP42 && !DHTSecurity.isValid(nodeID: entry.id, forIPv4: entry.endpoint.host) {
            bep42RejectedCount += 1
            return
        }
        guard nodeSet.insert(entry).inserted else { return }
        if nodes.count < maxNodes {
            nodes.append(entry)
        } else {
            let evicted = nodes[nodeHead]
            nodeSet.remove(evicted)
            nodes[nodeHead] = entry
            nodeHead = (nodeHead + 1) % maxNodes
        }
        routingNodeCount = nodes.count
    }

    private func closestNodes(to target: Data, limit: Int) -> [NodeEntry] {
        guard limit > 0, !nodes.isEmpty else { return [] }
        if nodes.count <= limit {
            return nodes.sorted { Self.xorDistanceLess(a: $0.id, b: $1.id, target: target) }
        }
        var best: [NodeEntry] = []
        best.reserveCapacity(limit)
        for entry in nodes {
            if best.count == limit && !Self.xorDistanceLess(a: entry.id, b: best[limit - 1].id, target: target) {
                continue
            }
            var insertIdx = best.count
            while insertIdx > 0 && Self.xorDistanceLess(a: entry.id, b: best[insertIdx - 1].id, target: target) {
                insertIdx -= 1
            }
            if insertIdx < limit {
                if best.count == limit { best.removeLast() }
                best.insert(entry, at: insertIdx)
            }
        }
        return best
    }

    private func randomTxID() -> Data {
        Data([UInt8.random(in: 0...255), UInt8.random(in: 0...255)])
    }

    private static func xorDistanceLess(a: Data, b: Data, target: Data) -> Bool {
        a.withUnsafeBytes { aRaw in
            b.withUnsafeBytes { bRaw in
                target.withUnsafeBytes { tRaw in
                    let ab = aRaw.bindMemory(to: UInt8.self)
                    let bb = bRaw.bindMemory(to: UInt8.self)
                    let tb = tRaw.bindMemory(to: UInt8.self)
                    let len = min(ab.count, min(bb.count, tb.count))
                    for i in 0..<len {
                        let da = ab[i] ^ tb[i]
                        let db = bb[i] ^ tb[i]
                        if da != db { return da < db }
                    }
                    return false
                }
            }
        }
    }

    private static func parseCompactNodes(_ data: Data) -> [NodeEntry] {
        guard data.count.isMultiple(of: 26) else { return [] }
        var out: [NodeEntry] = []
        out.reserveCapacity(data.count / 26)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i + 26 <= bytes.count {
                let port = (UInt16(bytes[i + 24]) << 8) | UInt16(bytes[i + 25])
                if port > 0 {
                    let id = Data(bytes: raw.baseAddress!.advanced(by: i), count: 20)
                    let host = "\(bytes[i + 20]).\(bytes[i + 21]).\(bytes[i + 22]).\(bytes[i + 23])"
                    out.append(NodeEntry(id: id, endpoint: PeerEndpoint(host: host, port: port)))
                }
                i += 26
            }
        }
        return out
    }

    private static func encodeCompactNodes(_ entries: [NodeEntry]) -> Data {
        var out = Data(capacity: entries.count * 26)
        for entry in entries {
            let parts = entry.endpoint.host.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 4, entry.id.count == 20 else { continue }
            let octets = parts.compactMap { UInt8($0) }
            guard octets.count == 4 else { continue }
            out.append(entry.id)
            out.append(contentsOf: octets)
            out.appendBigEndian(entry.endpoint.port)
        }
        return out
    }
}
