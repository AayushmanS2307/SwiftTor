import Foundation
import TorrentCore

#if canImport(FoundationModels)
import FoundationModels
#endif

/// On-device Apple Intelligence integration (`FoundationModels` on macOS 26+) with deterministic
/// fallback heuristics for macOS 15 or devices where Apple Intelligence is not enabled.
public enum SmartIntelligence {
    public static var isFoundationModelsAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    /// Suggests a category (`Software`, `Media`, `Documents`, `Archives`, or `General`).
    public static func suggestCategory(for metadata: TorrentMetadata) async -> String {
        let validCategories = ["General", "Software", "Media", "Documents", "Archives"]

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let fileSample = metadata.files.prefix(12).map(\.relativePath).joined(separator: ", ")
            let prompt = """
            Classify this torrent into exactly one category word from: General, Software, Media, Documents, Archives.
            Name: \(metadata.name)
            Files: \(fileSample)
            Reply with only one word.
            """
            do {
                let session = LanguageModelSession()
                let response = try await session.respond(to: prompt)
                let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if let match = validCategories.first(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
                    return match
                }
            } catch {
                // Fall back to deterministic classification
            }
        }
        #endif

        return heuristicCategory(for: metadata)
    }

    /// Produces a concise human-readable summary of a torrent's file tree.
    public static func summarizeFiles(for snapshot: TorrentSnapshot) async -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.isAvailable {
            let fileSample = snapshot.files.prefix(20).map {
                "\($0.relativePath) (\(ByteCountFormatter.string(fromByteCount: $0.length, countStyle: .file)))"
            }.joined(separator: "; ")
            let prompt = """
            Summarize what is inside this download in one short sentence (max 25 words):
            Name: \(snapshot.name)
            Total files: \(snapshot.files.count)
            Sample: \(fileSample)
            """
            if let session = Optional(LanguageModelSession()),
               let response = try? await session.respond(to: prompt) {
                let text = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
            }
        }
        #endif

        return heuristicSummary(for: snapshot)
    }

    /// Smart search matching natural-language queries (e.g., "paused software", "large media", "done")
    /// in addition to direct text/hash matching.
    public static func matchesNaturalQuery(_ query: String, torrent: TorrentSnapshot) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return true }

        // Direct match first
        if torrent.name.lowercased().contains(trimmed)
            || torrent.id.hexString.contains(trimmed)
            || torrent.category.lowercased().contains(trimmed) {
            return true
        }

        // Tokenized natural-language filter hints
        let tokens = trimmed.split(separator: " ").map(String.init)
        var matchedAnyHint = false
        for token in tokens {
            switch token {
            case "paused", "stopped":
                matchedAnyHint = true
                if torrent.state != .paused { return false }
            case "downloading", "active", "dl":
                matchedAnyHint = true
                if torrent.state != .downloading && torrent.state != .fetchingMetadata { return false }
            case "seeding", "uploading", "seed":
                matchedAnyHint = true
                if torrent.state != .seeding { return false }
            case "done", "complete", "completed", "finished":
                matchedAnyHint = true
                if torrent.completedAt == nil && torrent.progress < 1.0 { return false }
            case "error", "failed", "broken":
                matchedAnyHint = true
                if torrent.state != .error { return false }
            case "private":
                matchedAnyHint = true
                if !torrent.isPrivate { return false }
            case "large", "big":
                matchedAnyHint = true
                if torrent.totalLength < 100 * 1024 * 1024 { return false }
            case "small", "tiny":
                matchedAnyHint = true
                if torrent.totalLength >= 100 * 1024 * 1024 { return false }
            default:
                if torrent.name.lowercased().contains(token) || torrent.category.lowercased().contains(token) {
                    matchedAnyHint = true
                } else {
                    return false
                }
            }
        }
        return matchedAnyHint
    }

    private static func heuristicCategory(for metadata: TorrentMetadata) -> String {
        let exts = Set(metadata.files.map { URL(fileURLWithPath: $0.displayName).pathExtension.lowercased() })
        let media: Set<String> = ["mp4", "mkv", "mov", "avi", "mp3", "flac", "wav", "m4a", "webm"]
        let software: Set<String> = ["iso", "dmg", "pkg", "app", "exe", "deb", "rpm", "img"]
        let docs: Set<String> = ["pdf", "epub", "mobi", "doc", "docx", "txt", "md", "csv"]
        let archives: Set<String> = ["zip", "tar", "gz", "7z", "rar", "xz"]

        if !exts.isDisjoint(with: software) { return "Software" }
        if !exts.isDisjoint(with: media) { return "Media" }
        if !exts.isDisjoint(with: docs) { return "Documents" }
        if !exts.isDisjoint(with: archives) { return "Archives" }
        return "General"
    }

    private static func heuristicSummary(for snapshot: TorrentSnapshot) -> String {
        let extCounts = Dictionary(grouping: snapshot.files) {
            let ext = URL(fileURLWithPath: $0.displayName).pathExtension.uppercased()
            return ext.isEmpty ? "FILE" : ext
        }.mapValues(\.count)
        let top = extCounts.sorted { $0.value > $1.value }.prefix(3)
            .map { "\($0.value) \($0.key)" }
            .joined(separator: ", ")
        let size = ByteCountFormatter.string(fromByteCount: snapshot.totalLength, countStyle: .file)
        return "\(snapshot.files.count) file(s) totaling \(size)\(top.isEmpty ? "" : " (\(top))")."
    }
}
