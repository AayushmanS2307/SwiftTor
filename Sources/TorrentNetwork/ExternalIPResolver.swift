import Foundation
import TorrentCore

// MARK: - Privacy Transport Routing (Any / VPN Interface / Tor / I2P)

public enum PrivacyRoute: Sendable, Codable, Equatable, Hashable {
    case direct
    case vpnInterface(String)
    case torSOCKS5(host: String, port: UInt16)
    case i2pProxy(host: String, port: UInt16)

    public var label: String {
        switch self {
        case .direct: "Direct / Default"
        case .vpnInterface(let name): "VPN (\(name))"
        case .torSOCKS5(let host, let port): "Tor SOCKS5 (\(host):\(port))"
        case .i2pProxy(let host, let port): "I2P (\(host):\(port))"
        }
    }

    public static func isOnionHost(_ host: String) -> Bool {
        host.lowercased().hasSuffix(".onion")
    }

    public static func isI2PHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        return lower.hasSuffix(".i2p") || lower.hasSuffix(".b32.i2p")
    }
}

// MARK: - External / Visible IP Resolver (qBittorrent 5.1 status bar + BEP 42)

public actor ExternalIPResolver {
    public static let defaultEndpoints: [URL] = [
        URL(string: "https://api.ipify.org")!,
        URL(string: "https://ifconfig.me/ip")!,
        URL(string: "https://icanhazip.com")!
    ]

    public private(set) var lastKnownIPv4: String?
    public private(set) var lastChecked: Date?

    public init() {}

    /// Fetches the externally visible IPv4 address using lightweight plaintext endpoints.
    public func resolve(timeout: TimeInterval = 5.0) async -> String? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        for url in Self.defaultEndpoints {
            do {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                      let raw = String(data: data, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      Self.isValidIPv4(raw) else { continue }
                self.lastKnownIPv4 = raw
                self.lastChecked = Date()
                return raw
            } catch {
                continue
            }
        }
        return lastKnownIPv4
    }

    public static func isValidIPv4(_ candidate: String) -> Bool {
        let parts = candidate.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let num = UInt8(part) else { return false }
            return String(num) == part
        }
    }
}

// MARK: - Auto-Fetch Public Tracker List Client

public enum TrackerListFetcher {
    public static func fetch(from url: URL, timeout: TimeInterval = 8.0) async throws -> [URL] {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            return []
        }
        return TrackerListParser.parse(text: text)
    }
}
