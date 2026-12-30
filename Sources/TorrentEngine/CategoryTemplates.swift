import Foundation

// MARK: - Per-Category Save Paths & Seeding Templates

public struct CategoryTemplate: Sendable, Codable, Equatable, Identifiable {
    public var id: String { category }
    public var category: String
    public var saveDirectoryPath: String
    public var stopSeedingAtRatio: Double?
    public var stopSeedingAfterMinutes: Int?

    public init(
        category: String,
        saveDirectoryPath: String,
        stopSeedingAtRatio: Double? = nil,
        stopSeedingAfterMinutes: Int? = nil
    ) {
        self.category = category
        self.saveDirectoryPath = saveDirectoryPath
        self.stopSeedingAtRatio = stopSeedingAtRatio
        self.stopSeedingAfterMinutes = stopSeedingAfterMinutes
    }

    public var saveDirectoryURL: URL? {
        let trimmed = saveDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: trimmed, isDirectory: true)
    }
}

// MARK: - Offline Local GeoIP Country Resolver (Zero External Tracking)

public struct GeoIPRange: Sendable, Equatable {
    public let start: UInt32
    public let end: UInt32
    public let countryCode: String
}

/// Optional offline CSV GeoIP lookup (`startIP,endIP,CC` or `startInt,endInt,CC`).
/// Zero network requests or third-party tracking.
public struct OfflineGeoIP: Sendable {
    private let ranges: [GeoIPRange]

    public init(ranges: [GeoIPRange] = []) {
        self.ranges = ranges.sorted { $0.start < $1.start }
    }

    public var count: Int { ranges.count }

    public static func load(from url: URL) -> OfflineGeoIP {
        let path = url.path
        let now = Date()
        if let fastCached = cache.fastLookup(path: path, now: now) {
            return fastCached
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let mtime = attrs?[.modificationDate] as? Date
        let size = (attrs?[.size] as? NSNumber)?.int64Value

        if let cached = cache.lookup(path: path, mtime: mtime, size: size, now: now) {
            return cached
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return OfflineGeoIP()
        }
        let parsed = parse(csv: text)
        cache.store(parsed, path: path, mtime: mtime, size: size, now: now)
        return parsed
    }

    private final class CacheBox: @unchecked Sendable {
        private let lock = NSLock()
        private var path: String = ""
        private var mtime: Date?
        private var size: Int64?
        private var lastStatAt: Date = .distantPast
        private var value: OfflineGeoIP?

        func fastLookup(path: String, now: Date) -> OfflineGeoIP? {
            lock.lock(); defer { lock.unlock() }
            guard self.path == path, now.timeIntervalSince(lastStatAt) < 5.0 else { return nil }
            return value
        }

        func lookup(path: String, mtime: Date?, size: Int64?, now: Date) -> OfflineGeoIP? {
            lock.lock(); defer { lock.unlock() }
            guard self.path == path, self.mtime == mtime, self.size == size else { return nil }
            lastStatAt = now
            return value
        }

        func store(_ value: OfflineGeoIP, path: String, mtime: Date?, size: Int64?, now: Date) {
            lock.lock(); defer { lock.unlock() }
            self.path = path
            self.mtime = mtime
            self.size = size
            self.lastStatAt = now
            self.value = value
        }
    }

    private static let cache = CacheBox()

    public static func parse(csv: String) -> OfflineGeoIP {
        var list: [GeoIPRange] = []
        for line in csv.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let cols = trimmed.split(separator: ",").map {
                $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"")))
            }
            guard cols.count >= 3 else { continue }
            let start = UInt32(cols[0]) ?? ipv4ToUInt32(cols[0])
            let end = UInt32(cols[1]) ?? ipv4ToUInt32(cols[1])
            let cc = cols[2].uppercased()
            guard let s = start, let e = end, s <= e, cc.count == 2 else { continue }
            list.append(GeoIPRange(start: s, end: e, countryCode: cc))
        }
        return OfflineGeoIP(ranges: list)
    }

    public func countryCode(for host: String) -> String? {
        guard let ip = Self.ipv4ToUInt32(host) else { return nil }
        var lo = 0
        var hi = ranges.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let r = ranges[mid]
            if ip < r.start {
                hi = mid - 1
            } else if ip > r.end {
                lo = mid + 1
            } else {
                return r.countryCode
            }
        }
        return nil
    }

    public static func flagEmoji(for countryCode: String) -> String {
        let base: UInt32 = 127397
        return countryCode.uppercased().unicodeScalars.compactMap { scalar in
            guard scalar.value >= 65 && scalar.value <= 90 else { return nil }
            return UnicodeScalar(base + scalar.value).map(String.init)
        }.joined()
    }

    public static func ipv4ToUInt32(_ ip: String) -> UInt32? {
        let rawParts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard rawParts.count == 4 else { return nil }
        let parts = rawParts.compactMap { UInt8($0) }
        guard parts.count == 4 else { return nil }
        return (UInt32(parts[0]) << 24)
            | (UInt32(parts[1]) << 16)
            | (UInt32(parts[2]) << 8)
            | UInt32(parts[3])
    }
}
