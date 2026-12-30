import Foundation
import TorrentCore

public enum CloudDebridProvider: String, Sendable, Codable, CaseIterable, Identifiable {
    case disabled
    case torbox
    case realDebrid

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .disabled: "Disabled"
        case .torbox: "TorBox"
        case .realDebrid: "Real-Debrid"
        }
    }
}

public struct CloudDebridStatus: Sendable, Equatable {
    public let provider: CloudDebridProvider
    public let infoHash: String
    public let isCached: Bool
    public let message: String
    public let directURL: URL?
}

/// Optional cloud-debrid cache lookup adapter for TorBox & Real-Debrid.
/// Requires the user's own API key in Settings → Automation.
public enum CloudDebridClient {
    public static func checkInstantCache(
        provider: CloudDebridProvider,
        apiKey: String,
        infoHashHex: String
    ) async -> CloudDebridStatus {
        let hash = infoHashHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard provider != .disabled, !key.isEmpty else {
            return CloudDebridStatus(
                provider: provider,
                infoHash: hash,
                isCached: false,
                message: "Configure a cloud-debrid provider and API key in Settings → Automation.",
                directURL: nil
            )
        }
        guard let validated = InfoHash(string: hash) else {
            return CloudDebridStatus(
                provider: provider,
                infoHash: hash,
                isCached: false,
                message: "Invalid info hash.",
                directURL: nil
            )
        }
        let safeHash = validated.hexString

        do {
            switch provider {
            case .disabled:
                return CloudDebridStatus(provider: provider, infoHash: hash, isCached: false, message: "Disabled.", directURL: nil)
            case .torbox:
                guard let url = URL(string: "https://api.torbox.app/v1/api/torrents/checkcached?hash=\(safeHash)&format=object") else {
                    return CloudDebridStatus(provider: provider, infoHash: safeHash, isCached: false, message: "Invalid hash.", directURL: nil)
                }
                var req = URLRequest(url: url)
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                req.timeoutInterval = 12
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(code) else {
                    return CloudDebridStatus(provider: provider, infoHash: safeHash, isCached: false, message: "TorBox returned HTTP \(code).", directURL: nil)
                }
                let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let dataDict = root?["data"] as? [String: Any]
                let cached = dataDict?[safeHash] != nil
                return CloudDebridStatus(
                    provider: provider,
                    infoHash: safeHash,
                    isCached: cached,
                    message: cached ? "Cached on TorBox! Ready for instant HTTPS download." : "Not currently cached on TorBox.",
                    directURL: nil
                )
            case .realDebrid:
                guard let url = URL(string: "https://api.real-debrid.com/rest/1.0/torrents/instantAvailability/\(safeHash)") else {
                    return CloudDebridStatus(provider: provider, infoHash: safeHash, isCached: false, message: "Invalid hash.", directURL: nil)
                }
                var req = URLRequest(url: url)
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                req.timeoutInterval = 12
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                guard (200...299).contains(code) else {
                    return CloudDebridStatus(provider: provider, infoHash: safeHash, isCached: false, message: "Real-Debrid returned HTTP \(code).", directURL: nil)
                }
                let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                let entry = root?[safeHash] as? [String: Any]
                let rd = entry?["rd"] as? [[String: Any]]
                let cached = !(rd?.isEmpty ?? true)
                return CloudDebridStatus(
                    provider: provider,
                    infoHash: safeHash,
                    isCached: cached,
                    message: cached ? "Cached on Real-Debrid! Ready for instant HTTPS download." : "Not currently cached on Real-Debrid.",
                    directURL: nil
                )
            }
        } catch {
            return CloudDebridStatus(
                provider: provider,
                infoHash: hash,
                isCached: false,
                message: "Request failed: \(error.localizedDescription)",
                directURL: nil
            )
        }
    }
}
