import Foundation
import Network
import TorrentCore

/// Connects the macOS `SwiftTor.app` UI to a remote headless `swifttor-cli daemon`
/// or another Mac running `SwiftTor` over LAN / Tailscale (full thin-client mode).
public actor RemoteDaemonClient {
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    public struct RemoteEntry: Sendable, Decodable, Identifiable, Equatable {
        public let id: String
        public let name: String
        public let state: String
        public let progress: Double
        public let downloadRate: Int64
        public let uploadRate: Int64
        public let peers: Int
        public let seeds: Int?
        public let category: String
        public let tags: [String]?
        public let totalLength: Int64?
        public let shareRatio: Double?
        public let etaSeconds: Double?
        public let isPrivate: Bool?
    }

    public struct RemoteStatus: Sendable, Decodable {
        public let torrents: [RemoteEntry]
        public let globalDownloadRate: Int64
        public let globalUploadRate: Int64
        public let globalDownloadLimitBytesPerSec: Int64?
        public let globalUploadLimitBytesPerSec: Int64?
        public let turtleModeEnabled: Bool?
    }

    public struct RemoteFileDetail: Sendable, Decodable, Identifiable, Equatable {
        public var id: Int { index }
        public let index: Int
        public let name: String
        public let relativePath: String
        public let length: Int64
        public let bytesCompleted: Int64
        public let progress: Double
        public let priority: String
    }

    public struct RemotePeerDetail: Sendable, Decodable, Identifiable, Equatable {
        public let id: String
        public let ip: String
        public let port: UInt16
        public let clientName: String
        public let progress: Double
        public let downloadRate: Int64
        public let uploadRate: Int64
        public let flags: String
        public let source: String
        public let country: String?
        public let rtt: Double?
    }

    public struct RemoteTrackerDetail: Sendable, Decodable, Identifiable, Equatable {
        public var id: String { "\(tier)-\(url)" }
        public let url: String
        public let tier: Int
        public let status: String
        public let seeders: Int
        public let leechers: Int
        public let hasError: Bool
    }

    public struct RemoteTorrentDetail: Sendable, Decodable, Identifiable, Equatable {
        public let id: String
        public let name: String
        public let state: String
        public let errorMessage: String?
        public let progress: Double
        public let downloadRate: Int64
        public let uploadRate: Int64
        public let etaSeconds: Double?
        public let totalLength: Int64
        public let wantedLength: Int64
        public let verifiedBytes: Int64
        public let shareRatio: Double
        public let peersCount: Int
        public let seedsCount: Int
        public let availability: Double
        public let category: String
        public let tags: [String]
        public let isPrivate: Bool
        public let destinationPath: String
        public let magnetURI: String
        public let comment: String?
        public let downloadLimitBytesPerSec: Int64
        public let uploadLimitBytesPerSec: Int64
        public let files: [RemoteFileDetail]
        public let peers: [RemotePeerDetail]
        public let trackers: [RemoteTrackerDetail]
    }

    public struct DiscoveredDaemon: Sendable, Identifiable, Equatable {
        public let id: String
        public let name: String
        public let urlString: String
    }

    public init() {}

    public func fetchStatus(baseURLString: String, token: String) async throws -> RemoteStatus {
        guard let url = buildURL(base: baseURLString, path: "/api/v1/torrents") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 6)
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
            guard (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        }
        return try decoder.decode(RemoteStatus.self, from: data)
    }

    public func fetchDetail(baseURLString: String, token: String, id: String) async throws -> RemoteTorrentDetail {
        let encodedID = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? id
        guard let url = buildURL(base: baseURLString, path: "/api/v1/torrents/\(encodedID)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 6)
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
            guard (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        }
        return try decoder.decode(RemoteTorrentDetail.self, from: data)
    }

    /// Streams real-time status events from `GET /api/v1/events` (SSE). Throws on non-200 or disconnect
    /// so the caller can gracefully fall back to 2s polling.
    public func streamEvents(
        baseURLString: String,
        token: String,
        onStatus: @escaping @Sendable (RemoteStatus) async -> Void
    ) async throws {
        guard let url = buildURL(base: baseURLString, path: "/api/v1/events") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
            guard (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard line.hasPrefix("data:") else { continue }
            let jsonText = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = jsonText.data(using: .utf8),
                  let status = try? decoder.decode(RemoteStatus.self, from: data) else { continue }
            await onStatus(status)
        }
    }

    public func postAction(baseURLString: String, token: String, path: String, body: [String: String]? = nil) async -> Bool {
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        return await postJSON(baseURLString: baseURLString, token: token, path: path, bodyData: data)
    }

    public func postJSON(baseURLString: String, token: String, path: String, bodyData: Data?) async -> Bool {
        guard let url = buildURL(base: baseURLString, path: path) else { return false }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = bodyData
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else { return false }
        return (200...299).contains(http.statusCode)
    }

    public func uploadTorrent(
        baseURLString: String,
        token: String,
        fileData: Data,
        filename: String,
        category: String = "General"
    ) async -> Bool {
        let payload: [String: String] = [
            "data": fileData.base64EncodedString(),
            "filename": filename,
            "category": category
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        return await postJSON(baseURLString: baseURLString, token: token, path: "/api/v1/torrents/upload", bodyData: body)
    }

    public func fetchGlassConfig(baseURLString: String, token: String) async throws -> LiquidGlassConfig {
        guard let url = buildURL(base: baseURLString, path: "/api/v1/glass") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 6)
        if !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse {
            if http.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
            guard (200...299).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        }
        return try decoder.decode(LiquidGlassConfig.self, from: data)
    }

    public func pushGlassConfig(baseURLString: String, token: String, config: LiquidGlassConfig) async -> Bool {
        guard let body = try? encoder.encode(config) else { return false }
        return await postJSON(baseURLString: baseURLString, token: token, path: "/api/v1/glass", bodyData: body)
    }

    private func buildURL(base: String, path: String) -> URL? {
        let trimmed = base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed + path),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }
}

/// Discovers LAN SwiftTor daemons advertising `_swifttor._tcp.` via Bonjour and resolves host/port.
@MainActor
public final class BonjourDaemonBrowser {
    private var browser: NWBrowser?
    private var resolvers: [String: NWConnection] = [:]
    private var resolved: [String: RemoteDaemonClient.DiscoveredDaemon] = [:]
    private let onUpdate: @MainActor ([RemoteDaemonClient.DiscoveredDaemon]) -> Void

    public init(onUpdate: @escaping @MainActor ([RemoteDaemonClient.DiscoveredDaemon]) -> Void) {
        self.onUpdate = onUpdate
    }

    public func start() {
        stop()
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: "_swifttor._tcp.", domain: "local."), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                var activeNames = Set<String>()
                for result in results {
                    guard case .service(let name, _, _, _) = result.endpoint else { continue }
                    activeNames.insert(name)
                    if self.resolved[name] != nil || self.resolvers[name] != nil { continue }
                    self.resolveService(name: name, endpoint: result.endpoint)
                }
                for stale in Array(self.resolved.keys) where !activeNames.contains(stale) {
                    self.resolved.removeValue(forKey: stale)
                }
                for stale in Array(self.resolvers.keys) where !activeNames.contains(stale) {
                    self.resolvers.removeValue(forKey: stale)?.cancel()
                }
                self.emit()
            }
        }
        b.start(queue: .main)
        self.browser = b
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        for (_, conn) in resolvers { conn.cancel() }
        resolvers.removeAll()
        resolved.removeAll()
        emit()
    }

    private func resolveService(name: String, endpoint: NWEndpoint) {
        let conn = NWConnection(to: endpoint, using: .tcp)
        resolvers[name] = conn
        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    if let remote = conn.currentPath?.remoteEndpoint,
                       let hostPort = Self.extractHostPort(from: remote) {
                        self.resolved[name] = RemoteDaemonClient.DiscoveredDaemon(
                            id: name,
                            name: name,
                            urlString: "http://\(hostPort)"
                        )
                        self.emit()
                    }
                    conn.cancel()
                    self.resolvers.removeValue(forKey: name)
                case .failed, .cancelled:
                    self.resolvers.removeValue(forKey: name)
                default:
                    break
                }
            }
        }
        conn.start(queue: .main)
    }

    private func emit() {
        let list = resolved.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        onUpdate(list)
    }

    private static func extractHostPort(from endpoint: NWEndpoint) -> String? {
        guard case .hostPort(let host, let port) = endpoint else { return nil }
        let rawHost: String
        switch host {
        case .name(let str, _):
            rawHost = str
        case .ipv4(let addr):
            rawHost = addr.debugDescription
        case .ipv6(let addr):
            // Strip scope ID (%en0) if present and wrap IPv6 in brackets.
            let clean = addr.debugDescription.split(separator: "%").first.map(String.init) ?? addr.debugDescription
            rawHost = "[\(clean)]"
        @unknown default:
            rawHost = ""
        }
        guard !rawHost.isEmpty else { return nil }
        return "\(rawHost):\(port.rawValue)"
    }
}
