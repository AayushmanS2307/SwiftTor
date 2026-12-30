import Cocoa
import FinderSync

/// Finder Sync Extension source scaffold displaying live SwiftTor badges
/// (`downloading`, `seeding`, `paused`) on active torrent folders.
/// Requires an Xcode Finder Sync target + Developer ID / App Group signing to install system-wide.
final class SwiftTorFinderSync: FIFinderSync {
    private let stateLock = NSLock()
    private var statusMap: [String: String] = [:]
    private var lastBadgePath: String?
    private var lastBadgeMTime: Date?
    private var lastBadgeSize: Int64 = -1
    private var lastCheckTime: TimeInterval = 0
    private var watchedDirectories: Set<URL> = []

    private static let appGroupID = "group.com.swifttor.shared"
    private static let maxBadgeFileBytes: Int64 = 4 * 1024 * 1024
    private static let maxWatchedDirectories = 16

    override init() {
        super.init()
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            let std = downloads.standardizedFileURL
            watchedDirectories = [std]
            FIFinderSyncController.default().directoryURLs = [std]
        }
        let specs: [(String, String, String)] = [
            ("downloading", "arrow.down.circle.fill", "Downloading"),
            ("seeding", "arrow.up.circle.fill", "Seeding"),
            ("paused", "pause.circle.fill", "Paused")
        ]
        for (id, symbol, label) in specs {
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: label) {
                FIFinderSyncController.default().setBadgeImage(img, label: label, forBadgeIdentifier: id)
            }
        }
        reloadBadges(force: true)
    }

    override func requestBadgeIdentifier(for url: URL) {
        reloadBadges(force: false)
        let key = url.standardizedFileURL.path
        let badge: String? = stateLock.withLock { statusMap[key] }
        if let badge {
            FIFinderSyncController.default().setBadgeIdentifier(badge, for: url)
        }
    }

    private func reloadBadges(force: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let prevPath: String?
        let prevMTime: Date?
        let prevSize: Int64
        let shouldSkip = stateLock.withLock { () -> Bool in
            if !force && (now - lastCheckTime) < 2.0 { return true }
            lastCheckTime = now
            return false
        }
        if shouldSkip { return }

        (prevPath, prevMTime, prevSize) = stateLock.withLock {
            (lastBadgePath, lastBadgeMTime, lastBadgeSize)
        }

        let fm = FileManager.default
        let groupURL = fm
            .containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupID)?
            .appendingPathComponent("finder-badges.json")
        let appSupportURL = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SwiftTor/finder-badges.json")

        for url in [groupURL, appSupportURL].compactMap({ $0 }) {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { continue }
            let mtime = attrs[.modificationDate] as? Date
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            guard size >= 0 && size <= Self.maxBadgeFileBytes else { continue }
            if !force && url.path == prevPath && mtime == prevMTime && size == prevSize {
                return
            }
            if let data = try? Data(contentsOf: url),
               data.count <= Int(Self.maxBadgeFileBytes),
               let map = try? JSONDecoder().decode([String: String].self, from: data) {
                let normalized = Dictionary(
                    map.map { (URL(fileURLWithPath: $0.key).standardizedFileURL.path, $0.value) },
                    uniquingKeysWith: { _, latest in latest }
                )
                applyUpdatedMap(normalized, path: url.path, mtime: mtime, size: size)
                return
            }
        }

        // Neither badge file exists or decoded cleanly: clear stale badges once.
        if prevPath != nil {
            applyUpdatedMap([:], path: nil, mtime: nil, size: -1)
        }
    }

    private func applyUpdatedMap(_ newMap: [String: String], path: String?, mtime: Date?, size: Int64) {
        let removedPaths: [String]
        let updatedDirs: Set<URL>?
        (removedPaths, updatedDirs) = stateLock.withLock {
            let removed = statusMap.keys.filter { newMap[$0] == nil }
            statusMap = newMap
            lastBadgePath = path
            lastBadgeMTime = mtime
            lastBadgeSize = size

            var dirs: Set<URL> = []
            if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
                dirs.insert(downloads.standardizedFileURL)
            }
            for itemPath in newMap.keys where dirs.count < Self.maxWatchedDirectories {
                let parent = URL(fileURLWithPath: itemPath).standardizedFileURL.deletingLastPathComponent()
                let parentPath = parent.path
                if parentPath != "/" && parentPath != "/Users" && parentPath != "/Volumes" {
                    dirs.insert(parent)
                }
            }
            if dirs != watchedDirectories && !dirs.isEmpty {
                watchedDirectories = dirs
                return (removed, dirs)
            }
            return (removed, nil)
        }

        let controller = FIFinderSyncController.default()
        for stalePath in removedPaths {
            controller.setBadgeIdentifier("", for: URL(fileURLWithPath: stalePath))
        }
        if let updatedDirs {
            controller.directoryURLs = updatedDirs
        }
    }
}
