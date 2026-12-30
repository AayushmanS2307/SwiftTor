import Foundation

public struct DailyBandwidthPoint: Sendable, Codable, Equatable, Identifiable {
    public var id: String { dayKey }
    public let dayKey: String
    public var downloaded: Int64
    public var uploaded: Int64

    public init(dayKey: String, downloaded: Int64, uploaded: Int64) {
        self.dayKey = dayKey
        self.downloaded = downloaded
        self.uploaded = uploaded
    }
}

public struct BandwidthStats: Sendable, Codable, Equatable {
    public var lifetimeDownloaded: Int64 = 0
    public var lifetimeUploaded: Int64 = 0
    public var dailyDownloaded: Int64 = 0
    public var dailyUploaded: Int64 = 0
    public var weeklyDownloaded: Int64 = 0
    public var weeklyUploaded: Int64 = 0
    public var monthlyDownloaded: Int64 = 0
    public var monthlyUploaded: Int64 = 0
    public var peakDownloadRate: Int64 = 0
    public var peakUploadRate: Int64 = 0
    public var lastDayKey: String = ""
    public var lastWeekKey: String = ""
    public var lastMonthKey: String = ""
    public var lastCleanShutdown: Bool = true
    public var dailyHistory: [DailyBandwidthPoint] = []

    public init() {}
}

/// Persists lifetime/daily/weekly/monthly bandwidth statistics, peak speeds, and crash-recovery state.
public actor StatsStore {
    private let fileURL: URL
    private let encoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        return enc
    }()
    private var stats = BandwidthStats()
    public private(set) var recoveredFromUncleanExit = false

    public init(baseDirectory: URL? = nil) {
        let root: URL
        if let baseDirectory {
            root = baseDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            root = appSupport.appendingPathComponent("SwiftTor", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        self.fileURL = root.appendingPathComponent("stats.json")
    }

    public func loadOnLaunch() -> BandwidthStats {
        if let data = try? Data(contentsOf: fileURL),
           let loaded = try? JSONDecoder().decode(BandwidthStats.self, from: data) {
            stats = loaded
            recoveredFromUncleanExit = !loaded.lastCleanShutdown
        }
        rollPeriodsIfNeeded()
        // Mark unclean until graceful shutdown flips it back to true
        stats.lastCleanShutdown = false
        save()
        return stats
    }

    public func record(downloadedDelta: Int64, uploadedDelta: Int64, downRate: Int64, upRate: Int64) {
        rollPeriodsIfNeeded()
        let d = max(0, downloadedDelta)
        let u = max(0, uploadedDelta)
        stats.lifetimeDownloaded += d
        stats.lifetimeUploaded += u
        stats.dailyDownloaded += d
        stats.dailyUploaded += u
        stats.weeklyDownloaded += d
        stats.weeklyUploaded += u
        stats.monthlyDownloaded += d
        stats.monthlyUploaded += u
        if downRate > stats.peakDownloadRate { stats.peakDownloadRate = downRate }
        if upRate > stats.peakUploadRate { stats.peakUploadRate = upRate }
        if let idx = stats.dailyHistory.firstIndex(where: { $0.dayKey == stats.lastDayKey }) {
            stats.dailyHistory[idx].downloaded += d
            stats.dailyHistory[idx].uploaded += u
        } else if !stats.lastDayKey.isEmpty {
            stats.dailyHistory.append(DailyBandwidthPoint(dayKey: stats.lastDayKey, downloaded: d, uploaded: u))
            if stats.dailyHistory.count > 30 {
                stats.dailyHistory.removeFirst(stats.dailyHistory.count - 30)
            }
        }
    }

    public func markCleanShutdown() {
        stats.lastCleanShutdown = true
        save()
    }

    public func current() -> BandwidthStats {
        stats
    }

    public func reset() {
        stats = BandwidthStats()
        rollPeriodsIfNeeded()
        stats.lastCleanShutdown = false
        save()
    }

    public func save() {
        if let data = try? encoder.encode(stats) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private func rollPeriodsIfNeeded(date: Date = Date()) {
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day, .weekOfYear, .yearForWeekOfYear], from: date)
        let dayKey = "\(comps.year ?? 0)-\(comps.month ?? 0)-\(comps.day ?? 0)"
        let weekKey = "\(comps.yearForWeekOfYear ?? comps.year ?? 0)-W\(comps.weekOfYear ?? 0)"
        let monthKey = "\(comps.year ?? 0)-\(comps.month ?? 0)"

        if stats.lastDayKey != dayKey {
            stats.dailyDownloaded = 0
            stats.dailyUploaded = 0
            stats.lastDayKey = dayKey
        }
        if stats.lastWeekKey != weekKey {
            stats.weeklyDownloaded = 0
            stats.weeklyUploaded = 0
            stats.lastWeekKey = weekKey
        }
        if stats.lastMonthKey != monthKey {
            stats.monthlyDownloaded = 0
            stats.monthlyUploaded = 0
            stats.lastMonthKey = monthKey
        }
    }
}
