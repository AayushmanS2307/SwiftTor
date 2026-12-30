import Foundation

/// High-speed sorted IPv4 interval table (O(log n) lookup) supporting standard P2P/PGP blocklists.
public struct IPBlocklist: Sendable, Equatable {
    public struct Interval: Sendable, Equatable {
        public let start: UInt32
        public let end: UInt32
    }

    public private(set) var intervals: [Interval] = []

    public var count: Int { intervals.count }
    public var isEmpty: Bool { intervals.isEmpty }

    public init(intervals: [Interval] = []) {
        self.intervals = Self.merge(intervals)
    }

    /// Parses P2P/PeerGuardian plaintext lines: `Description:1.2.3.4-1.2.3.255`
    /// Also accepts bare `1.2.3.4-1.2.3.255` or single-IP entries.
    public init(text: String) {
        var parsed: [Interval] = []
        text.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { return }
            let rangePart: Substring
            if let lastColon = trimmed.lastIndex(of: ":") {
                rangePart = trimmed[trimmed.index(after: lastColon)...]
            } else {
                rangePart = trimmed[...]
            }
            let bounds = rangePart.split(separator: "-", maxSplits: 1)
            if bounds.count == 2,
               let lo = Self.parseIPv4(bounds[0]),
               let hi = Self.parseIPv4(bounds[1]) {
                parsed.append(Interval(start: min(lo, hi), end: max(lo, hi)))
            } else if bounds.count == 1,
                      let single = Self.parseIPv4(bounds[0]) {
                parsed.append(Interval(start: single, end: single))
            }
        }
        self.intervals = Self.merge(parsed)
    }

    public static func load(from url: URL) throws -> IPBlocklist {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let content = try String(contentsOf: url, encoding: .utf8)
        return IPBlocklist(text: content)
    }

    public func isBlocked(_ host: String) -> Bool {
        guard !intervals.isEmpty, let ip = Self.parseIPv4(host[...]) else { return false }
        var low = 0
        var high = intervals.count - 1
        while low <= high {
            let mid = (low + high) >> 1
            let iv = intervals[mid]
            if ip < iv.start {
                high = mid - 1
            } else if ip > iv.end {
                low = mid + 1
            } else {
                return true
            }
        }
        return false
    }

    private static func parseIPv4(_ slice: Substring) -> UInt32? {
        let utf8 = slice.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        while start < end && (utf8[start] == 0x20 || utf8[start] == 0x09) {
            start = utf8.index(after: start)
        }
        while end > start {
            let prev = utf8.index(before: end)
            if utf8[prev] == 0x20 || utf8[prev] == 0x09 {
                end = prev
            } else {
                break
            }
        }
        guard start < end else { return nil }

        var result: UInt32 = 0
        var current: UInt32 = 0
        var digits = 0
        var dots = 0
        var idx = start
        while idx < end {
            let byte = utf8[idx]
            if byte == 0x2E { // '.'
                guard digits > 0, dots < 3 else { return nil }
                result = (result << 8) | current
                current = 0
                digits = 0
                dots += 1
            } else if byte >= 0x30 && byte <= 0x39 {
                digits += 1
                guard digits <= 3 else { return nil }
                current = current * 10 + UInt32(byte - 0x30)
                guard current <= 255 else { return nil }
            } else {
                return nil
            }
            idx = utf8.index(after: idx)
        }
        guard dots == 3, digits > 0 else { return nil }
        return (result << 8) | current
    }

    private static func merge(_ raw: [Interval]) -> [Interval] {
        guard !raw.isEmpty else { return [] }
        let sorted = raw.sorted { $0.start == $1.start ? $0.end < $1.end : $0.start < $1.start }
        var merged: [Interval] = [sorted[0]]
        for iv in sorted.dropFirst() {
            let last = merged[merged.count - 1]
            if iv.start <= last.end &+ 1 && last.end < UInt32.max || iv.start <= last.end {
                merged[merged.count - 1] = Interval(start: last.start, end: max(last.end, iv.end))
            } else {
                merged.append(iv)
            }
        }
        return merged
    }
}
