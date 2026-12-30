import Foundation

/// Per-torrent override settings allowing custom limits, seed rules, and storage folder rename.
public struct TorrentOverride: Sendable, Codable, Equatable {
    public var downloadLimitBytesPerSec: Int64?
    public var uploadLimitBytesPerSec: Int64?
    public var maxPeers: Int?
    public var stopSeedingAtRatio: Double?
    public var stopSeedingAfterMinutes: Int?
    public var displayNameOverride: String?
    public var tags: [String]
    public var queuePosition: Int

    public init(
        downloadLimitBytesPerSec: Int64? = nil,
        uploadLimitBytesPerSec: Int64? = nil,
        maxPeers: Int? = nil,
        stopSeedingAtRatio: Double? = nil,
        stopSeedingAfterMinutes: Int? = nil,
        displayNameOverride: String? = nil,
        tags: [String] = [],
        queuePosition: Int = 0
    ) {
        self.downloadLimitBytesPerSec = downloadLimitBytesPerSec
        self.uploadLimitBytesPerSec = uploadLimitBytesPerSec
        self.maxPeers = maxPeers
        self.stopSeedingAtRatio = stopSeedingAtRatio
        self.stopSeedingAfterMinutes = stopSeedingAfterMinutes
        self.displayNameOverride = displayNameOverride
        self.tags = tags
        self.queuePosition = queuePosition
    }
}

/// Saved smart filter rule supporting compound predicates like `size > 5 GB AND ratio < 1.0`.
public struct SmartFilterRule: Sendable, Codable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var query: String

    public init(id: UUID = UUID(), name: String, query: String) {
        self.id = id
        self.name = name
        self.query = query
    }

    public static let defaultRules: [SmartFilterRule] = [
        SmartFilterRule(name: "Large & Low Ratio", query: "size > 5 GB AND ratio < 1.0"),
        SmartFilterRule(name: "Ready to Seed", query: "progress >= 100 AND ratio < 2.0"),
        SmartFilterRule(name: "Private Trackers", query: "private = true")
    ]

    /// Evaluates a compound AND-expression against lightweight torrent metrics.
    public func matches(
        totalBytes: Int64,
        ratio: Double,
        progress: Double,
        isPrivate: Bool,
        state: String,
        tags: [String],
        category: String,
        name: String
    ) -> Bool {
        let clauses = query
            .components(separatedBy: " AND ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !clauses.isEmpty else { return true }

        for clause in clauses {
            if !evaluateClause(
                clause,
                totalBytes: totalBytes,
                ratio: ratio,
                progress: progress,
                isPrivate: isPrivate,
                state: state,
                tags: tags,
                category: category,
                name: name
            ) {
                return false
            }
        }
        return true
    }

    private func evaluateClause(
        _ clause: String,
        totalBytes: Int64,
        ratio: Double,
        progress: Double,
        isPrivate: Bool,
        state: String,
        tags: [String],
        category: String,
        name: String
    ) -> Bool {
        let operators = [">=", "<=", "!=", ">", "<", "="]
        for op in operators {
            if let range = clause.range(of: op) {
                let lhs = clause[..<range.lowerBound].trimmingCharacters(in: .whitespaces).lowercased()
                let rhs = clause[range.upperBound...].trimmingCharacters(in: .whitespaces)
                switch lhs {
                case "size":
                    guard let threshold = Self.parseByteSize(rhs) else { return false }
                    return compare(Double(totalBytes), op, Double(threshold))
                case "ratio":
                    guard let threshold = Double(rhs) else { return false }
                    return compare(ratio, op, threshold)
                case "progress":
                    let clean = rhs.replacingOccurrences(of: "%", with: "")
                    guard let threshold = Double(clean) else { return false }
                    return compare(progress * 100.0, op, threshold)
                case "private":
                    let want = rhs.lowercased() == "true" || rhs == "1" || rhs.lowercased() == "yes"
                    return op == "!=" ? (isPrivate != want) : (isPrivate == want)
                case "state":
                    let eq = state.caseInsensitiveCompare(rhs) == .orderedSame
                    return op == "!=" ? !eq : eq
                case "category":
                    let eq = category.caseInsensitiveCompare(rhs) == .orderedSame
                    return op == "!=" ? !eq : eq
                case "tag":
                    let has = tags.contains { $0.caseInsensitiveCompare(rhs) == .orderedSame }
                    return op == "!=" ? !has : has
                case "name":
                    let has = name.localizedCaseInsensitiveContains(rhs)
                    return op == "!=" ? !has : has
                default:
                    return false
                }
            }
        }
        // Fallback: substring match across name / category / tags
        let lower = clause.lowercased()
        return name.lowercased().contains(lower)
            || category.lowercased().contains(lower)
            || tags.contains { $0.lowercased().contains(lower) }
    }

    private func compare(_ a: Double, _ op: String, _ b: Double) -> Bool {
        switch op {
        case ">": a > b
        case "<": a < b
        case ">=": a >= b
        case "<=": a <= b
        case "=": abs(a - b) < 1e-6
        case "!=": abs(a - b) >= 1e-6
        default: false
        }
    }

    public static func parseByteSize(_ raw: String) -> Int64? {
        let upper = raw.trimmingCharacters(in: .whitespaces).uppercased()
        let suffixes: [(String, Double)] = [
            ("TB", 1024 * 1024 * 1024 * 1024),
            ("GB", 1024 * 1024 * 1024),
            ("MB", 1024 * 1024),
            ("KB", 1024),
            ("B", 1)
        ]
        for (suffix, mult) in suffixes where upper.hasSuffix(suffix) {
            let numStr = upper.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
            if let num = Double(numStr), num.isFinite {
                let scaled = num * mult
                guard scaled.isFinite, scaled >= 0, scaled < Double(Int64.max) else { return nil }
                return Int64(scaled)
            }
        }
        guard let bytes = Int64(upper), bytes >= 0 else { return nil }
        return bytes
    }
}
