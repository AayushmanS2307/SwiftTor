import Foundation

public enum LogLevel: String, Sendable, CaseIterable, Codable {
    case info
    case warning
    case error

    public var label: String {
        rawValue.uppercased()
    }
}

public enum LogCategory: String, Sendable, CaseIterable, Codable {
    case engine = "Engine"
    case tracker = "Tracker"
    case peer = "Peer"
    case dht = "DHT"
    case network = "Network"
    case webseed = "WebSeed"
    case rss = "RSS"
    case hook = "Hook"
}

public struct ActivityLogEntry: Sendable, Equatable, Identifiable {
    public let id: Int
    public let timestamp: Date
    public let level: LogLevel
    public let category: LogCategory
    public let message: String

    public init(id: Int, timestamp: Date, level: LogLevel, category: LogCategory, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.message = message
    }
}

/// Bounded ring-buffer diagnostics logger for live troubleshooting (tracker errors,
/// banned IPs, kill-switch drops, UPnP/NAT-PMP mapping, peer handshake failures, etc.).
public actor ActivityLog {
    private var entries: [ActivityLogEntry] = []
    private var nextID: Int = 1
    private let maxEntries: Int

    public init(maxEntries: Int = 500) {
        self.maxEntries = max(50, maxEntries)
    }

    public func log(_ level: LogLevel, category: LogCategory, _ message: String) {
        let entry = ActivityLogEntry(
            id: nextID,
            timestamp: Date(),
            level: level,
            category: category,
            message: message
        )
        nextID += 1
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
    }

    public func snapshot() -> [ActivityLogEntry] {
        entries.reversed()
    }

    public func clear() {
        entries.removeAll()
    }
}
