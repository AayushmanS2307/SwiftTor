import Foundation
import Observation
import AppKit
import UserNotifications
import TorrentCore
import TorrentNetwork

public enum SidebarFilter: String, Hashable, CaseIterable, Identifiable, Sendable {
    case all = "All Torrents"
    case downloading = "Downloading"
    case seeding = "Seeding"
    case completed = "Completed"
    case paused = "Paused"
    case trackerError = "Tracker Error"
    case error = "Error"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .all: "tray.full"
        case .downloading: "arrow.down.circle.fill"
        case .seeding: "arrow.up.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .paused: "pause.circle.fill"
        case .trackerError: "antenna.radiowaves.left.and.right.slash"
        case .error: "exclamationmark.triangle.fill"
        }
    }
}

public struct PendingTorrentImport: Identifiable, Sendable {
    public let id = UUID()
    public let metadata: TorrentMetadata
    public let sourceURL: URL?

    public init(metadata: TorrentMetadata, sourceURL: URL?) {
        self.metadata = metadata
        self.sourceURL = sourceURL
    }
}

/// Main-actor `@Observable` facade connecting `TorrentEngineProtocol` to SwiftUI.
@MainActor
@Observable
public final class TorrentManager {
    public let engine: any TorrentEngineProtocol

    public private(set) var torrents: [TorrentSnapshot] = []
    public var selectedFilter: SidebarFilter = .all {
        didSet { if oldValue != selectedFilter { recomputeFilteredTorrents() } }
    }
    public var selectedCategory: String? = nil {
        didSet { if oldValue != selectedCategory { recomputeFilteredTorrents() } }
    }
    public var selectedTag: String? = nil {
        didSet { if oldValue != selectedTag { recomputeFilteredTorrents() } }
    }
    public var selectedSmartFilterID: UUID? = nil {
        didSet { if oldValue != selectedSmartFilterID { recomputeFilteredTorrents() } }
    }
    public var selectedTorrentID: InfoHash? = nil
    public var selectedTorrentIDs: Set<InfoHash> = []
    public let undoManager = UndoManager()
    public var searchQuery: String = "" {
        didSet { if oldValue != searchQuery { recomputeFilteredTorrents() } }
    }
    public var inspectorVisible: Bool = true
    public var settings: EngineSettings = EngineSettings()
    public var pendingImport: PendingTorrentImport? = nil
    public var showMagnetSheet: Bool = false
    public var showCreateTorrentSheet: Bool = false
    public var showDiagnosticsSheet: Bool = false
    public var showRSSSheet: Bool = false
    public var showCommandPalette: Bool = false
    public var showEcosystemSheet: Bool = false
    public var previewMediaURL: URL? = nil
    public var previewMediaTitle: String = ""
    public var editingOverrideTorrent: TorrentSnapshot? = nil
    public var aiSummaryByTorrent: [InfoHash: String] = [:]
    public var lastError: String? = nil
    public var globalSpeedHistory: [SpeedSample] = []

    // Diagnostics & Reachability live state
    public private(set) var diagnosticsEntries: [ActivityLogEntry] = []
    public private(set) var bandwidthStats: BandwidthStats = BandwidthStats()
    public private(set) var portMappingSummary: String = "Checking…"
    public private(set) var isPortMapped: Bool = false
    public private(set) var dhtNodes: Int = 0
    public private(set) var bannedIPCount: Int = 0
    public private(set) var crashRecovered: Bool = false
    public private(set) var rssHistory: [RSSFeedItem] = []

    // Roadmap A–G live state
    public private(set) var externalIPv4: String? = nil
    public private(set) var thermalLevel: ThermalLevel = ThermalLevel.current
    public private(set) var sessionShutdownDeadline: Date? = nil
    public var directDownloads: [DirectDownloadItem] = []
    public var indexerResults: [IndexerSearchResult] = []
    public var lastStatusBanner: String? = nil
    public var lastDebridStatus: CloudDebridStatus? = nil
    public var updateCheckMessage: String? = nil
    public var latestReleaseURL: URL? = nil
    public var remoteModeEnabled: Bool = false
    public var remoteEntries: [RemoteDaemonClient.RemoteEntry] = []
    public var remoteSelectedID: String? = nil
    public var remoteSelectedDetail: RemoteDaemonClient.RemoteTorrentDetail? = nil
    public var remoteConnectionMode: String = "Idle"
    public var remoteLastError: String? = nil
    public var remoteTurtleMode: Bool = false
    public var remoteGlobalDownLimit: Int64 = 0
    public var remoteGlobalUpLimit: Int64 = 0
    public var remoteDownRate: Int64 = 0
    public var remoteUpRate: Int64 = 0
    public var discoveredDaemons: [RemoteDaemonClient.DiscoveredDaemon] = []
    public var isScanningDaemons: Bool = false
    public var networkSelfCheckSummary: String? = nil
    public var isRunningNetworkCheck: Bool = false
    public var settingsBackups: [URL] = []
    public private(set) var isBoundInterfaceActive: Bool = true

    private let externalIPResolver = ExternalIPResolver()
    private let thermalMonitor = ThermalMonitor()
    private let directDownloadManager = DirectDownloadManager()
    private let remoteDaemonClient = RemoteDaemonClient()
    private var bonjourBrowser: BonjourDaemonBrowser?
    private var remotePollTask: Task<Void, Never>?
    private var triggeredQuotaMonthKey: String = ""
    private var handledSeedingGoalIDs: Set<InfoHash> = []
    private var shutdownTimerTask: Task<Void, Never>?
    private var notificationDelegate: NotificationActionDelegate?
    private var spotlightTick = 0
    private var lastSpotlightDigest = 0
    private var remoteSSETick = 0
    private var streamTask: Task<Void, Never>?
    private var sleepAssertion: NSObjectProtocol?
    private var speedSeq = 0
    private var lastDockTick = 0
    private var lastDockCount = -1
    private var lastDockProgressBucket = -1
    private var lastActiveDownloadCount = 0
    private var lastBadgeTick = 0
    private var lastBadgeDigest = 0
    private var lastWidgetDigest = 0
    private var lastBoundInterfaceCheckedAt = Date.distantPast
    private var lastSpeedSampleAt = Date.distantPast
    private var lastBadgeJSON = Data()
    private var lastWidgetJSON = Data()
    private var lastSyncedRESTPrefs = ""
    private var lastSpeedWasZero = true
    private var pendingSettingsToPersist: EngineSettings?
    private var settingsDebounceTask: Task<Void, Never>?
    private var settingsFlushTask: Task<Void, Never>?

    // Single-pass cached aggregates updated once per snapshot batch (avoids O(N) scans per SwiftUI redraw).
    private var cachedDownloadRate: Int64 = 0
    private var cachedUploadRate: Int64 = 0
    private var cachedActiveDownloadCount: Int = 0
    private var cachedFilterCounts: [SidebarFilter: Int] = [:]
    private var cachedCategories: [String] = ["Documents", "General", "Media", "Software"]
    private var cachedAllTags: [String] = []
    private var cachedFilteredTorrents: [TorrentSnapshot] = []
    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()

    public init(engine: (any TorrentEngineProtocol)? = nil) {
        if let engine {
            self.engine = engine
        } else {
            let pure = PureSwiftTorrentEngine()
            self.engine = pure
        }
    }

    public func start() {
        guard streamTask == nil else { return }
        if let pure = engine as? PureSwiftTorrentEngine {
            Task { [weak self] in
                await pure.setCompletionHandler { [weak self] snap in
                    Task { @MainActor in
                        self?.sendCompletionNotification(for: snap)
                    }
                }
                await pure.setSettingsChangeHandler { [weak self] updated in
                    Task { @MainActor in
                        guard let self else { return }
                        if let pending = self.pendingSettingsToPersist {
                            // Keep an in-flight local visual slider edit while still absorbing non-visual REST changes.
                            var merged = updated
                            merged.theme = pending.theme
                            merged.liquidGlass = pending.liquidGlass
                            merged.showCompactColumns = pending.showCompactColumns
                            merged.useTableViewMode = pending.useTableViewMode
                            merged.showPeersColumn = pending.showPeersColumn
                            merged.showRatioColumn = pending.showRatioColumn
                            merged.showETAColumn = pending.showETAColumn
                            self.pendingSettingsToPersist = merged
                            self.settings = merged
                        } else {
                            self.settings = updated
                        }
                    }
                }
                await pure.setRESTErrorHandler { [weak self] message in
                    Task { @MainActor in
                        self?.lastError = message
                    }
                }
            }
        }
        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.engine.start()
            self.settings = await self.engine.currentSettings()
            self.refreshBoundInterfaceStatusIfNeeded(force: true)
            self.requestNotificationPermissionIfNeeded()
            self.thermalMonitor.start { [weak self] level in
                Task { @MainActor in
                    self?.thermalLevel = level
                }
            }
            Task { [weak self] in
                await self?.refreshExternalIP()
            }

            for await batch in self.engine.snapshotStream() {
                self.torrents = batch
                self.recomputeAggregates(batch)
                self.recordGlobalSpeed()
                self.updateSleepAssertion()
                self.updateDockBadge()
                self.lastBadgeTick += 1
                let activeTransitionedToIdle = self.cachedActiveDownloadCount == 0 && self.lastActiveDownloadCount > 0
                self.lastActiveDownloadCount = self.cachedActiveDownloadCount
                if self.lastBadgeTick % 8 == 1 || activeTransitionedToIdle {
                    self.writeFinderBadges(batch)
                    self.refreshBoundInterfaceStatusIfNeeded(force: false)
                }
                self.lastDockTick += 1
                self.spotlightTick += 1
                if self.settings.enableSpotlightIndexing && self.spotlightTick % 120 == 1 {
                    var hasher = Hasher()
                    for s in batch {
                        hasher.combine(s.id); hasher.combine(s.name); hasher.combine(s.state)
                    }
                    let sig = hasher.finalize()
                    if sig != self.lastSpotlightDigest {
                        self.lastSpotlightDigest = sig
                        SpotlightIndexer.indexTorrents(batch)
                    }
                }
                if self.lastDockTick % 24 == 0 && (self.cachedActiveDownloadCount > 0 || self.settings.monthlyQuotaGB > 0) {
                    await self.refreshDiagnostics()
                }
            }
        }
    }

    public func shutdown() async {
        streamTask?.cancel()
        streamTask = nil
        remotePollTask?.cancel()
        remotePollTask = nil
        shutdownTimerTask?.cancel()
        shutdownTimerTask = nil
        thermalMonitor.stop()
        bonjourBrowser?.stop()
        isScanningDaemons = false
        await flushPendingSettingsNow()
        if let assertion = sleepAssertion {
            ProcessInfo.processInfo.endActivity(assertion)
            sleepAssertion = nil
        }
        await engine.stop()
    }

    // MARK: - Derived State

    public var filteredTorrents: [TorrentSnapshot] {
        cachedFilteredTorrents
    }

    private func recomputeFilteredTorrents() {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeRule = selectedSmartFilterID.flatMap { id in
            settings.savedSmartFilters.first { $0.id == id }
        }
        cachedFilteredTorrents = torrents.filter { item in
            let matchesFilter: Bool = switch selectedFilter {
            case .all: true
            case .downloading: item.state == .downloading || item.state == .fetchingMetadata || item.state == .checking
            case .seeding: item.state == .seeding
            case .completed: item.completedAt != nil || item.progress >= 1.0
            case .paused: item.state == .paused
            case .trackerError: item.hasTrackerError
            case .error: item.state == .error
            }
            guard matchesFilter else { return false }

            if let cat = selectedCategory, item.category != cat {
                return false
            }

            if let tag = selectedTag, !item.override.tags.contains(tag) {
                return false
            }

            if let rule = activeRule {
                guard rule.matches(
                    totalBytes: item.totalLength,
                    ratio: item.shareRatio,
                    progress: item.progress,
                    isPrivate: item.isPrivate,
                    state: item.state.rawValue,
                    tags: item.override.tags,
                    category: item.category,
                    name: item.name
                ) else { return false }
            }

            if !trimmed.isEmpty {
                return SmartIntelligence.matchesNaturalQuery(trimmed, torrent: item)
            }
            return true
        }
    }

    public var allTags: [String] { cachedAllTags }

    public var selectedTorrent: TorrentSnapshot? {
        guard let selectedTorrentID else { return filteredTorrents.first }
        return torrents.first { $0.id == selectedTorrentID }
    }

    public var globalDownloadRate: Int64 { cachedDownloadRate }

    public var globalUploadRate: Int64 { cachedUploadRate }

    public var activeDownloadCount: Int { cachedActiveDownloadCount }

    public var categories: [String] { cachedCategories }

    public func count(for filter: SidebarFilter) -> Int {
        cachedFilterCounts[filter] ?? 0
    }

    private func recomputeAggregates(_ batch: [TorrentSnapshot]) {
        var dl: Int64 = 0
        var ul: Int64 = 0
        var activeDL = 0
        var downloading = 0
        var seeding = 0
        var completed = 0
        var paused = 0
        var trackerErr = 0
        var err = 0
        var catSet = Set(["General", "Software", "Media", "Documents"])
        for c in settings.customCategories { catSet.insert(c) }
        var tagSet = Set<String>()

        for item in batch {
            dl += item.downloadRate
            ul += item.uploadRate
            catSet.insert(item.category)
            for tag in item.override.tags { tagSet.insert(tag) }
            if item.hasTrackerError { trackerErr += 1 }
            if item.completedAt != nil || item.progress >= 1.0 { completed += 1 }
            switch item.state {
            case .downloading, .fetchingMetadata:
                activeDL += 1
                downloading += 1
            case .checking:
                downloading += 1
            case .seeding:
                seeding += 1
            case .paused:
                paused += 1
            case .error:
                err += 1
            case .completed:
                break
            }
        }
        cachedDownloadRate = dl
        cachedUploadRate = ul
        cachedActiveDownloadCount = activeDL
        cachedFilterCounts = [
            .all: batch.count,
            .downloading: downloading,
            .seeding: seeding,
            .completed: completed,
            .paused: paused,
            .trackerError: trackerErr,
            .error: err
        ]
        cachedCategories = catSet.sorted()
        cachedAllTags = tagSet.sorted()
        recomputeFilteredTorrents()
    }

    // MARK: - Actions

    public func presentImportSheet(for url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let meta = try TorrentMetadata.decode(from: data)
            pendingImport = PendingTorrentImport(metadata: meta, sourceURL: url)
        } catch {
            lastError = "Couldn't read torrent file: \(error.localizedDescription)"
        }
    }

    public func confirmImport(
        _ item: PendingTorrentImport,
        destination: URL,
        category: String,
        startPaused: Bool,
        strategy: PieceSelectionStrategy,
        priorities: [FilePriority]
    ) {
        let template = settings.categoryTemplates.first { $0.category == category }
        let resolvedDest = template?.saveDirectoryURL ?? destination
        let opts = AddTorrentOptions(
            destinationDirectory: resolvedDest,
            startPaused: startPaused,
            category: category,
            filePriorities: priorities,
            strategy: strategy
        )
        pendingImport = nil
        Task {
            do {
                let hash = try await engine.addTorrent(metadata: item.metadata, options: opts)
                if let template, template.stopSeedingAtRatio != nil {
                    var ov = TorrentOverride()
                    ov.stopSeedingAtRatio = template.stopSeedingAtRatio
                    updateOverride(id: hash, override: ov)
                }
                self.selectedTorrentID = hash
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    public func addMagnet(urlString: String, destination: URL? = nil, category: String = "General", startPaused: Bool = false) {
        guard let parsed = MagnetLink(urlString: urlString) else {
            lastError = "Invalid magnet link. Expected magnet:?xt=urn:btih:..."
            return
        }
        var mergedTrackers = parsed.trackers
        for raw in settings.defaultTrackers {
            if let u = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)), !mergedTrackers.contains(u) {
                mergedTrackers.append(u)
            }
        }
        let magnet = MagnetLink(
            infoHash: parsed.infoHash,
            displayName: parsed.displayName,
            trackers: mergedTrackers,
            webSeeds: parsed.webSeeds,
            peerEndpoints: parsed.peerEndpoints
        )
        let opts = AddTorrentOptions(
            destinationDirectory: destination ?? settings.defaultDownloadDirectory,
            startPaused: startPaused,
            category: category
        )
        Task {
            do {
                let hash = try await engine.addMagnet(magnet, options: opts)
                self.selectedTorrentID = hash
            } catch {
                self.lastError = error.localizedDescription
            }
        }
    }

    public func handleIncomingURL(_ url: URL) {
        if url.scheme?.lowercased() == "magnet" {
            addMagnet(urlString: url.absoluteString)
        } else if url.isFileURL && url.pathExtension.lowercased() == "torrent" {
            presentImportSheet(for: url)
        }
    }

    public func pause(_ id: InfoHash) {
        undoManager.registerUndo(withTarget: self) { target in
            Task { @MainActor in target.resume(id) }
        }
        undoManager.setActionName("Pause Torrent")
        Task { await engine.pause(id: id) }
    }

    public func resume(_ id: InfoHash) {
        undoManager.registerUndo(withTarget: self) { target in
            Task { @MainActor in target.pause(id) }
        }
        undoManager.setActionName("Resume Torrent")
        Task { await engine.resume(id: id) }
    }

    public func pauseAll() {
        Task { await engine.pauseAll() }
    }

    public func resumeAll() {
        Task { await engine.resumeAll() }
    }

    public func remove(_ id: InfoHash, deleteFiles: Bool) {
        if selectedTorrentID == id {
            selectedTorrentID = nil
        }
        selectedTorrentIDs.remove(id)
        if settings.enableSpotlightIndexing {
            SpotlightIndexer.removeTorrent(infoHashHex: id.hexString)
        }
        Task { await engine.remove(id: id, deleteFiles: deleteFiles) }
    }

    public func recheck(_ id: InfoHash) {
        Task { await engine.recheck(id: id) }
    }

    public func reannounce(_ id: InfoHash) {
        Task { await engine.reannounce(id: id) }
    }

    public func setFilePriority(id: InfoHash, fileIndex: Int, priority: FilePriority) {
        Task { await engine.setFilePriority(id: id, fileIndex: fileIndex, priority: priority) }
    }

    public func setStrategy(id: InfoHash, strategy: PieceSelectionStrategy) {
        Task { await engine.setStrategy(id: id, strategy: strategy) }
    }

    public func revealInFinder(_ snapshot: TorrentSnapshot) {
        let target = snapshot.rootItemURL
        if FileManager.default.fileExists(atPath: target.path) {
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } else {
            NSWorkspace.shared.open(snapshot.destinationURL)
        }
    }

    public func openFile(id: InfoHash, fileIndex: Int) {
        Task {
            if let url = await engine.fileURL(id: id, fileIndex: fileIndex),
               FileManager.default.fileExists(atPath: url.path) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    public func applySettings(_ newSettings: EngineSettings) {
        let old = settings
        guard newSettings != old else { return }
        let resetGoals = newSettings.stopSeedingAtRatio != old.stopSeedingAtRatio
            || newSettings.stopSeedingAfterMinutes != old.stopSeedingAfterMinutes
            || newSettings.seedingGoalAction != old.seedingGoalAction
        let categoriesChanged = newSettings.customCategories != old.customCategories
        let smartFiltersChanged = newSettings.savedSmartFilters != old.savedSmartFilters
        let bindChanged = newSettings.bindInterfaceName != old.bindInterfaceName
        let isVisualOnly = old.isVisualOnlyChange(comparedTo: newSettings)
            && !resetGoals && !categoriesChanged && !smartFiltersChanged && !bindChanged
        settings = newSettings
        if resetGoals {
            handledSeedingGoalIDs.removeAll()
        }
        if categoriesChanged {
            recomputeAggregates(torrents)
        } else if smartFiltersChanged {
            recomputeFilteredTorrents()
        }
        if bindChanged {
            refreshBoundInterfaceStatusIfNeeded(force: true)
        }
        pendingSettingsToPersist = newSettings
        settingsDebounceTask?.cancel()
        settingsDebounceTask = nil
        if isVisualOnly {
            // Coalesce rapid theme/contrast/glass slider drags into a single ordered persistence write.
            settingsDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                self?.settingsDebounceTask = nil
                self?.scheduleSettingsFlush()
            }
        } else {
            scheduleSettingsFlush()
        }
    }

    private func scheduleSettingsFlush() {
        guard settingsFlushTask == nil, pendingSettingsToPersist != nil else { return }
        settingsFlushTask = Task { @MainActor [weak self] in
            while let self, let next = self.pendingSettingsToPersist {
                self.pendingSettingsToPersist = nil
                await self.engine.updateSettings(next)
            }
            self?.settingsFlushTask = nil
        }
    }

    func flushPendingSettingsNow() async {
        settingsDebounceTask?.cancel()
        settingsDebounceTask = nil
        if let active = settingsFlushTask {
            await active.value
        }
        while let next = pendingSettingsToPersist {
            pendingSettingsToPersist = nil
            await engine.updateSettings(next)
        }
    }

    public func copyMagnet(_ snapshot: TorrentSnapshot) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snapshot.magnetURI, forType: .string)
    }

    public func addMagnetFromClipboard() {
        if let text = NSPasteboard.general.string(forType: .string),
           text.lowercased().contains("magnet:?") {
            addMagnet(urlString: text)
        } else {
            showMagnetSheet = true
        }
    }

    public func toggleTurtleMode() {
        var updated = settings
        updated.turtleModeEnabled.toggle()
        applySettings(updated)
    }

    public func generateAISummary(for snapshot: TorrentSnapshot) {
        Task { @MainActor in
            let summary = await SmartIntelligence.summarizeFiles(for: snapshot)
            self.aiSummaryByTorrent[snapshot.id] = summary
        }
    }

    public func openStreamInDefaultPlayer(id: InfoHash, fileIndex: Int) {
        Task { @MainActor in
            guard let pure = engine as? PureSwiftTorrentEngine,
                  let streamURL = await pure.streamURL(for: id, fileIndex: fileIndex) else {
                self.lastError = "Local streaming server is not active."
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(streamURL.absoluteString, forType: .string)
            NSWorkspace.shared.open(streamURL)
        }
    }

    public func streamInApp(id: InfoHash, fileIndex: Int, bundleID: String) {
        Task { @MainActor in
            guard let pure = engine as? PureSwiftTorrentEngine,
                  let streamURL = await pure.streamURL(for: id, fileIndex: fileIndex) else {
                self.lastError = "Local streaming server is not active."
                return
            }
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let config = NSWorkspace.OpenConfiguration()
                _ = try? await NSWorkspace.shared.open([streamURL], withApplicationAt: appURL, configuration: config)
            } else {
                NSWorkspace.shared.open(streamURL)
            }
        }
    }

    public func fileURLAsync(id: InfoHash, fileIndex: Int) async -> URL? {
        await engine.fileURL(id: id, fileIndex: fileIndex)
    }

    public func updateOverride(id: InfoHash, override: TorrentOverride) {
        guard let pure = engine as? PureSwiftTorrentEngine else { return }
        Task { await pure.updateOverride(id: id, override: override) }
    }

    public func moveStorage(id: InfoHash, to newDirectory: URL) {
        guard let pure = engine as? PureSwiftTorrentEngine else { return }
        Task { @MainActor in
            do {
                try await pure.moveStorage(id: id, to: newDirectory)
            } catch {
                self.lastError = "Move storage failed: \(error.localizedDescription)"
            }
        }
    }

    public func replaceTrackers(id: InfoHash, urls: [URL]) {
        guard let pure = engine as? PureSwiftTorrentEngine else { return }
        Task { await pure.replaceTrackers(id: id, urls: urls) }
    }

    public func removeTracker(id: InfoHash, url: URL) {
        guard let pure = engine as? PureSwiftTorrentEngine else { return }
        Task { await pure.removeTracker(id: id, url: url) }
    }

    public func pauseCategory(_ category: String) {
        for t in torrents where t.category == category { pause(t.id) }
    }

    public func resumeCategory(_ category: String) {
        for t in torrents where t.category == category { resume(t.id) }
    }

    public func moveQueue(id: InfoHash, offset: Int) {
        guard let idx = torrents.firstIndex(where: { $0.id == id }) else { return }
        let targetIdx = max(0, min(torrents.count - 1, idx + offset))
        guard targetIdx != idx else { return }
        var reordered = torrents
        let item = reordered.remove(at: idx)
        reordered.insert(item, at: targetIdx)
        for (pos, snap) in reordered.enumerated() {
            var ov = snap.override
            ov.queuePosition = pos
            updateOverride(id: snap.id, override: ov)
        }
    }

    public func refreshDiagnostics() async {
        guard let pure = engine as? PureSwiftTorrentEngine else { return }
        diagnosticsEntries = await pure.diagnosticsEntries()
        bandwidthStats = await pure.currentBandwidthStats()
        dhtNodes = await pure.dhtNodeCount()
        bannedIPCount = await pure.totalBannedHosts()
        crashRecovered = await pure.wasCrashRecovered()
        rssHistory = await pure.rssHistory()
        if let mapped = await pure.portMappingStatus() {
            isPortMapped = true
            portMappingSummary = "\(mapped.protocolName) :\(mapped.externalPort)"
        } else {
            isPortMapped = false
            portMappingSummary = settings.enablePortMapping ? "Unmapped / Local" : "Mapping Off"
        }
    }

    public func clearDiagnostics() {
        guard let pure = engine as? PureSwiftTorrentEngine else { return }
        Task {
            await pure.clearDiagnostics()
            await self.refreshDiagnostics()
        }
    }

    public func pollRSSNow() {
        guard let pure = engine as? PureSwiftTorrentEngine else { return }
        Task {
            await pure.pollRSSNow()
            await self.refreshDiagnostics()
        }
    }

    // MARK: - macOS System Integrations

    private func recordGlobalSpeed() {
        let isZero = (globalDownloadRate == 0 && globalUploadRate == 0)
        // Avoid re-tessellating Swift Charts every tick while completely idle.
        if isZero && lastSpeedWasZero && !globalSpeedHistory.isEmpty {
            return
        }
        let now = Date()
        // Keep ~1 Hz sampling so 60 samples represent a full 60-second chart window even at 4 Hz engine ticks.
        if !globalSpeedHistory.isEmpty && isZero == lastSpeedWasZero && now.timeIntervalSince(lastSpeedSampleAt) < 0.9 {
            return
        }
        lastSpeedSampleAt = now
        lastSpeedWasZero = isZero
        speedSeq += 1
        globalSpeedHistory.append(
            SpeedSample(
                id: speedSeq,
                timestamp: now,
                downloadRate: globalDownloadRate,
                uploadRate: globalUploadRate
            )
        )
        if globalSpeedHistory.count > 60 {
            globalSpeedHistory.removeFirst(globalSpeedHistory.count - 60)
        }
    }

    private func updateSleepAssertion() {
        let shouldPrevent = settings.preventSleepWhileActive && activeDownloadCount > 0
        if shouldPrevent && sleepAssertion == nil {
            sleepAssertion = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .suddenTerminationDisabled],
                reason: "Active BitTorrent downloads in SwiftTor"
            )
        } else if !shouldPrevent, let assertion = sleepAssertion {
            ProcessInfo.processInfo.endActivity(assertion)
            sleepAssertion = nil
        }
    }

    private func updateDockBadge() {
        let count = cachedActiveDownloadCount
        var progressSum = 0.0
        if count > 0 {
            for t in torrents where t.state == .downloading || t.state == .fetchingMetadata {
                progressSum += t.progress
            }
        }
        let avgProgress = count > 0 ? progressSum / Double(count) : 0.0
        let bucket = count > 0 ? Int((avgProgress * 100.0).rounded()) : -1
        // Only redraw the Dock icon & trigger WindowServer IPC when count or integer % changes.
        guard count != lastDockCount || bucket != lastDockProgressBucket else { return }
        lastDockCount = count
        lastDockProgressBucket = bucket

        let tile = NSApplication.shared.dockTile
        tile.badgeLabel = count > 0 ? "\(count)" : nil

        if count > 0 {
            let size = NSSize(width: 128, height: 128)
            let composite = NSImage(size: size)
            composite.lockFocus()
            if let baseIcon = NSApplication.shared.applicationIconImage {
                baseIcon.draw(in: NSRect(origin: .zero, size: size))
            }
            let barRect = NSRect(x: 16, y: 12, width: 96, height: 10)
            NSColor.black.withAlphaComponent(0.65).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 5, yRadius: 5).fill()
            let fillWidth = max(6, barRect.width * min(1.0, max(0.0, avgProgress)))
            let fillRect = NSRect(x: barRect.minX + 1.5, y: barRect.minY + 1.5, width: max(3, fillWidth - 3), height: barRect.height - 3)
            NSColor.systemBlue.setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: 3.5, yRadius: 3.5).fill()
            composite.unlockFocus()
            let iv = NSImageView(frame: NSRect(origin: .zero, size: size))
            iv.image = composite
            tile.contentView = iv
        } else {
            tile.contentView = nil
        }
        tile.display()
    }

    private func requestNotificationPermissionIfNeeded() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        if settings.enableInteractiveNotifications {
            let reveal = UNNotificationAction(identifier: "REVEAL_ACTION", title: "Reveal in Finder", options: [.foreground])
            let play = UNNotificationAction(identifier: "PLAY_ACTION", title: "Open / Play", options: [.foreground])
            let stopSeed = UNNotificationAction(identifier: "STOP_SEED_ACTION", title: "Stop Seeding", options: [])
            let category = UNNotificationCategory(identifier: "SWIFTTOR_COMPLETE", actions: [reveal, play, stopSeed], intentIdentifiers: [])
            center.setNotificationCategories([category])
            let delegate = NotificationActionDelegate { [weak self] actionID, infoHashHex in
                Task { @MainActor in
                    guard let self, let hash = InfoHash(string: infoHashHex),
                          let snap = self.torrents.first(where: { $0.id == hash }) else { return }
                    switch actionID {
                    case "REVEAL_ACTION":
                        self.revealInFinder(snap)
                    case "PLAY_ACTION":
                        if let file = snap.files.first,
                           let url = await self.engine.fileURL(id: hash, fileIndex: file.id) {
                            self.openMediaPreview(url: url, title: file.displayName)
                        }
                    case "STOP_SEED_ACTION":
                        self.pause(hash)
                    default:
                        break
                    }
                }
            }
            self.notificationDelegate = delegate
            center.delegate = delegate
        }
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func sendCompletionNotification(for snap: TorrentSnapshot) {
        if settings.autoExtractArchives {
            let root = snap.rootItemURL
            Task.detached(priority: .utility) { [weak self] in
                let archives = ArchiveExtractor.findArchives(in: root)
                for archive in archives {
                    let res = ArchiveExtractor.extract(archiveURL: archive, to: archive.deletingLastPathComponent())
                    await MainActor.run {
                        self?.lastStatusBanner = res.message
                    }
                }
            }
        }
        guard settings.notifyOnCompletion, Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Download Complete"
        content.body = snap.name
        content.sound = .default
        if settings.enableInteractiveNotifications {
            content.categoryIdentifier = "SWIFTTOR_COMPLETE"
            content.userInfo = ["infoHash": snap.id.hexString]
        }
        let req = UNNotificationRequest(identifier: "complete-\(snap.id.hexString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Updates, Touch ID, Queue Reorder, Bulk Tag & Remote Thin-Client Mode

    public func checkForUpdates() {
        let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        updateCheckMessage = "Checking for updates…"
        Task { @MainActor in
            do {
                let res = try await UpdateChecker.checkLatestRelease(repoOwner: "swifttor", repoName: "SwiftTor", currentVersion: current)
                latestReleaseURL = res.releaseURL
                updateCheckMessage = res.isUpdateAvailable
                    ? "Update available: v\(res.latestVersion) (current v\(res.currentVersion))"
                    : "You're up to date (v\(res.currentVersion))."
            } catch {
                updateCheckMessage = "Could not check updates: \(error.localizedDescription)"
            }
        }
    }

    public func authenticateForSensitiveAction(reason: String) async -> Bool {
        guard settings.requireTouchIDForSecrets else { return true }
        return await DeviceAuthLock.authenticate(reason: reason)
    }

    public func moveQueueIndices(from source: IndexSet, to destination: Int) {
        var list = filteredTorrents
        let moving = source.sorted().compactMap { $0 < list.count ? list[$0] : nil }
        for idx in source.sorted(by: >) where idx < list.count {
            list.remove(at: idx)
        }
        let adjusted = destination - source.filter { $0 < destination }.count
        let clamped = max(0, min(list.count, adjusted))
        list.insert(contentsOf: moving, at: clamped)
        for (pos, snap) in list.enumerated() {
            var ov = snap.override
            ov.queuePosition = pos
            updateOverride(id: snap.id, override: ov)
        }
    }

    public func bulkAssignTag(_ tag: String, ids: Set<InfoHash>) {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        for snap in torrents where ids.contains(snap.id) {
            var ov = snap.override
            if !ov.tags.contains(clean) { ov.tags.append(clean) }
            updateOverride(id: snap.id, override: ov)
        }
    }

    public func startBonjourDiscovery() {
        if bonjourBrowser == nil {
            bonjourBrowser = BonjourDaemonBrowser { [weak self] list in
                self?.discoveredDaemons = list
            }
        }
        isScanningDaemons = true
        bonjourBrowser?.start()
    }

    public func stopBonjourDiscovery() {
        isScanningDaemons = false
        bonjourBrowser?.stop()
    }

    public func toggleRemoteThinClient(_ enabled: Bool) {
        remoteModeEnabled = enabled
        remotePollTask?.cancel()
        remotePollTask = nil
        remoteLastError = nil
        if !enabled {
            remoteConnectionMode = "Idle"
            remoteSelectedID = nil
            remoteSelectedDetail = nil
            return
        }
        let url = settings.remoteDaemonURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            remoteConnectionMode = "Disconnected"
            remoteLastError = "Enter a Daemon URL in Settings → Automation."
            return
        }
        remoteConnectionMode = "Connecting…"
        remotePollTask = Task { @MainActor [weak self] in
            var pollStreak = 0
            while !Task.isCancelled {
                guard let self else { break }
                let baseURL = self.settings.remoteDaemonURL
                let token = self.settings.remoteDaemonToken

                // Try real-time SSE first; fall back seamlessly to 2s polling on error/disconnect.
                if pollStreak == 0 || pollStreak >= 6 {
                    pollStreak = 0
                    do {
                        try await self.remoteDaemonClient.streamEvents(
                            baseURLString: baseURL,
                            token: token,
                            onStatus: { [weak self] status in
                                await MainActor.run {
                                    guard let self else { return }
                                    self.remoteSSETick &+= 1
                                    self.applyRemoteStatus(status, mode: "Live SSE")
                                    if self.remoteSSETick % 2 == 1, self.remoteSelectedID != nil {
                                        self.refreshRemoteSelectedDetail()
                                    }
                                }
                            }
                        )
                        // Stream ended cleanly — retry SSE quickly.
                        continue
                    } catch is CancellationError {
                        break
                    } catch let err as URLError where err.code == .userAuthenticationRequired {
                        self.remoteConnectionMode = "Unauthorized"
                        self.remoteLastError = "Bearer token rejected (HTTP 401)."
                        try? await Task.sleep(for: .seconds(3))
                        continue
                    } catch {
                        self.remoteConnectionMode = "Polling (2s)"
                    }
                }

                do {
                    let status = try await self.remoteDaemonClient.fetchStatus(
                        baseURLString: baseURL,
                        token: token
                    )
                    self.applyRemoteStatus(status, mode: "Polling (2s)")
                    if let sel = self.remoteSelectedID {
                        if let detail = try? await self.remoteDaemonClient.fetchDetail(baseURLString: baseURL, token: token, id: sel) {
                            self.remoteSelectedDetail = detail
                        }
                    }
                    pollStreak += 1
                } catch is CancellationError {
                    break
                } catch let err as URLError where err.code == .userAuthenticationRequired {
                    self.remoteConnectionMode = "Unauthorized"
                    self.remoteLastError = "Bearer token rejected (HTTP 401)."
                } catch {
                    self.remoteConnectionMode = "Disconnected"
                    self.remoteLastError = "Cannot reach \(baseURL)."
                    pollStreak += 1
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func applyRemoteStatus(_ status: RemoteDaemonClient.RemoteStatus, mode: String) {
        remoteEntries = status.torrents
        remoteDownRate = status.globalDownloadRate
        remoteUpRate = status.globalUploadRate
        if let turtle = status.turtleModeEnabled { remoteTurtleMode = turtle }
        if let dl = status.globalDownloadLimitBytesPerSec { remoteGlobalDownLimit = dl }
        if let ul = status.globalUploadLimitBytesPerSec { remoteGlobalUpLimit = ul }
        remoteConnectionMode = mode
        remoteLastError = nil
        if let sel = remoteSelectedID, !status.torrents.contains(where: { $0.id == sel }) {
            remoteSelectedID = nil
            remoteSelectedDetail = nil
        }
    }

    public func selectRemoteTorrent(_ id: String?) {
        remoteSelectedID = id
        guard id != nil else {
            remoteSelectedDetail = nil
            return
        }
        refreshRemoteSelectedDetail()
    }

    public func refreshRemoteSelectedDetail() {
        guard remoteModeEnabled, let id = remoteSelectedID else { return }
        let baseURL = settings.remoteDaemonURL
        let token = settings.remoteDaemonToken
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let detail = try? await self.remoteDaemonClient.fetchDetail(baseURLString: baseURL, token: token, id: id) {
                if self.remoteSelectedID == id {
                    self.remoteSelectedDetail = detail
                }
            }
        }
    }

    public func sendRemoteAction(path: String, body: [String: String]? = nil) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.remoteDaemonClient.postAction(
                baseURLString: self.settings.remoteDaemonURL,
                token: self.settings.remoteDaemonToken,
                path: path,
                body: body
            )
            if ok {
                self.refreshRemoteSelectedDetail()
            } else {
                self.remoteLastError = "Remote action failed: \(path)"
            }
        }
    }

    public func sendRemoteJSON(path: String, bodyData: Data?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.remoteDaemonClient.postJSON(
                baseURLString: self.settings.remoteDaemonURL,
                token: self.settings.remoteDaemonToken,
                path: path,
                bodyData: bodyData
            )
            if ok {
                self.refreshRemoteSelectedDetail()
            } else {
                self.remoteLastError = "Remote update failed: \(path)"
            }
        }
    }

    public func sendRemoteRemove(id: String, deleteFiles: Bool) {
        let body = try? JSONSerialization.data(withJSONObject: ["deleteFiles": deleteFiles])
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.remoteDaemonClient.postJSON(
                baseURLString: self.settings.remoteDaemonURL,
                token: self.settings.remoteDaemonToken,
                path: "/api/v1/torrents/\(id)/remove",
                bodyData: body
            )
            if ok, self.remoteSelectedID == id {
                self.remoteSelectedID = nil
                self.remoteSelectedDetail = nil
            } else if !ok {
                self.remoteLastError = "Failed to remove remote torrent."
            }
        }
    }

    public func sendRemoteTorrentUpload(url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            lastStatusBanner = "Could not read \(url.lastPathComponent)."
            return
        }
        let filename = url.lastPathComponent
        let baseURL = settings.remoteDaemonURL
        let token = settings.remoteDaemonToken
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.remoteDaemonClient.uploadTorrent(
                baseURLString: baseURL,
                token: token,
                fileData: data,
                filename: filename
            )
            self.lastStatusBanner = ok ? "Uploaded \(filename) to remote daemon." : "Upload failed for \(filename)."
            if !ok { self.remoteLastError = "Upload failed for \(filename)." }
        }
    }

    public func setRemoteGlobalLimits(downKBps: Int64, upKBps: Int64) {
        let payload: [String: Int64] = [
            "downloadLimitBytesPerSec": max(0, downKBps) * 1024,
            "uploadLimitBytesPerSec": max(0, upKBps) * 1024
        ]
        sendRemoteJSON(path: "/api/v1/limits", bodyData: try? JSONSerialization.data(withJSONObject: payload))
    }

    public func pullRemoteGlassConfig() {
        let baseURL = settings.remoteDaemonURL
        let token = settings.remoteDaemonToken
        guard !baseURL.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let remoteGlass = try await self.remoteDaemonClient.fetchGlassConfig(baseURLString: baseURL, token: token)
                var updated = self.settings
                updated.liquidGlass = remoteGlass
                self.applySettings(updated)
                self.lastStatusBanner = "Pulled Liquid Glass settings from daemon."
            } catch {
                self.remoteLastError = "Could not pull Liquid Glass settings."
            }
        }
    }

    public func pushRemoteGlassConfig() {
        let baseURL = settings.remoteDaemonURL
        let token = settings.remoteDaemonToken
        let glass = settings.liquidGlass
        guard !baseURL.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let ok = await self.remoteDaemonClient.pushGlassConfig(baseURLString: baseURL, token: token, config: glass)
            self.lastStatusBanner = ok ? "Pushed Liquid Glass settings to daemon." : "Could not push Liquid Glass settings."
        }
    }

    // MARK: - Roadmap A–G Actions

    public func refreshExternalIP() async {
        externalIPv4 = await externalIPResolver.resolve()
    }

    public func startSessionTimer(minutes: Int, quitWhenDone: Bool = true) {
        shutdownTimerTask?.cancel()
        let clamped = max(1, minutes)
        sessionShutdownDeadline = Date().addingTimeInterval(TimeInterval(clamped * 60))
        shutdownTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(clamped * 60))
            guard !Task.isCancelled, let self else { return }
            self.sessionShutdownDeadline = nil
            self.pauseAll()
            if quitWhenDone {
                NSApp.terminate(nil)
            }
        }
    }

    public func cancelSessionTimer() {
        shutdownTimerTask?.cancel()
        shutdownTimerTask = nil
        sessionShutdownDeadline = nil
    }

    public func fetchPublicTrackers() {
        guard let url = URL(string: settings.trackerListURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            lastStatusBanner = "Invalid tracker list URL."
            return
        }
        Task { @MainActor in
            do {
                let fetched = try await TrackerListFetcher.fetch(from: url)
                let merged = Array(Set(settings.defaultTrackers + fetched.map(\.absoluteString))).sorted()
                var updated = settings
                updated.defaultTrackers = merged
                applySettings(updated)
                lastStatusBanner = "Fetched \(fetched.count) tracker(s); \(merged.count) total defaults."
            } catch {
                lastStatusBanner = "Tracker fetch failed: \(error.localizedDescription)"
            }
        }
    }

    public func searchIndexers(query: String) {
        Task { @MainActor in
            do {
                indexerResults = try await ProwlarrClient.search(
                    baseURLString: settings.prowlarrURL,
                    apiKey: settings.prowlarrAPIKey,
                    query: query
                )
                lastStatusBanner = "Found \(indexerResults.count) result(s)."
            } catch {
                lastStatusBanner = error.localizedDescription
            }
        }
    }

    public func enqueueDirectDownload(urlString: String) {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https", "ftp"].contains(scheme) else {
            lastStatusBanner = "Enter a valid HTTP, HTTPS, or FTP URL."
            return
        }
        let dest = settings.defaultDownloadDirectory
        Task { [weak self] in
            guard let self else { return }
            await self.directDownloadManager.enqueue(url: url, destinationDirectory: dest) { [weak self] list in
                Task { @MainActor in self?.directDownloads = list }
            }
        }
    }

    public func checkCloudDebrid(infoHashHex: String) {
        Task { @MainActor in
            let status = await CloudDebridClient.checkInstantCache(
                provider: settings.debridProvider,
                apiKey: settings.debridAPIKey,
                infoHashHex: infoHashHex
            )
            lastDebridStatus = status
            lastStatusBanner = status.message
        }
    }

    public func extractArchivesNow(for torrent: TorrentSnapshot) {
        let root = torrent.rootItemURL
        Task.detached(priority: .utility) { [weak self] in
            let archives = ArchiveExtractor.findArchives(in: root)
            if archives.isEmpty {
                await MainActor.run { self?.lastStatusBanner = "No supported archives found in \(torrent.name)." }
                return
            }
            let results = archives.map { ArchiveExtractor.extract(archiveURL: $0, to: $0.deletingLastPathComponent()) }
            let ok = results.filter(\.succeeded).count
            await MainActor.run {
                self?.lastStatusBanner = "Extracted \(ok)/\(results.count) archive(s). \(results.first?.message ?? "")"
            }
        }
    }

    public func crossSeedFromTorrentFile(at url: URL) {
        do {
            let data = try Data(contentsOf: url)
            let meta = try TorrentMetadata.decode(from: data)
            guard let match = CrossSeedMatcher.findMatch(for: meta, in: torrents) else {
                lastStatusBanner = "No matching completed files found in library for cross-seed."
                return
            }
            let cloned = CrossSeedMatcher.materializeClones(
                match: match,
                metadata: meta,
                destinationDirectory: settings.defaultDownloadDirectory
            )
            lastStatusBanner = "Cross-seed matched '\(match.sourceName)': cloned \(cloned) file(s) with APFS copy-on-write."
            presentImportSheet(for: url)
        } catch {
            lastStatusBanner = "Cross-seed failed: \(error.localizedDescription)"
        }
    }

    public func exportConfigJSON() -> Data? {
        try? ConfigSerializer.exportJSON(settings)
    }

    public func exportConfigYAML() -> String? {
        try? ConfigSerializer.exportYAML(settings)
    }

    public func importConfigJSON(_ data: Data) {
        do {
            let decoded = try ConfigSerializer.importJSON(EngineSettings.self, from: data)
            applySettings(decoded)
            lastStatusBanner = "Imported declarative configuration."
        } catch {
            lastStatusBanner = "Config import failed: \(error.localizedDescription)"
        }
    }

    public func syncSettingsToICloud() {
        let ok = CloudSyncManager.pushSettings(settings)
        lastStatusBanner = ok ? "Synced settings to iCloud." : "iCloud unavailable (requires signed iCloud entitlement)."
    }

    public func pullSettingsFromICloud() {
        if let pulled = CloudSyncManager.pullSettings() {
            applySettings(pulled)
            lastStatusBanner = "Pulled settings from iCloud."
        } else {
            lastStatusBanner = "No iCloud settings found (or iCloud entitlement not enabled)."
        }
    }

    public func bulkPause(ids: Set<InfoHash>) {
        for id in ids { pause(id) }
    }

    public func bulkResume(ids: Set<InfoHash>) {
        for id in ids { resume(id) }
    }

    public func bulkRemove(ids: Set<InfoHash>, deleteFiles: Bool) {
        for id in ids { remove(id, deleteFiles: deleteFiles) }
    }

    public func bulkReplaceTrackers(ids: Set<InfoHash>, find: String, replaceWith: String) {
        let needle = find.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return }
        for snap in torrents where ids.contains(snap.id) {
            let updated = snap.trackers.compactMap { tr -> URL? in
                let raw = tr.url.absoluteString
                let next = raw.replacingOccurrences(of: needle, with: replaceWith).trimmingCharacters(in: .whitespacesAndNewlines)
                return URL(string: next)
            }
            if !updated.isEmpty {
                replaceTrackers(id: snap.id, urls: updated)
            }
        }
        lastStatusBanner = "Updated trackers across \(ids.count) torrent(s)."
    }

    public func bulkAddTracker(ids: Set<InfoHash>, urlString: String) {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        for snap in torrents where ids.contains(snap.id) {
            var list = snap.trackers.map(\.url)
            if !list.contains(url) {
                list.append(url)
                replaceTrackers(id: snap.id, urls: list)
            }
        }
        lastStatusBanner = "Added tracker to \(ids.count) torrent(s)."
    }

    public func bulkRemoveTracker(ids: Set<InfoHash>, urlString: String) {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
        for snap in torrents where ids.contains(snap.id) {
            removeTracker(id: snap.id, url: url)
        }
        lastStatusBanner = "Removed tracker from \(ids.count) torrent(s)."
    }

    public func runNetworkSelfCheck() {
        isRunningNetworkCheck = true
        let bound = settings.bindInterfaceName
        let port = settings.listenPort
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningNetworkCheck = false }
            let ip = await self.externalIPResolver.resolve()
            self.externalIPv4 = ip
            let ifaces = NetworkInterfaceHelper.availableInterfaces()
            let boundNote: String
            if let bound, !bound.isEmpty {
                let alive = ifaces.contains { $0.name == bound }
                boundNote = alive ? "Kill-switch \(bound) UP" : "Kill-switch \(bound) MISSING (blocked)"
            } else {
                boundNote = "Any interface (no kill-switch)"
            }
            let portNote: String
            if self.isPortMapped {
                portNote = "Port \(port) mapped (\(self.portMappingSummary))"
            } else {
                portNote = "Port \(port) unmapped locally (verify router forward)"
            }
            self.networkSelfCheckSummary = "External IP: \(ip ?? "Unavailable") • \(boundNote) • \(portNote)"
        }
    }

    public func saveDaemonProfile(name: String) {
        let url = settings.remoteDaemonURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? url : name.trimmingCharacters(in: .whitespacesAndNewlines)
        var s = settings
        if let idx = s.remoteDaemonProfiles.firstIndex(where: { $0.urlString == url }) {
            s.remoteDaemonProfiles[idx].name = cleanName
            s.remoteDaemonProfiles[idx].hasToken = !s.remoteDaemonToken.isEmpty
        } else {
            s.remoteDaemonProfiles.append(RemoteDaemonProfile(name: cleanName, urlString: url, hasToken: !s.remoteDaemonToken.isEmpty))
        }
        applySettings(s)
        lastStatusBanner = "Saved daemon profile \"\(cleanName)\"."
    }

    public func deleteDaemonProfile(id: UUID) {
        var s = settings
        s.remoteDaemonProfiles.removeAll { $0.id == id }
        applySettings(s)
    }

    public func exportLiquidGlassJSON() -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(settings.liquidGlass)
    }

    public func importLiquidGlassJSON(_ data: Data) -> Bool {
        guard let decoded = try? jsonDecoder.decode(LiquidGlassConfig.self, from: data) else {
            lastStatusBanner = "Invalid Liquid Glass JSON preset."
            return false
        }
        var s = settings
        s.liquidGlass = decoded
        applySettings(s)
        lastStatusBanner = "Imported Liquid Glass theme preset."
        return true
    }

    public func refreshSettingsBackups() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let pure = self.engine as? PureSwiftTorrentEngine {
                self.settingsBackups = await pure.listSettingsBackups()
            } else {
                let store = ResumeStore()
                self.settingsBackups = await store.listSettingsBackups()
            }
        }
    }

    public func restoreSettingsBackup(url: URL) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let restored: EngineSettings?
            if let pure = self.engine as? PureSwiftTorrentEngine {
                restored = await pure.restoreSettingsBackup(url: url)
            } else {
                let store = ResumeStore()
                restored = await store.restoreSettingsBackup(url: url)
            }
            if let restored {
                self.settingsDebounceTask?.cancel()
                self.settingsDebounceTask = nil
                self.pendingSettingsToPersist = nil
                self.settings = restored
                self.recomputeAggregates(self.torrents)
                self.refreshBoundInterfaceStatusIfNeeded(force: true)
                self.lastStatusBanner = "Restored settings backup \(url.lastPathComponent)."
                self.refreshSettingsBackups()
            } else {
                self.lastStatusBanner = "Failed to restore settings backup."
            }
        }
    }

    public func exportSupportBundle(to destination: URL) {
        struct LogLine: Encodable {
            let timestamp: Date
            let level: String
            let category: String
            let message: String
        }
        struct SupportBundle: Encodable {
            let exportedAt: Date
            let buildTarget: String
            let stats: BandwidthStats
            let dhtNodes: Int
            let bannedIPs: Int
            let portMapping: String
            let settingsRedacted: EngineSettings
            let recentLogs: [LogLine]
        }
        let lines = diagnosticsEntries.prefix(200).map {
            LogLine(timestamp: $0.timestamp, level: $0.level.label, category: $0.category.rawValue, message: $0.message)
        }
        let bundle = SupportBundle(
            exportedAt: Date(),
            buildTarget: Bundle.main.infoDictionary?["LSMinimumSystemVersion"] as? String ?? "unknown",
            stats: bandwidthStats,
            dhtNodes: dhtNodes,
            bannedIPs: bannedIPCount,
            portMapping: portMappingSummary,
            settingsRedacted: MacKeychain.redactedCopy(of: settings),
            recentLogs: lines
        )
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(bundle) {
            do {
                try data.write(to: destination, options: .atomic)
                lastStatusBanner = "Exported redacted support bundle."
            } catch {
                lastStatusBanner = "Support bundle export failed: \(error.localizedDescription)"
            }
        }
    }

    public func openMediaPreview(url: URL, title: String) {
        previewMediaTitle = title
        previewMediaURL = url
    }

    private static let sharedAppGroupID = "group.com.swifttor.shared"

    private func refreshBoundInterfaceStatusIfNeeded(force: Bool) {
        guard let bound = settings.bindInterfaceName, !bound.isEmpty else {
            if !isBoundInterfaceActive { isBoundInterfaceActive = true }
            return
        }
        let now = Date()
        guard force || now.timeIntervalSince(lastBoundInterfaceCheckedAt) >= 3.0 else { return }
        lastBoundInterfaceCheckedAt = now
        let active = NetworkInterfaceHelper.isInterfaceActive(bound)
        if active != isBoundInterfaceActive {
            isBoundInterfaceActive = active
        }
    }

    private func writeFinderBadges(_ snaps: [TorrentSnapshot]) {
        enforceMonthlyQuotaAndSeedingGoals(snaps)

        var badgeHasher = Hasher()
        for s in snaps {
            badgeHasher.combine(s.id)
            badgeHasher.combine(s.state)
            badgeHasher.combine(s.destinationURL.path)
            badgeHasher.combine(s.name)
        }
        let badgeDigest = badgeHasher.finalize()
        let topName = snaps.first?.name ?? "Idle"
        var widgetHasher = Hasher()
        widgetHasher.combine(globalDownloadRate)
        widgetHasher.combine(globalUploadRate)
        widgetHasher.combine(activeDownloadCount)
        widgetHasher.combine(settings.turtleModeEnabled)
        widgetHasher.combine(topName)
        let widgetDigest = widgetHasher.finalize()

        var badgeDataToWrite: Data? = nil
        if badgeDigest != lastBadgeDigest || lastBadgeJSON.isEmpty {
            lastBadgeDigest = badgeDigest
            var map: [String: String] = [:]
            map.reserveCapacity(snaps.count)
            for s in snaps {
                let badge: String = switch s.state {
                case .downloading, .fetchingMetadata, .checking: "downloading"
                case .seeding, .completed: "seeding"
                case .paused, .error: "paused"
                }
                map[s.rootItemURL.standardizedFileURL.path] = badge
            }
            let badgeData = (try? jsonEncoder.encode(map)) ?? Data()
            if !badgeData.isEmpty && badgeData != lastBadgeJSON {
                lastBadgeJSON = badgeData
                badgeDataToWrite = badgeData
            }
        }

        var widgetDataToWrite: Data? = nil
        if widgetDigest != lastWidgetDigest || lastWidgetJSON.isEmpty {
            lastWidgetDigest = widgetDigest
            let widgetPayload: [String: Any] = [
                "downloadRate": globalDownloadRate,
                "uploadRate": globalUploadRate,
                "activeCount": activeDownloadCount,
                "turtleEnabled": settings.turtleModeEnabled,
                "topTorrentName": topName
            ]
            let wData = (try? JSONSerialization.data(withJSONObject: widgetPayload)) ?? Data()
            if !wData.isEmpty && wData != lastWidgetJSON {
                lastWidgetJSON = wData
                widgetDataToWrite = wData
            }
        }

        let restKey = "\(settings.restAPIPort)|\(settings.restUseTLS)|\(settings.restAPIToken)"
        if restKey != lastSyncedRESTPrefs {
            lastSyncedRESTPrefs = restKey
            if let defaults = UserDefaults(suiteName: Self.sharedAppGroupID) {
                defaults.set(Int(settings.restAPIPort), forKey: "restPort")
                defaults.set(settings.restUseTLS, forKey: "restUseTLS")
                defaults.set(settings.restAPIToken, forKey: "restToken")
            }
        }

        // Offload atomic file I/O off @MainActor; skip completely when payloads are unchanged.
        guard badgeDataToWrite != nil || widgetDataToWrite != nil else { return }
        let badgeOut = badgeDataToWrite
        let widgetOut = widgetDataToWrite
        let appGroupID = Self.sharedAppGroupID
        Task.detached(priority: .utility) {
            var targetDirs: [URL] = []
            if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                targetDirs.append(appSupport.appendingPathComponent("SwiftTor", isDirectory: true))
            }
            if let groupDir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
                targetDirs.append(groupDir)
            }
            for dir in targetDirs {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if let badgeOut {
                    try? badgeOut.write(to: dir.appendingPathComponent("finder-badges.json"), options: .atomic)
                }
                if let widgetOut {
                    try? widgetOut.write(to: dir.appendingPathComponent("widget-status.json"), options: .atomic)
                }
            }
        }
    }

    private func enforceMonthlyQuotaAndSeedingGoals(_ snaps: [TorrentSnapshot]) {
        // Monthly data-cap auto-pause
        if settings.monthlyQuotaGB > 0 {
            let capBytes = Int64(settings.monthlyQuotaGB) * 1_073_741_824
            let used = bandwidthStats.monthlyDownloaded + bandwidthStats.monthlyUploaded
            let key = "\(bandwidthStats.lastMonthKey)-\(settings.monthlyQuotaGB)"
            if used >= capBytes, triggeredQuotaMonthKey != key {
                triggeredQuotaMonthKey = key
                pauseAll()
                lastStatusBanner = "Monthly quota reached (\(settings.monthlyQuotaGB) GB) — paused all transfers."
            }
        } else {
            triggeredQuotaMonthKey = ""
        }

        // Non-pause seeding goal actions
        let liveIDs = Set(snaps.map(\.id))
        handledSeedingGoalIDs.formIntersection(liveIDs)
        let action = settings.seedingGoalAction
        guard action != .pause else { return }
        for s in snaps where s.state == .seeding && !handledSeedingGoalIDs.contains(s.id) {
            var hit = false
            if let targetRatio = settings.stopSeedingAtRatio, targetRatio > 0, s.shareRatio >= targetRatio {
                hit = true
            }
            if let maxMin = settings.stopSeedingAfterMinutes, maxMin > 0, let completedAt = s.completedAt,
               Date().timeIntervalSince(completedAt) >= TimeInterval(maxMin * 60) {
                hit = true
            }
            guard hit else { continue }
            handledSeedingGoalIDs.insert(s.id)
            switch action {
            case .pause:
                pause(s.id)
            case .removeKeepFiles:
                remove(s.id, deleteFiles: false)
                lastStatusBanner = "Seeding goal met — removed \(s.name) (kept files)."
            case .tagCompleted:
                var ov = s.override
                if !ov.tags.contains("seeded") { ov.tags.append("seeded") }
                updateOverride(id: s.id, override: ov)
                pause(s.id)
                lastStatusBanner = "Seeding goal met — tagged \"seeded\" & paused \(s.name)."
            case .moveToArchive:
                let arch = settings.archiveDirectoryPath.trimmingCharacters(in: .whitespacesAndNewlines)
                let id = s.id
                let name = s.name
                if !arch.isEmpty, let pure = engine as? PureSwiftTorrentEngine {
                    Task { @MainActor [weak self] in
                        do {
                            try await pure.moveStorage(id: id, to: URL(fileURLWithPath: arch, isDirectory: true))
                        } catch {
                            self?.lastError = "Archive move failed: \(error.localizedDescription)"
                        }
                        await pure.pause(id: id)
                        self?.lastStatusBanner = "Seeding goal met — archived & paused \(name)."
                    }
                } else {
                    pause(id)
                    lastStatusBanner = "Seeding goal met — paused \(name)."
                }
            }
        }
    }
}

/// Bridges `UNUserNotificationCenterDelegate` action clicks (`Reveal`, `Play`, `Stop Seeding`).
private final class NotificationActionDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let handler: @Sendable (String, String) -> Void

    init(handler: @escaping @Sendable (String, String) -> Void) {
        self.handler = handler
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let infoHash = (response.notification.request.content.userInfo["infoHash"] as? String) ?? ""
        handler(response.actionIdentifier, infoHash)
        completionHandler()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
