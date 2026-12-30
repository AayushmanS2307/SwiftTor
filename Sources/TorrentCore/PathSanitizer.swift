import Foundation

public enum PathSanitizerError: Error, Sendable, Equatable, LocalizedError {
    case emptyPath
    case absolutePath
    case invalidSegment(String)
    case escapesDestinationRoot

    public var errorDescription: String? {
        switch self {
        case .emptyPath: "Torrent file path is empty."
        case .absolutePath: "Absolute paths are not permitted in torrent metadata."
        case .invalidSegment(let seg): "Unsafe path segment rejected: '\(seg)'."
        case .escapesDestinationRoot: "Resolved path escapes destination directory."
        }
    }
}

/// Validates untrusted path components from `.torrent` metadata to prevent path traversal attacks.
public enum PathSanitizer {
    public static func sanitizeComponents(_ components: [String]) throws -> [String] {
        guard !components.isEmpty else { throw PathSanitizerError.emptyPath }
        var cleaned: [String] = []
        cleaned.reserveCapacity(components.count)

        for raw in components {
            guard !raw.isEmpty else { throw PathSanitizerError.invalidSegment(raw) }
            guard !raw.contains("\0") else { throw PathSanitizerError.invalidSegment(raw) }
            if raw == "." || raw == ".." {
                throw PathSanitizerError.invalidSegment(raw)
            }
            if raw.contains("/") || raw.contains("\\") {
                throw PathSanitizerError.invalidSegment(raw)
            }
            // Reject drive-letter style Windows prefixes just in case
            if raw.count >= 2 && raw[raw.index(after: raw.startIndex)] == ":" && raw.first?.isLetter == true {
                throw PathSanitizerError.invalidSegment(raw)
            }
            cleaned.append(raw)
        }
        return cleaned
    }

    public static func sanitizeSingleName(_ name: String) throws -> String {
        guard !name.isEmpty else { throw PathSanitizerError.emptyPath }
        if name.hasPrefix("/") || name.hasPrefix("\\") {
            throw PathSanitizerError.absolutePath
        }
        let validated = try sanitizeComponents([name])
        return validated[0]
    }

    /// Resolves sanitized components relative to `destinationRoot` and guarantees containment.
    public static func safeURL(for components: [String], under destinationRoot: URL) throws -> URL {
        let valid = try sanitizeComponents(components)
        let root = destinationRoot.standardizedFileURL.resolvingSymlinksInPath()
        var candidate = root
        for segment in valid {
            candidate.appendPathComponent(segment, isDirectory: false)
        }
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard resolved.path.hasPrefix(rootPath) else {
            throw PathSanitizerError.escapesDestinationRoot
        }
        return candidate
    }
}
