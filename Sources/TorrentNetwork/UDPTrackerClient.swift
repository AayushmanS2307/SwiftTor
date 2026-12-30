import Foundation
import Network
import TorrentCore

/// BEP 15 UDP tracker client using `Network.framework`.
public struct UDPTrackerClient: Sendable {
    private static let sharedQueue = DispatchQueue(label: "com.swifttor.udptracker.ready", qos: .utility)
    private static let protocolID: UInt64 = 0x41727101980
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 10) {
        self.timeout = timeout
    }

    public func announce(url: URL, request: TrackerAnnounceRequest) async throws -> TrackerAnnounceResponse {
        guard url.scheme?.lowercased() == "udp",
              let host = url.host,
              let port = url.port.flatMap(UInt16.init) else {
            throw TrackerError.unsupportedScheme(url.scheme ?? "")
        }

        let nwHost = NWEndpoint.Host(host)
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw TrackerError.invalidURL
        }

        let connection = NWConnection(host: nwHost, port: nwPort, using: .udp)
        defer { connection.cancel() }

        try await waitUntilReady(connection: connection, timeout: timeout)

        // Step 1: Connect
        let connectTx = UInt32.random(in: 0...UInt32.max)
        var connectPacket = Data(capacity: 16)
        connectPacket.appendBigEndianUInt64(Self.protocolID)
        connectPacket.appendBigEndian(UInt32(0)) // action: connect
        connectPacket.appendBigEndian(connectTx)

        let connectReply = try await sendAndReceive(connection: connection, payload: connectPacket, timeout: timeout)
        guard connectReply.count >= 16,
              connectReply.readUInt32BigEndian(at: 0) == 0,
              connectReply.readUInt32BigEndian(at: 4) == connectTx,
              let connectionID = connectReply.readUInt64BigEndian(at: 8) else {
            throw TrackerError.malformedResponse
        }

        // Step 2: Announce
        let announceTx = UInt32.random(in: 0...UInt32.max)
        var announcePacket = Data(capacity: 98)
        announcePacket.appendBigEndianUInt64(connectionID)
        announcePacket.appendBigEndian(UInt32(1)) // action: announce
        announcePacket.appendBigEndian(announceTx)
        announcePacket.append(request.infoHash.bytes)
        announcePacket.append(request.peerID.prefix(20))
        announcePacket.appendBigEndianUInt64(UInt64(max(0, request.downloaded)))
        announcePacket.appendBigEndianUInt64(UInt64(max(0, request.left)))
        announcePacket.appendBigEndianUInt64(UInt64(max(0, request.uploaded)))
        announcePacket.appendBigEndian(request.event.udpCode)
        announcePacket.appendBigEndian(UInt32(0)) // IP address default
        announcePacket.appendBigEndian(UInt32.random(in: 0...UInt32.max)) // key
        announcePacket.appendBigEndian(UInt32(bitPattern: Int32(clamping: request.numWant)))
        announcePacket.appendBigEndian(request.port)

        let reply = try await sendAndReceive(connection: connection, payload: announcePacket, timeout: timeout)
        guard reply.count >= 20,
              let action = reply.readUInt32BigEndian(at: 0),
              reply.readUInt32BigEndian(at: 4) == announceTx else {
            throw TrackerError.malformedResponse
        }

        if action == 3 {
            let reason = String(data: reply.dropFirst(8), encoding: .utf8) ?? "UDP tracker error"
            throw TrackerError.failureReason(reason)
        }
        guard action == 1,
              let interval = reply.readUInt32BigEndian(at: 8),
              let leechers = reply.readUInt32BigEndian(at: 12),
              let seeders = reply.readUInt32BigEndian(at: 16) else {
            throw TrackerError.malformedResponse
        }

        let peerData = Data(reply.dropFirst(20))
        let peers = ExtendedProtocol.parseCompactIPv4Peers(peerData)
        return TrackerAnnounceResponse(
            interval: TimeInterval(max(60, interval)),
            seeders: Int(seeders),
            leechers: Int(leechers),
            peers: peers
        )
    }

    private func waitUntilReady(connection: NWConnection, timeout: TimeInterval) async throws {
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

        let queue = Self.sharedQueue
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let once = ResumeOnce()
            let timeoutItem = DispatchWorkItem {
                once.fire {
                    connection.cancel()
                    cont.resume(throwing: TrackerError.timeout)
                }
            }
            once.setTimeoutItem(timeoutItem)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.fire { cont.resume() }
                case .failed(let err):
                    once.fire { cont.resume(throwing: TrackerError.networkFailure(err.localizedDescription)) }
                case .cancelled:
                    once.fire { cont.resume(throwing: TrackerError.timeout) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
        }
    }

    private func sendAndReceive(connection: NWConnection, payload: Data, timeout: TimeInterval) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    connection.send(content: payload, completion: .contentProcessed { error in
                        if let error {
                            cont.resume(throwing: TrackerError.networkFailure(error.localizedDescription))
                        } else {
                            cont.resume()
                        }
                    })
                }
                return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                    connection.receiveMessage { data, _, _, error in
                        if let error {
                            cont.resume(throwing: TrackerError.networkFailure(error.localizedDescription))
                        } else if let data {
                            cont.resume(returning: data)
                        } else {
                            cont.resume(throwing: TrackerError.malformedResponse)
                        }
                    }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                // Cancel the socket right away so the sibling receiveMessage unblocks instead of deadlocking the task group.
                connection.cancel()
                throw TrackerError.timeout
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }
}

private extension Data {
    mutating func appendBigEndianUInt64(_ value: UInt64) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    func readUInt64BigEndian(at offset: Int) -> UInt64? {
        guard count >= offset + 8,
              let hi = readUInt32BigEndian(at: offset),
              let lo = readUInt32BigEndian(at: offset + 4) else { return nil }
        return (UInt64(hi) << 32) | UInt64(lo)
    }
}
