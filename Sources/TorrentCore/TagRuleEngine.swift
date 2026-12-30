import Foundation

// MARK: - BiglyBT-Style Tag & Category Rule Engine

public struct TagRule: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var enabled: Bool
    public var trackerHostContains: String?
    public var nameRegex: String?
    public var minSizeBytes: Int64?
    public var maxSizeBytes: Int64?
    public var isPrivateOnly: Bool?

    // Actions applied on match
    public var assignCategory: String?
    public var addTags: [String]
    public var setSequential: Bool?
    public var downloadLimitBytesPerSec: Int64?
    public var uploadLimitBytesPerSec: Int64?

    public init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        trackerHostContains: String? = nil,
        nameRegex: String? = nil,
        minSizeBytes: Int64? = nil,
        maxSizeBytes: Int64? = nil,
        isPrivateOnly: Bool? = nil,
        assignCategory: String? = nil,
        addTags: [String] = [],
        setSequential: Bool? = nil,
        downloadLimitBytesPerSec: Int64? = nil,
        uploadLimitBytesPerSec: Int64? = nil
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.trackerHostContains = trackerHostContains
        self.nameRegex = nameRegex
        self.minSizeBytes = minSizeBytes
        self.maxSizeBytes = maxSizeBytes
        self.isPrivateOnly = isPrivateOnly
        self.assignCategory = assignCategory
        self.addTags = addTags
        self.setSequential = setSequential
        self.downloadLimitBytesPerSec = downloadLimitBytesPerSec
        self.uploadLimitBytesPerSec = uploadLimitBytesPerSec
    }

    public func matches(name: String, sizeBytes: Int64, trackers: [URL], isPrivate: Bool) -> Bool {
        guard enabled else { return false }
        if let priv = isPrivateOnly, priv != isPrivate { return false }
        if let minS = minSizeBytes, sizeBytes < minS { return false }
        if let maxS = maxSizeBytes, sizeBytes > maxS { return false }
        if let hostSub = trackerHostContains?.trimmingCharacters(in: .whitespacesAndNewlines), !hostSub.isEmpty {
            let needle = hostSub.lowercased()
            let hit = trackers.contains { ($0.host ?? $0.absoluteString).lowercased().contains(needle) }
            if !hit { return false }
        }
        if let pattern = nameRegex?.trimmingCharacters(in: .whitespacesAndNewlines), !pattern.isEmpty {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return false
            }
            let range = NSRange(name.startIndex..., in: name)
            if regex.firstMatch(in: name, range: range) == nil { return false }
        }
        return true
    }
}

public enum SubcategoryPath {
    /// Resolves nested subcategory paths (e.g. `"Linux/Ubuntu"` -> `["Linux", "Ubuntu"]`),
    /// stripping unsafe components so disk routing stays strictly under the destination root.
    public static func components(for category: String) -> [String] {
        category
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    public static func parentCategory(of category: String) -> String? {
        let parts = components(for: category)
        guard parts.count > 1 else { return nil }
        return parts.dropLast().joined(separator: "/")
    }

    public static func directoryURL(base: URL, category: String) -> URL {
        components(for: category).reduce(base) { url, seg in
            url.appendingPathComponent(seg, isDirectory: true)
        }
    }
}
