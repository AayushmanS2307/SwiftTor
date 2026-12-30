import Foundation
import Bencode
import TorrentCore

public enum TrackerEvent: String, Sendable {
    case none = ""
    case started = "started"
    case completed = "completed"
    case stopped = "stopped"

    var udpCode: UInt32 {
        switch self {
        case .none: 0
        case .completed: 1
        case .started: 2
        case .stopped: 3
        }
    }
}

public struct TrackerAnnounceRequest: Sendable {
    public let infoHash: InfoHash
    public let peerID: Data
    public let port: UInt16
    public let uploaded: Int64
    public let downloaded: Int64
    public let left: Int64
    public let event: TrackerEvent
    public let numWant: Int

    public init(
        infoHash: InfoHash,
        peerID: Data,
        port: UInt16,
        uploaded: Int64,
        downloaded: Int64,
        left: Int64,
        event: TrackerEvent = .none,
        numWant: Int = 50
    ) {
        self.infoHash = infoHash
        self.peerID = peerID
        self.port = port
        self.uploaded = uploaded
        self.downloaded = downloaded
        self.left = left
        self.event = event
        self.numWant = numWant
    }
}

public struct TrackerAnnounceResponse: Sendable {
    public let interval: TimeInterval
    public let seeders: Int
    public let leechers: Int
    public let peers: [PeerEndpoint]
    public let warningMessage: String?

    public init(
        interval: TimeInterval,
        seeders: Int,
        leechers: Int,
        peers: [PeerEndpoint],
        warningMessage: String? = nil
    ) {
        self.interval = interval
        self.seeders = seeders
        self.leechers = leechers
        self.peers = peers
        self.warningMessage = warningMessage
    }
}

public enum TrackerError: Error, Sendable, LocalizedError {
    case unsupportedScheme(String)
    case invalidURL
    case httpFailure(Int)
    case failureReason(String)
    case malformedResponse
    case timeout
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedScheme(let s): "Unsupported tracker scheme: \(s)"
        case .invalidURL: "Invalid tracker URL."
        case .httpFailure(let code): "Tracker returned HTTP \(code)."
        case .failureReason(let msg): msg
        case .malformedResponse: "Malformed tracker response."
        case .timeout: "Tracker request timed out."
        case .networkFailure(let msg): msg
        }
    }
}

/// BEP 3 / BEP 23 HTTP & HTTPS tracker client with automatic `.onion` (Tor SOCKS5)
/// and `.i2p` (I2P HTTP proxy) tunneling that never leaks to clearnet.
public struct HTTPTrackerClient: Sendable {
    private let session: URLSession
    private let timeout: TimeInterval

    public init(timeout: TimeInterval = 15) {
        self.timeout = timeout
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpAdditionalHeaders = ["User-Agent": PeerID.clientName]
        self.session = URLSession(configuration: config)
    }

    public func announce(
        url: URL,
        request: TrackerAnnounceRequest,
        torSOCKS5Port: UInt16 = 9050,
        i2pHTTPProxyPort: UInt16 = 4444
    ) async throws -> TrackerAnnounceResponse {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw TrackerError.unsupportedScheme(url.scheme ?? "")
        }

        let hostLower = (url.host ?? "").lowercased()
        let isOnion = PrivacyRoute.isOnionHost(hostLower)
        let isI2P = PrivacyRoute.isI2PHost(hostLower)

        let activeSession: URLSession
        let ownsSession: Bool
        if isOnion {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = timeout
            cfg.timeoutIntervalForResource = timeout
            cfg.httpAdditionalHeaders = ["User-Agent": PeerID.clientName]
            cfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 0,
                kCFNetworkProxiesHTTPSEnable as String: 0,
                "SOCKSEnable": 1,
                "SOCKSProxy": "127.0.0.1",
                "SOCKSPort": Int(torSOCKS5Port)
            ]
            activeSession = URLSession(configuration: cfg)
            ownsSession = true
        } else if isI2P {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = timeout
            cfg.timeoutIntervalForResource = timeout
            cfg.httpAdditionalHeaders = ["User-Agent": PeerID.clientName]
            cfg.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPPort as String: Int(i2pHTTPProxyPort),
                kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort as String: Int(i2pHTTPProxyPort)
            ]
            activeSession = URLSession(configuration: cfg)
            ownsSession = true
        } else {
            activeSession = session
            ownsSession = false
        }
        defer {
            if ownsSession {
                activeSession.finishTasksAndInvalidate()
            }
        }

        // Percent-encode raw binary info_hash & peer_id manually (URLQueryItem mangles non-UTF8 bytes).
        let peerIDEncoded = request.peerID.map { byte -> String in
            let isUnreserved = (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x2E || byte == 0x5F || byte == 0x7E
            return isUnreserved ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
        }.joined()

        var params = [
            "info_hash=\(request.infoHash.percentEncoded)",
            "peer_id=\(peerIDEncoded)",
            "port=\(request.port)",
            "uploaded=\(request.uploaded)",
            "downloaded=\(request.downloaded)",
            "left=\(max(0, request.left))",
            "compact=1",
            "numwant=\(request.numWant)"
        ]
        if request.event != .none {
            params.append("event=\(request.event.rawValue)")
        }

        let separator = url.absoluteString.contains("?") ? "&" : "?"
        guard let fullURL = URL(string: url.absoluteString + separator + params.joined(separator: "&")) else {
            throw TrackerError.invalidURL
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await activeSession.data(from: fullURL)
        } catch {
            if isOnion {
                throw TrackerError.networkFailure("Tor proxy unreachable on 127.0.0.1:\(torSOCKS5Port) (start `tor` daemon; clearnet blocked).")
            }
            if isI2P {
                throw TrackerError.networkFailure("I2P proxy unreachable on 127.0.0.1:\(i2pHTTPProxyPort) (start `i2pd` daemon; clearnet blocked).")
            }
            throw TrackerError.networkFailure(error.localizedDescription)
        }
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw TrackerError.httpFailure(http.statusCode)
        }

        let decoded: BencodeValue
        do {
            decoded = try BencodeDecoder().decode(data)
        } catch {
            throw TrackerError.malformedResponse
        }

        if let failure = decoded["failure reason"]?.stringValue {
            throw TrackerError.failureReason(failure)
        }

        let interval = TimeInterval(max(60, decoded["interval"]?.integerValue ?? 1800))
        let seeders = Int(decoded["complete"]?.integerValue ?? 0)
        let leechers = Int(decoded["incomplete"]?.integerValue ?? 0)
        let warning = decoded["warning message"]?.stringValue

        var peers: [PeerEndpoint] = []
        if let compact = decoded["peers"]?.dataValue {
            peers.append(contentsOf: ExtendedProtocol.parseCompactIPv4Peers(compact))
        } else if let peerList = decoded["peers"]?.listValue {
            for entry in peerList {
                if let ip = entry["ip"]?.stringValue,
                   let portInt = entry["port"]?.integerValue,
                   let port = UInt16(exactly: portInt), port > 0 {
                    peers.append(PeerEndpoint(host: ip, port: port))
                }
            }
        }
        if let compact6 = decoded["peers6"]?.dataValue {
            peers.append(contentsOf: ExtendedProtocol.parseCompactIPv6Peers(compact6))
        }

        return TrackerAnnounceResponse(
            interval: interval,
            seeders: seeders,
            leechers: leechers,
            peers: peers,
            warningMessage: warning
        )
    }
}
