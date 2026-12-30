import Foundation

/// Parsed BitTorrent magnet URI (`magnet:?xt=urn:btih:...`).
public struct MagnetLink: Sendable, Equatable {
    public let infoHash: InfoHash
    public let displayName: String?
    public let trackers: [URL]
    public let webSeeds: [URL]
    public let peerEndpoints: [PeerEndpoint]
    /// Magnet `xl=` eXact Length parameter.
    public let exactLength: Int64?
    /// BEP 53 `so=` select-only zero-based file indices.
    public let selectedFileIndices: Set<Int>?

    public init(
        infoHash: InfoHash,
        displayName: String? = nil,
        trackers: [URL] = [],
        webSeeds: [URL] = [],
        peerEndpoints: [PeerEndpoint] = [],
        exactLength: Int64? = nil,
        selectedFileIndices: Set<Int>? = nil
    ) {
        self.infoHash = infoHash
        self.displayName = displayName
        self.trackers = trackers
        self.webSeeds = webSeeds
        self.peerEndpoints = peerEndpoints
        self.exactLength = exactLength
        self.selectedFileIndices = selectedFileIndices
    }

    public init?(urlString: String) {
        guard let components = URLComponents(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "magnet",
              let items = components.queryItems else {
            return nil
        }

        var parsedHash: InfoHash?
        var name: String?
        var trackers: [URL] = []
        var webSeeds: [URL] = []
        var peers: [PeerEndpoint] = []
        var exactLength: Int64?
        var selectOnly: Set<Int>?

        var rawDisplayName: String?
        if let rawQuery = components.percentEncodedQuery {
            for pair in rawQuery.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 && kv[0].lowercased() == "dn" {
                    let plusDecoded = String(kv[1]).replacingOccurrences(of: "+", with: " ")
                    rawDisplayName = plusDecoded.removingPercentEncoding ?? plusDecoded
                }
            }
        }

        for item in items {
            let key = item.name.lowercased()
            guard let value = item.value else { continue }
            switch key {
            case "xt":
                let lower = value.lowercased()
                if lower.hasPrefix("urn:btih:") {
                    let hashPart = String(value.dropFirst("urn:btih:".count))
                    parsedHash = InfoHash(string: hashPart)
                }
            case "dn":
                name = rawDisplayName ?? value.replacingOccurrences(of: "+", with: " ")
            case "tr":
                if let url = URL(string: value), !trackers.contains(url) {
                    trackers.append(url)
                }
            case "ws":
                if let url = URL(string: value), !webSeeds.contains(url) {
                    webSeeds.append(url)
                }
            case "x.pe":
                if let endpoint = PeerEndpoint(hostPortString: value) {
                    peers.append(endpoint)
                }
            case "xl":
                if let len = Int64(value), len >= 0 {
                    exactLength = len
                }
            case "so":
                let parsed = BEP53.parseSelectOnly(value)
                if !parsed.isEmpty {
                    selectOnly = (selectOnly ?? []).union(parsed)
                }
            default:
                continue
            }
        }

        guard let infoHash = parsedHash else { return nil }
        self.infoHash = infoHash
        self.displayName = name
        self.trackers = trackers
        self.webSeeds = webSeeds
        self.peerEndpoints = peers
        self.exactLength = exactLength
        self.selectedFileIndices = selectOnly
    }

    public var uriString: String {
        var parts = ["xt=urn:btih:\(infoHash.hexString)"]
        if let displayName, !displayName.isEmpty {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            let encoded = displayName.addingPercentEncoding(withAllowedCharacters: allowed) ?? displayName
            parts.append("dn=\(encoded)")
        }
        if let exactLength, exactLength > 0 {
            parts.append("xl=\(exactLength)")
        }
        for tracker in trackers {
            let encoded = tracker.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? tracker.absoluteString
            parts.append("tr=\(encoded)")
        }
        if let selectedFileIndices, !selectedFileIndices.isEmpty {
            parts.append("so=\(BEP53.formatSelectOnly(selectedFileIndices))")
        }
        return "magnet:?\(parts.joined(separator: "&"))"
    }
}

/// Network address for a BitTorrent peer.
public struct PeerEndpoint: Sendable, Hashable, Codable, CustomStringConvertible {
    public let host: String
    public let port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    public init?(hostPortString: String) {
        let trimmed = hostPortString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let remainder = trimmed[trimmed.index(after: close)...]
            guard remainder.hasPrefix(":"), let port = UInt16(remainder.dropFirst()), port > 0 else { return nil }
            self.host = host
            self.port = port
        } else if let colon = trimmed.lastIndex(of: ":") {
            let host = String(trimmed[..<colon])
            guard !host.isEmpty, let port = UInt16(trimmed[trimmed.index(after: colon)...]), port > 0 else { return nil }
            self.host = host
            self.port = port
        } else {
            return nil
        }
    }

    public var description: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}
