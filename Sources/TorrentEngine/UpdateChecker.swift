import Foundation

public struct UpdateCheckResult: Sendable, Equatable {
    public let currentVersion: String
    public let latestVersion: String
    public let releaseURL: URL?
    public let isUpdateAvailable: Bool
}

/// Optional GitHub Releases update checker (non-intrusive; runs only when triggered).
public enum UpdateChecker {
    public static func checkLatestRelease(
        repoOwner: String,
        repoName: String,
        currentVersion: String
    ) async throws -> UpdateCheckResult {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        guard let owner = repoOwner.addingPercentEncoding(withAllowedCharacters: allowed),
              let repo = repoName.addingPercentEncoding(withAllowedCharacters: allowed),
              let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let tag = (json["tag_name"] as? String ?? currentVersion)
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        let htmlURL = (json["html_url"] as? String)
            .flatMap(URL.init(string:))
            .flatMap { u in
                let s = u.scheme?.lowercased()
                return (s == "https" || s == "http") ? u : nil
            }
        let isNewer = compareVersions(tag, currentVersion) == .orderedDescending
        return UpdateCheckResult(
            currentVersion: currentVersion,
            latestVersion: tag,
            releaseURL: htmlURL,
            isUpdateAvailable: isNewer
        )
    }

    public static func compareVersions(_ a: String, _ b: String) -> ComparisonResult {
        let ap = a.split(separator: ".").map { Int($0) ?? 0 }
        let bp = b.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(ap.count, bp.count)
        for i in 0..<count {
            let av = i < ap.count ? ap[i] : 0
            let bv = i < bp.count ? bp[i] : 0
            if av < bv { return .orderedAscending }
            if av > bv { return .orderedDescending }
        }
        return .orderedSame
    }
}
