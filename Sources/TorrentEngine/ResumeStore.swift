import Foundation
import TorrentCore

public struct ResumeRecord: Sendable, Codable {
    public let infoHashHex: String
    public let displayName: String
    public let magnetURI: String
    public let destinationDirectory: URL
    public let category: String
    public let strategy: PieceSelectionStrategy
    public let bitfield: Bitfield?
    public let filePriorities: [FilePriority]
    public let totalDownloaded: Int64
    public let totalUploaded: Int64
    public let isPaused: Bool
    public let addedAt: Date
    public let completedAt: Date?
    public let hasTorrentMetadata: Bool

    public init(
        infoHashHex: String,
        displayName: String,
        magnetURI: String,
        destinationDirectory: URL,
        category: String,
        strategy: PieceSelectionStrategy,
        bitfield: Bitfield?,
        filePriorities: [FilePriority],
        totalDownloaded: Int64,
        totalUploaded: Int64,
        isPaused: Bool,
        addedAt: Date,
        completedAt: Date?,
        hasTorrentMetadata: Bool
    ) {
        self.infoHashHex = infoHashHex
        self.displayName = displayName
        self.magnetURI = magnetURI
        self.destinationDirectory = destinationDirectory
        self.category = category
        self.strategy = strategy
        self.bitfield = bitfield
        self.filePriorities = filePriorities
        self.totalDownloaded = totalDownloaded
        self.totalUploaded = totalUploaded
        self.isPaused = isPaused
        self.addedAt = addedAt
        self.completedAt = completedAt
        self.hasTorrentMetadata = hasTorrentMetadata
    }
}

/// Atomic JSON fast-resume and settings persistence under Application Support.
public actor ResumeStore {
    public let baseDirectory: URL
    private let torrentsDir: URL
    private let backupsDir: URL
    private let settingsURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let backupDateFormatter: ISO8601DateFormatter
    private static let maxSettingsBackups = 5
    private static let visualBackupMinInterval: TimeInterval = 10.0
    private var backupSeq: UInt64 = 0
    private var lastSavedSettings: EngineSettings?
    private var lastSavedRedactedData: Data?
    private var lastBackupAt: Date = .distantPast

    public init(baseDirectory: URL? = nil) {
        let root: URL
        if let baseDirectory {
            root = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            root = appSupport.appendingPathComponent("SwiftTor", isDirectory: true)
        }
        self.baseDirectory = root
        self.torrentsDir = root.appendingPathComponent("Torrents", isDirectory: true)
        self.backupsDir = root.appendingPathComponent("Backups", isDirectory: true)
        self.settingsURL = root.appendingPathComponent("settings.json")

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.backupDateFormatter = fmt

        try? FileManager.default.createDirectory(at: torrentsDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
    }

    public func saveSettings(_ settings: EngineSettings) {
        MacKeychain.saveSecrets(from: settings, previous: lastSavedSettings)
        let safe = MacKeychain.redactedCopy(of: settings)
        guard let data = try? encoder.encode(safe) else { return }
        let fileExists = FileManager.default.fileExists(atPath: settingsURL.path)
        if data == lastSavedRedactedData && fileExists {
            lastSavedSettings = settings
            return
        }
        let isVisualOnly = lastSavedSettings.map { $0.isVisualOnlyChange(comparedTo: settings) } ?? false
        let now = Date()
        if !isVisualOnly || now.timeIntervalSince(lastBackupAt) >= Self.visualBackupMinInterval {
            rotateSettingsBackupIfExisting(at: now)
        }
        if (try? atomicWrite(data: data, to: settingsURL)) != nil {
            lastSavedRedactedData = data
            lastSavedSettings = settings
        }
    }

    /// Lists up to 5 rolling redacted `settings-*.json` backups, newest first.
    public func listSettingsBackups() -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: backupsDir,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return items
            .filter { $0.lastPathComponent.hasPrefix("settings-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    public func restoreSettingsBackup(url: URL) -> EngineSettings? {
        let resolvedBackupDir = backupsDir.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedCandidate = url.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedCandidate.deletingLastPathComponent() == resolvedBackupDir,
              let data = try? Data(contentsOf: resolvedCandidate),
              var restored = try? decoder.decode(EngineSettings.self, from: data) else {
            return nil
        }
        MacKeychain.hydrateSecrets(into: &restored)
        saveSettings(restored)
        return restored
    }

    private func rotateSettingsBackupIfExisting(at now: Date) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: settingsURL.path),
              let existing = try? Data(contentsOf: settingsURL) else { return }
        backupSeq &+= 1
        let ts = backupDateFormatter.string(from: now).replacingOccurrences(of: ":", with: "-")
        let seqSuffix = String(format: "%06llu", backupSeq)
        let backupURL = backupsDir.appendingPathComponent("settings-\(ts)-\(seqSuffix).json")
        try? atomicWrite(data: existing, to: backupURL)
        lastBackupAt = now

        let all = listSettingsBackups()
        if all.count > Self.maxSettingsBackups {
            for stale in all.dropFirst(Self.maxSettingsBackups) {
                try? fm.removeItem(at: stale)
            }
        }
    }

    public func loadSettings() -> EngineSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              var settings = try? decoder.decode(EngineSettings.self, from: data) else {
            var defaults = EngineSettings()
            MacKeychain.hydrateSecrets(into: &defaults)
            lastSavedSettings = defaults
            return defaults
        }
        // One-time migration: if legacy plaintext secrets exist in JSON, move to Keychain & rewrite redacted.
        let hadPlaintext = !settings.restAPIToken.isEmpty
            || !settings.restTLSPassphrase.isEmpty
            || !settings.remoteDaemonToken.isEmpty
            || !settings.prowlarrAPIKey.isEmpty
            || !settings.debridAPIKey.isEmpty
            || !(settings.socks5Password ?? "").isEmpty
        var persistedData: Data? = data
        if hadPlaintext {
            MacKeychain.saveSecrets(from: settings)
            let safe = MacKeychain.redactedCopy(of: settings)
            if let redactedData = try? encoder.encode(safe) {
                try? atomicWrite(data: redactedData, to: settingsURL)
                persistedData = redactedData
            }
        } else {
            // Canonicalize once so subsequent no-op saves hit the exact byte equality fast path.
            let safe = MacKeychain.redactedCopy(of: settings)
            persistedData = try? encoder.encode(safe)
        }
        MacKeychain.hydrateSecrets(into: &settings)
        lastSavedRedactedData = persistedData
        lastSavedSettings = settings
        return settings
    }

    public func save(record: ResumeRecord, torrentData: Data?) {
        let jsonURL = torrentsDir.appendingPathComponent("\(record.infoHashHex).resume.json")
        if let data = try? encoder.encode(record) {
            try? atomicWrite(data: data, to: jsonURL)
        }
        if let torrentData {
            let metainfoURL = torrentsDir.appendingPathComponent("\(record.infoHashHex).torrent")
            try? atomicWrite(data: torrentData, to: metainfoURL)
        }
    }

    public func loadAll() -> [(ResumeRecord, Data?)] {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: torrentsDir, includingPropertiesForKeys: nil) else {
            return []
        }
        var results: [(ResumeRecord, Data?)] = []
        for url in contents where url.pathExtension == "json" && url.lastPathComponent.hasSuffix(".resume.json") {
            guard let data = try? Data(contentsOf: url),
                  let record = try? decoder.decode(ResumeRecord.self, from: data) else { continue }
            let metainfoURL = torrentsDir.appendingPathComponent("\(record.infoHashHex).torrent")
            let torrentData = try? Data(contentsOf: metainfoURL)
            results.append((record, torrentData))
        }
        return results.sorted { $0.0.addedAt < $1.0.addedAt }
    }

    public func delete(infoHash: InfoHash) {
        let fm = FileManager.default
        try? fm.removeItem(at: torrentsDir.appendingPathComponent("\(infoHash.hexString).resume.json"))
        try? fm.removeItem(at: torrentsDir.appendingPathComponent("\(infoHash.hexString).torrent"))
    }

    private func atomicWrite(data: Data, to destination: URL) throws {
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tempURL = destination.appendingPathExtension("tmp.\(UUID().uuidString)")
        try data.write(to: tempURL, options: .atomic)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destination)
        }
    }
}
