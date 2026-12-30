import Foundation

public struct IndexerSearchResult: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let indexer: String
    public let sizeBytes: Int64
    public let seeders: Int
    public let leechers: Int
    public let downloadURL: String
    public let publishDate: Date?

    public init(
        id: String,
        title: String,
        indexer: String,
        sizeBytes: Int64,
        seeders: Int,
        leechers: Int,
        downloadURL: String,
        publishDate: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.indexer = indexer
        self.sizeBytes = sizeBytes
        self.seeders = seeders
        self.leechers = leechers
        self.downloadURL = downloadURL
        self.publishDate = publishDate
    }
}

public enum ProwlarrError: Error, Sendable, LocalizedError {
    case notConfigured
    case badURL
    case httpError(Int)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Configure Prowlarr/Jackett URL and API key in Settings → Automation first."
        case .badURL: "Invalid indexer base URL."
        case .httpError(let code): "Indexer returned HTTP \(code)."
        }
    }
}

/// Searches Prowlarr (`/api/v1/search`) or Jackett (`/api/v2.0/indexers/all/results`) natively via API key.
public enum ProwlarrClient {
    public static func search(
        baseURLString: String,
        apiKey: String,
        query: String,
        limit: Int = 50
    ) async throws -> [IndexerSearchResult] {
        let baseTrim = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyTrim = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !baseTrim.isEmpty, !keyTrim.isEmpty else { throw ProwlarrError.notConfigured }
        guard let base = URL(string: baseTrim) else { throw ProwlarrError.badURL }

        let queryAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encodedQuery = query.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? query
        let encodedKey = keyTrim.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? keyTrim
        let isJackett = baseTrim.lowercased().contains("9117") || baseTrim.lowercased().contains("jackett")
        let fullURLString: String
        if isJackett {
            fullURLString = "\(base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/v2.0/indexers/all/results?apikey=\(encodedKey)&Query=\(encodedQuery)"
        } else {
            fullURLString = "\(base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/api/v1/search?query=\(encodedQuery)&type=search&limit=\(limit)"
        }

        guard let url = URL(string: fullURLString) else { throw ProwlarrError.badURL }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        if !isJackett {
            req.setValue(keyTrim, forHTTPHeaderField: "X-Api-Key")
        }

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ProwlarrError.httpError(http.statusCode)
        }

        if isJackett {
            return parseJackettJSON(data)
        }
        return parseProwlarrJSON(data)
    }

    public static func parseProwlarrJSON(_ data: Data) -> [IndexerSearchResult] {
        guard let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return []
        }
        let iso = ISO8601DateFormatter()
        return arr.compactMap { item in
            guard let title = item["title"] as? String else { return nil }
            let dl = (item["magnetUrl"] as? String) ?? (item["downloadUrl"] as? String) ?? ""
            guard !dl.isEmpty else { return nil }
            let size = (item["size"] as? NSNumber)?.int64Value ?? 0
            let seeders = (item["seeders"] as? NSNumber)?.intValue ?? 0
            let leechers = (item["leechers"] as? NSNumber)?.intValue ?? 0
            let indexer = (item["indexer"] as? String) ?? "Prowlarr"
            let id = (item["guid"] as? String) ?? dl
            let date = (item["publishDate"] as? String).flatMap { iso.date(from: $0) }
            return IndexerSearchResult(
                id: id, title: title, indexer: indexer, sizeBytes: size,
                seeders: seeders, leechers: leechers, downloadURL: dl, publishDate: date
            )
        }
    }

    public static func parseJackettJSON(_ data: Data) -> [IndexerSearchResult] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let results = root["Results"] as? [[String: Any]] else {
            return []
        }
        let iso = ISO8601DateFormatter()
        return results.compactMap { item in
            guard let title = item["Title"] as? String else { return nil }
            let dl = (item["MagnetUri"] as? String) ?? (item["Link"] as? String) ?? ""
            guard !dl.isEmpty else { return nil }
            let size = (item["Size"] as? NSNumber)?.int64Value ?? 0
            let seeders = (item["Seeders"] as? NSNumber)?.intValue ?? 0
            let leechers = (item["Peers"] as? NSNumber)?.intValue ?? 0
            let indexer = (item["Tracker"] as? String) ?? "Jackett"
            let id = (item["Guid"] as? String) ?? dl
            let date = (item["PublishDate"] as? String).flatMap { iso.date(from: $0) }
            return IndexerSearchResult(
                id: id, title: title, indexer: indexer, sizeBytes: size,
                seeders: seeders, leechers: leechers, downloadURL: dl, publishDate: date
            )
        }
    }
}
