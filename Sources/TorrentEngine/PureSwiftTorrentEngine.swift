import Foundation
import TorrentCore
import TorrentNetwork

/// Thread-safe snapshot box so running sessions always observe live settings and listen port.
private final class EngineRuntimeConfig: @unchecked Sendable {
    private let lock = NSLock()
    private var _settings: EngineSettings
    private var _listenPort: UInt16 = 0
    private var _blocklist: IPBlocklist = IPBlocklist()

    init(settings: EngineSettings) {
        self._settings = settings
    }

    var settings: EngineSettings {
        get { lock.lock(); defer { lock.unlock() }; return _settings }
        set { lock.lock(); defer { lock.unlock() }; _settings = newValue }
    }

    var listenPort: UInt16 {
        get { lock.lock(); defer { lock.unlock() }; return _listenPort }
        set { lock.lock(); defer { lock.unlock() }; _listenPort = newValue }
    }

    func isBlocked(_ host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return _blocklist.isBlocked(host)
    }

    func setBlocklist(_ list: IPBlocklist) {
        lock.lock(); defer { lock.unlock() }
        _blocklist = list
    }

    var blocklistCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _blocklist.count
    }
}

/// Default pure Swift 6 implementation of `TorrentEngineProtocol`.
public actor PureSwiftTorrentEngine: TorrentEngineProtocol {
    public let peerID: Data
    private let resumeStore: ResumeStore
    private let dht = DHTClient()
    private let lsd = LSDService()
    private let listener = PeerListener()
    private let globalDownloadLimiter = TokenBucketLimiter()
    private let globalUploadLimiter = TokenBucketLimiter()
    private let portMapper = PortMapper()
    private let watchFolderMonitor = WatchFolderMonitor()
    private let powerMonitor = PowerMonitor()
    private let rssManager = RSSManager()
    private let utpMultiplexer = UTPMultiplexer()
    public let activityLog = ActivityLog()
    public let statsStore: StatsStore
    public let streamingServer = LocalStreamingServer()
    public let restServer = LocalRESTServer()
    private let runtimeConfig: EngineRuntimeConfig

    private var settings: EngineSettings
    private var isLowPowerMode = false
    private var isOnBattery = false
    private var lastReportedDownByID: [InfoHash: Int64] = [:]
    private var lastReportedUpByID: [InfoHash: Int64] = [:]
    private var lastIdleSnapshotCount: Int = -1
    private var lastIdleStateDigest: Int = 0
    private var lastZeroRateRecorded: Bool = false
    private var lastPublishedSnapshots: [InfoHash: TorrentSnapshot] = [:]
    private var rssMatchedHistory: [RSSFeedItem] = []
    private var statsTickCounter: Int = 0
    private var sessions: [InfoHash: TorrentSession] = [:]
    private var listenPort: UInt16 = 0
    private var started = false
    private var publisherTask: Task<Void, Never>?
    private var continuations: [UUID: AsyncStream<[TorrentSnapshot]>.Continuation] = [:]
    private var completionHandler: (@Sendable (TorrentSnapshot) -> Void)?
    private var settingsChangeHandler: (@Sendable (EngineSettings) -> Void)?
    private var restErrorHandler: (@Sendable (String) -> Void)?

    public init(
        resumeDirectory: URL? = nil,
        initialSettings: EngineSettings? = nil,
        enableBackgroundDiscovery: Bool = true,
        onCompletion: (@Sendable (TorrentSnapshot) -> Void)? = nil
    ) {
        self.peerID = PeerID.generate()
        self.resumeStore = ResumeStore(baseDirectory: resumeDirectory)
        self.statsStore = StatsStore(baseDirectory: resumeDirectory)
        let resolved = initialSettings ?? EngineSettings()
        self.settings = resolved
        self.runtimeConfig = EngineRuntimeConfig(settings: resolved)
        self.enableBackgroundDiscovery = enableBackgroundDiscovery
        self.completionHandler = onCompletion
    }

    private let enableBackgroundDiscovery: Bool

    public func setCompletionHandler(_ handler: (@Sendable (TorrentSnapshot) -> Void)?) {
        self.completionHandler = handler
    }

    public func setSettingsChangeHandler(_ handler: (@Sendable (EngineSettings) -> Void)?) {
        self.settingsChangeHandler = handler
    }

    public func setRESTErrorHandler(_ handler: (@Sendable (String) -> Void)?) {
        self.restErrorHandler = handler
    }

    public func boundListenPort() -> UInt16 {
        listenPort
    }

    public func start() async {
        guard !started else { return }
        started = true

        let loadedSettings = await resumeStore.loadSettings()
        settings = loadedSettings
        runtimeConfig.settings = loadedSettings
        _ = await statsStore.loadOnLaunch()
        if await statsStore.recoveredFromUncleanExit {
            await activityLog.log(.warning, category: .engine, "Recovered from an unclean previous shutdown.")
        }
        await applyEffectiveRateLimits()
        reloadBlocklistIfConfigured()

        // Bind TCP listener (<1 ms) BEFORE restoring sessions so initial announces carry the real listenPort.
        let port = try? await listener.start(preferredPort: settings.listenPort) { [weak self] conn in
            Task { await self?.routeIncomingPeer(conn) }
        }
        if let port {
            await recordBoundPort(port, fallback: false)
        } else if let fallback = try? await listener.start(preferredPort: 0, onConnection: { [weak self] conn in
            Task { await self?.routeIncomingPeer(conn) }
        }) {
            await recordBoundPort(fallback, fallback: true)
        } else {
            await activityLog.log(.error, category: .network, "Failed to bind incoming TCP listener on port \(settings.listenPort) or fallback port")
        }

        // Restore persisted sessions FIRST so the UI displays torrents instantaneously on launch.
        let saved = await resumeStore.loadAll()
        for (record, torrentData) in saved {
            await restoreSession(record: record, torrentData: torrentData)
        }
        await publishSnapshots(force: true)

        // Start UPnP/NAT-PMP + secondary discovery/servers concurrently (non-blocking startup).
        if shouldMapPort() {
            let p = listenPort
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                let res = await self.portMapper.mapTCPPort(internalPort: p)
                if let res {
                    await self.activityLog.log(.info, category: .network, "Port mapped via \(res.protocolName): ext \(res.externalPort) → int \(res.internalPort)")
                } else {
                    await self.activityLog.log(.warning, category: .network, "UPnP/NAT-PMP port mapping unavailable on this router")
                }
            }
        }

        if enableBackgroundDiscovery {
            let current = settings
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                await withTaskGroup(of: Void.self) { group in
                    if current.enableDHT {
                        group.addTask {
                            await self.dht.start(port: 0)
                            await self.activityLog.log(.info, category: .dht, "DHT bootstrap started")
                        }
                    }
                    if current.enableLSD {
                        group.addTask { [weak self] in
                            guard let self else { return }
                            await self.lsd.start { [weak self] hash, endpoint in
                                Task { await self?.routeDiscoveredPeer(hash: hash, endpoint: endpoint, source: "LSD") }
                            }
                        }
                    }
                    if current.enableUTP {
                        group.addTask {
                            let utpPort = await self.utpMultiplexer.start(port: 0) { _, _ in }
                            await self.activityLog.log(.info, category: .network, "uTP UDP multiplexer listening on port \(utpPort)")
                        }
                    }
                    group.addTask { await self.configureWatchFolder() }
                    group.addTask { await self.configureRSS() }
                    group.addTask { [weak self] in
                        guard let self else { return }
                        await self.powerMonitor.start { [weak self] lowPower, onBattery in
                            Task { await self?.handlePowerStateChange(lowPower: lowPower, onBattery: onBattery) }
                        }
                    }
                    group.addTask { [weak self] in
                        guard let self else { return }
                        _ = try? await self.streamingServer.start { [weak self] hash, idx in
                            await self?.fileURL(id: hash, fileIndex: idx)
                        }
                    }
                    group.addTask { await self.configureRESTAPI() }
                }
            }
        }

        // Adaptive snapshot publisher: 4 Hz when active, 1 Hz (skipping identical batches) when idle.
        publisherTask = Task { [weak self] in
            while !Task.isCancelled {
                let delayMs = await self?.recommendedSnapshotIntervalMs() ?? 1000
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { break }
                await self?.publishSnapshots(force: false)
            }
        }
    }

    private func recordBoundPort(_ port: UInt16, fallback: Bool) async {
        self.listenPort = port
        self.runtimeConfig.listenPort = port
        if fallback {
            await activityLog.log(.warning, category: .network, "Preferred port busy; bound fallback TCP port \(port)")
        } else {
            await activityLog.log(.info, category: .network, "Listening for incoming TCP peers on port \(port)")
        }
    }

    private func shouldMapPort() -> Bool {
        enableBackgroundDiscovery && settings.enablePortMapping && listenPort > 0
    }

    private func recommendedSnapshotIntervalMs() -> Int {
        guard !continuations.isEmpty else { return 1000 }
        if sessions.isEmpty { return 1000 }
        return sessions.count > 20 ? 500 : 250
    }

    public func stop() async {
        started = false
        publisherTask?.cancel()
        publisherTask = nil
        await dht.stop()
        await lsd.stop()
        await utpMultiplexer.stop()
        await rssManager.stop()
        await portMapper.unmap()
        await watchFolderMonitor.stop()
        await powerMonitor.stop()
        await streamingServer.stop()
        await restServer.stop()
        await listener.stop()
        await statsStore.markCleanShutdown()
        let all = Array(sessions.values)
        for session in all {
            await session.stop()
        }
        for cont in continuations.values {
            cont.finish()
        }
        continuations.removeAll()
        lastPublishedSnapshots.removeAll()
        lastReportedDownByID.removeAll()
        lastReportedUpByID.removeAll()
    }

    nonisolated public func snapshotStream() -> AsyncStream<[TorrentSnapshot]> {
        let id = UUID()
        return AsyncStream { continuation in
            Task { [weak self] in
                await self?.registerContinuation(id: id, continuation: continuation)
            }
            continuation.onTermination = { [weak self] _ in
                Task { [weak self] in
                    await self?.removeContinuation(id: id)
                }
            }
        }
    }

    public func currentSettings() async -> EngineSettings {
        settings
    }

    public func updateSettings(_ newSettings: EngineSettings) async {
        let old = settings
        guard newSettings != old else { return }
        settings = newSettings
        runtimeConfig.settings = newSettings
        await resumeStore.saveSettings(newSettings)
        await applyChangedEngineSideEffects(from: old, to: newSettings)
    }

    func listSettingsBackups() async -> [URL] {
        await resumeStore.listSettingsBackups()
    }

    func restoreSettingsBackup(url: URL) async -> EngineSettings? {
        guard let restored = await resumeStore.restoreSettingsBackup(url: url) else { return nil }
        let old = settings
        settings = restored
        runtimeConfig.settings = restored
        await applyChangedEngineSideEffects(from: old, to: restored)
        return restored
    }

    private func applyChangedEngineSideEffects(from old: EngineSettings, to newSettings: EngineSettings) async {
        if newSettings.requiresRateLimitUpdate(comparedTo: old) {
            await applyEffectiveRateLimits()
        }
        if newSettings.blocklistURL != old.blocklistURL {
            reloadBlocklistIfConfigured()
        }
        if newSettings.enforceBEP42 != old.enforceBEP42 {
            await dht.setEnforceBEP42(newSettings.enforceBEP42)
        }

        if enableBackgroundDiscovery {
            if newSettings.enablePortMapping != old.enablePortMapping {
                if newSettings.enablePortMapping && listenPort > 0 {
                    let p = listenPort
                    Task.detached(priority: .utility) { [weak self] in
                        guard let self else { return }
                        if let res = await self.portMapper.mapTCPPort(internalPort: p) {
                            await self.activityLog.log(.info, category: .network, "Port mapped via \(res.protocolName): ext \(res.externalPort) → int \(res.internalPort)")
                        } else {
                            await self.activityLog.log(.warning, category: .network, "UPnP/NAT-PMP port mapping unavailable on this router")
                        }
                    }
                } else if !newSettings.enablePortMapping {
                    await portMapper.unmap()
                }
            }

            if newSettings.enableDHT && !old.enableDHT {
                await dht.start(port: 0)
            } else if !newSettings.enableDHT && old.enableDHT {
                await dht.stop()
            }

            if newSettings.enableLSD && !old.enableLSD {
                await lsd.start { [weak self] hash, endpoint in
                    Task { await self?.routeDiscoveredPeer(hash: hash, endpoint: endpoint, source: "LSD") }
                }
            } else if !newSettings.enableLSD && old.enableLSD {
                await lsd.stop()
            }

            if newSettings.watchFolderURL?.standardizedFileURL != old.watchFolderURL?.standardizedFileURL {
                await configureWatchFolder()
            }
            if newSettings.rssPollingEnabled != old.rssPollingEnabled || newSettings.rssRules != old.rssRules {
                await configureRSS()
            }
            if newSettings.enableUTP && !old.enableUTP {
                let p = await utpMultiplexer.start(port: 0) { _, _ in }
                await activityLog.log(.info, category: .network, "uTP UDP multiplexer listening on port \(p)")
            } else if !newSettings.enableUTP && old.enableUTP {
                await utpMultiplexer.stop()
            }
            if newSettings.enableRestAPI != old.enableRestAPI
                || newSettings.restAPIPort != old.restAPIPort
                || newSettings.restAPIToken != old.restAPIToken
                || newSettings.allowRESTLANAccess != old.allowRESTLANAccess
                || newSettings.restUseTLS != old.restUseTLS
                || newSettings.restTLSCertPath != old.restTLSCertPath
                || newSettings.restTLSPassphrase != old.restTLSPassphrase {
                await configureRESTAPI()
            }
        }
    }

    @discardableResult
    public func addTorrent(metadata: TorrentMetadata, options: AddTorrentOptions) async throws -> InfoHash {
        // Duplicate info-hash detection: merge newly discovered trackers instead of duplicating
        if let existing = sessions[metadata.infoHash] {
            await existing.mergeTrackers(metadata.allTrackers)
            await publishSnapshots()
            return metadata.infoHash
        }
        let activeDownloads = await activeSessionCount(stateFilter: .downloading)
        var effectiveOptions = options
        if !options.startPaused && settings.maxActiveDownloads > 0 && activeDownloads >= settings.maxActiveDownloads {
            effectiveOptions.startPaused = true
        }
        let session = makeSession(
            infoHash: metadata.infoHash,
            metadata: metadata,
            magnet: nil,
            options: effectiveOptions,
            resumeBitfield: nil,
            totalDownloaded: 0,
            totalUploaded: 0,
            addedAt: Date(),
            completedAt: nil
        )
        sessions[metadata.infoHash] = session
        await session.persistNow()
        if !effectiveOptions.startPaused {
            await session.start()
        }
        await publishSnapshots()
        return metadata.infoHash
    }

    @discardableResult
    public func addTorrentFile(at url: URL, options: AddTorrentOptions) async throws -> InfoHash {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let metadata = try TorrentMetadata.decode(from: data)
        let hash = try await addTorrent(metadata: metadata, options: options)
        if settings.autoDeleteTorrentFiles && url.isFileURL && url.pathExtension.lowercased() == "torrent" {
            try? FileManager.default.removeItem(at: url)
            await activityLog.log(.info, category: .engine, "Auto-deleted imported file '\(url.lastPathComponent)'")
        }
        return hash
    }

    @discardableResult
    public func addMagnet(_ magnet: MagnetLink, options: AddTorrentOptions) async throws -> InfoHash {
        // Duplicate info-hash detection: merge newly discovered trackers & x.pe peers
        if let existing = sessions[magnet.infoHash] {
            await existing.mergeTrackers(magnet.trackers, extraPeers: magnet.peerEndpoints)
            await publishSnapshots()
            return magnet.infoHash
        }
        let session = makeSession(
            infoHash: magnet.infoHash,
            metadata: nil,
            magnet: magnet,
            options: options,
            resumeBitfield: nil,
            totalDownloaded: 0,
            totalUploaded: 0,
            addedAt: Date(),
            completedAt: nil
        )
        sessions[magnet.infoHash] = session
        await session.persistNow()
        if !options.startPaused {
            await session.start()
        }
        await publishSnapshots()
        return magnet.infoHash
    }

    public func pause(id: InfoHash) async {
        await sessions[id]?.pause()
        await publishSnapshots()
    }

    public func resume(id: InfoHash) async {
        await sessions[id]?.resume()
        await publishSnapshots()
    }

    public func pauseAll() async {
        for session in sessions.values {
            await session.pause()
        }
        await publishSnapshots()
    }

    public func resumeAll() async {
        for session in sessions.values {
            await session.resume()
        }
        await publishSnapshots()
    }

    public func remove(id: InfoHash, deleteFiles: Bool) async {
        guard let session = sessions.removeValue(forKey: id) else { return }
        lastPublishedSnapshots.removeValue(forKey: id)
        lastReportedDownByID.removeValue(forKey: id)
        lastReportedUpByID.removeValue(forKey: id)
        if deleteFiles {
            await session.deleteData()
        } else {
            await session.stop()
        }
        await resumeStore.delete(infoHash: id)
        await publishSnapshots()
    }

    public func recheck(id: InfoHash) async {
        await sessions[id]?.recheck()
        await publishSnapshots()
    }

    public func reannounce(id: InfoHash) async {
        await sessions[id]?.reannounceNow()
    }

    public func setFilePriority(id: InfoHash, fileIndex: Int, priority: FilePriority) async {
        await sessions[id]?.setFilePriority(fileIndex: fileIndex, priority: priority)
        await publishSnapshots()
    }

    public func setStrategy(id: InfoHash, strategy: PieceSelectionStrategy) async {
        await sessions[id]?.setStrategy(strategy)
        await publishSnapshots()
    }

    public func fileURL(id: InfoHash, fileIndex: Int) async -> URL? {
        await sessions[id]?.fileURL(for: fileIndex)
    }

    public func connectPeer(id: InfoHash, endpoint: PeerEndpoint) async {
        await sessions[id]?.connectDirectPeer(endpoint)
    }

    // MARK: - Helpers

    private func restoreSession(record: ResumeRecord, torrentData: Data?) async {
        guard let hash = InfoHash(string: record.infoHashHex) else { return }
        let metadata = torrentData.flatMap { try? TorrentMetadata.decode(from: $0) }
        let magnet = metadata == nil ? MagnetLink(urlString: record.magnetURI) : nil
        guard metadata != nil || magnet != nil else { return }

        let options = AddTorrentOptions(
            destinationDirectory: record.destinationDirectory,
            startPaused: record.isPaused,
            category: record.category,
            filePriorities: record.filePriorities,
            strategy: record.strategy
        )
        let session = makeSession(
            infoHash: hash,
            metadata: metadata,
            magnet: magnet,
            options: options,
            resumeBitfield: record.bitfield,
            totalDownloaded: record.totalDownloaded,
            totalUploaded: record.totalUploaded,
            addedAt: record.addedAt,
            completedAt: record.completedAt
        )
        sessions[hash] = session
        if !record.isPaused {
            await session.start()
        }
    }

    private func makeSession(
        infoHash: InfoHash,
        metadata: TorrentMetadata?,
        magnet: MagnetLink?,
        options: AddTorrentOptions,
        resumeBitfield: Bitfield?,
        totalDownloaded: Int64,
        totalUploaded: Int64,
        addedAt: Date,
        completedAt: Date?
    ) -> TorrentSession {
        let config = runtimeConfig

        return TorrentSession(
            infoHash: infoHash,
            peerID: peerID,
            metadata: metadata,
            magnet: magnet,
            destinationDirectory: options.destinationDirectory,
            category: options.category,
            strategy: options.strategy,
            resumeBitfield: resumeBitfield,
            resumeFilePriorities: options.filePriorities,
            totalDownloaded: totalDownloaded,
            totalUploaded: totalUploaded,
            startPaused: options.startPaused,
            addedAt: addedAt,
            completedAt: completedAt,
            globalDownloadLimiter: globalDownloadLimiter,
            globalUploadLimiter: globalUploadLimiter,
            listenPortProvider: { config.listenPort },
            settingsProvider: { config.settings },
            blocklistCheck: { config.isBlocked($0) },
            activityLog: activityLog,
            onDHTLookup: { [weak self] hash in
                Task { await self?.performDHTLookup(for: hash) }
            },
            onLSDAnnounce: { [weak self] hash in
                Task { await self?.performLSDAnnounce(for: hash) }
            },
            onCompleted: { [weak self] snap in
                Task { await self?.notifyCompletion(snap) }
            },
            onPersistNeeded: { [weak self] record, torrentData in
                Task { await self?.persist(record: record, torrentData: torrentData) }
            }
        )
    }

    private func performDHTLookup(for hash: InfoHash) async {
        guard settings.enableDHT && enableBackgroundDiscovery else { return }
        await dht.findPeers(for: hash) { [weak self] endpoints in
            Task { await self?.routeDiscoveredPeers(hash: hash, endpoints: endpoints, source: "DHT") }
        }
    }

    private func performLSDAnnounce(for hash: InfoHash) async {
        guard settings.enableLSD && enableBackgroundDiscovery, listenPort > 0 else { return }
        await lsd.announce(infoHash: hash, listenPort: listenPort)
    }

    private func routeDiscoveredPeer(hash: InfoHash, endpoint: PeerEndpoint, source: String) async {
        await sessions[hash]?.addDiscoveredPeers([endpoint], source: source)
    }

    private func routeDiscoveredPeers(hash: InfoHash, endpoints: [PeerEndpoint], source: String) async {
        await sessions[hash]?.addDiscoveredPeers(endpoints, source: source)
    }

    private func routeIncomingPeer(_ connection: PeerConnection) async {
        do {
            let handshake = try await connection.receiveHandshake()
            guard let session = sessions[handshake.infoHash] else {
                await connection.close()
                return
            }
            await session.acceptIncoming(connection: connection, handshake: handshake)
        } catch {
            await connection.close()
        }
    }

    private func notifyCompletion(_ snapshot: TorrentSnapshot) async {
        // Optional staging -> completed folder move (keeps session pieceStore & destinationURL synchronized)
        if settings.moveCompletedEnabled, let completedRoot = settings.completedDirectory {
            var targetDir = completedRoot
            if settings.appendCategorySubfolder && !snapshot.category.isEmpty {
                targetDir = targetDir.appendingPathComponent(snapshot.category, isDirectory: true)
            }
            if snapshot.destinationURL.standardizedFileURL != targetDir.standardizedFileURL,
               let session = sessions[snapshot.id] {
                do {
                    try await session.moveStorage(to: targetDir)
                    await activityLog.log(.info, category: .engine, "Moved completed download '\(snapshot.name)' to \(targetDir.path)")
                    await publishSnapshots()
                } catch {
                    await activityLog.log(.error, category: .engine, "Failed to move completed download '\(snapshot.name)': \(error.localizedDescription)")
                }
            }
        }
        // Optional post-completion shell script hook
        var isScriptDir: ObjCBool = false
        if let scriptPath = settings.postCompletionScriptPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !scriptPath.isEmpty,
           FileManager.default.fileExists(atPath: scriptPath, isDirectory: &isScriptDir),
           !isScriptDir.boolValue,
           FileManager.default.isExecutableFile(atPath: scriptPath) {
            let env = [
                "SWIFTTOR_NAME": snapshot.name,
                "SWIFTTOR_PATH": snapshot.rootItemURL.path,
                "SWIFTTOR_CATEGORY": snapshot.category,
                "SWIFTTOR_HASH": snapshot.id.hexString
            ]
            Task.detached(priority: .utility) { [weak self] in
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: scriptPath)
                var merged = ProcessInfo.processInfo.environment
                for (k, v) in env { merged[k] = v }
                proc.environment = merged
                do {
                    try proc.run()
                    await self?.activityLog.log(.info, category: .hook, "Ran post-completion hook for '\(snapshot.name)'")
                } catch {
                    await self?.activityLog.log(.error, category: .hook, "Post-completion hook failed: \(error.localizedDescription)")
                }
            }
        }
        completionHandler?(snapshot)
        // Optional auto-sleep when all downloads complete
        if settings.sleepWhenAllComplete {
            let remaining = await activeSessionCount(stateFilter: .downloading)
            if remaining == 0 {
                await activityLog.log(.info, category: .engine, "All downloads complete — requesting macOS sleep")
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                proc.arguments = ["sleepnow"]
                try? proc.run()
            }
        }
    }

    private func applyEffectiveRateLimits() async {
        let limits = settings.effectiveLimits(lowPowerMode: isLowPowerMode)
        await globalDownloadLimiter.setLimit(limits.download)
        await globalUploadLimiter.setLimit(limits.upload)
    }

    private func reloadBlocklistIfConfigured() {
        guard let url = settings.blocklistURL else {
            runtimeConfig.setBlocklist(IPBlocklist())
            return
        }
        if let list = try? IPBlocklist.load(from: url) {
            runtimeConfig.setBlocklist(list)
        }
    }

    private func configureWatchFolder() async {
        guard let folder = settings.watchFolderURL else {
            await watchFolderMonitor.stop()
            return
        }
        await watchFolderMonitor.start(folder: folder) { [weak self] url in
            Task {
                guard let self else { return }
                let dest = await self.currentSettings().defaultDownloadDirectory
                _ = try? await self.addTorrentFile(at: url, options: AddTorrentOptions(destinationDirectory: dest))
            }
        }
    }

    private func configureRESTAPI() async {
        guard settings.enableRestAPI else {
            await restServer.stop()
            return
        }
        do {
            let port = try await restServer.start(
                port: settings.restAPIPort,
                token: settings.restAPIToken,
                allowLAN: settings.allowRESTLANAccess,
                useTLS: settings.restUseTLS,
                tlsCertPath: settings.restTLSCertPath,
                tlsPassphrase: settings.restTLSPassphrase,
                statusProvider: { [weak self] in
                    guard let self else { return [] }
                    return await self.allSnapshots()
                },
                settingsProvider: { [weak self] in
                    guard let self else { return EngineSettings() }
                    return await self.currentSettings()
                },
                actionHandler: { [weak self] action, param in
                    guard let self else { return false }
                    switch action {
                    case "pause-all":
                        await self.pauseAll()
                        return true
                    case "resume-all":
                        await self.resumeAll()
                        return true
                    case "toggle-turtle":
                        return await self.handleRESTAction(.toggleTurtle)
                    case "add-magnet":
                        guard let uri = param else { return false }
                        return await self.handleRESTAction(.addMagnet(uri))
                    case "add-torrent-base64":
                        guard let b64 = param, let data = Data(base64Encoded: b64) else { return false }
                        return await self.handleRESTAction(.addTorrentData(data: data, filename: nil, category: nil, startPaused: false))
                    case "torrent-pause":
                        guard let hex = param else { return false }
                        return await self.handleRESTAction(.pause(hashHex: hex))
                    case "torrent-resume":
                        guard let hex = param else { return false }
                        return await self.handleRESTAction(.resume(hashHex: hex))
                    case "torrent-recheck":
                        guard let hex = param else { return false }
                        return await self.handleRESTAction(.recheck(hashHex: hex))
                    case "torrent-remove":
                        guard let hex = param else { return false }
                        return await self.handleRESTAction(.remove(hashHex: hex, deleteFiles: false))
                    case "torrent-remove-delete":
                        guard let hex = param else { return false }
                        return await self.handleRESTAction(.remove(hashHex: hex, deleteFiles: true))
                    default:
                        return false
                    }
                },
                extendedActionHandler: { [weak self] action in
                    guard let self else { return false }
                    return await self.handleRESTAction(action)
                }
            )
            let scheme = settings.restUseTLS ? "HTTPS/TLS" : "HTTP"
            await activityLog.log(.info, category: .network, "REST API listening (\(scheme)) on port \(port)")
        } catch {
            let msg = "REST API failed to start: \(error.localizedDescription)"
            await activityLog.log(.error, category: .network, msg)
            restErrorHandler?(msg)
        }
    }

    public func handleRESTAction(_ action: RESTAction) async -> Bool {
        switch action {
        case .pauseAll:
            await pauseAll()
            return true
        case .resumeAll:
            await resumeAll()
            return true
        case .toggleTurtle:
            var s = settings
            s.turtleModeEnabled.toggle()
            await updateSettings(s)
            settingsChangeHandler?(s)
            return true
        case .addMagnet(let uri):
            guard let magnet = MagnetLink(urlString: uri) else { return false }
            let dest = settings.defaultDownloadDirectory
            do {
                _ = try await addMagnet(magnet, options: AddTorrentOptions(destinationDirectory: dest))
                return true
            } catch {
                await activityLog.log(.error, category: .engine, "REST add magnet failed: \(error.localizedDescription)")
                return false
            }
        case .addTorrentData(let data, let filename, let category, let startPaused):
            do {
                let meta = try TorrentMetadata.decode(from: data)
                let chosenCategory = category ?? "General"
                let template = settings.categoryTemplates.first { $0.category == chosenCategory }
                let dest = template?.saveDirectoryURL ?? settings.defaultDownloadDirectory
                let hash = try await addTorrent(
                    metadata: meta,
                    options: AddTorrentOptions(
                        destinationDirectory: dest,
                        startPaused: startPaused,
                        category: chosenCategory
                    )
                )
                if let template, template.stopSeedingAtRatio != nil {
                    var ov = TorrentOverride()
                    ov.stopSeedingAtRatio = template.stopSeedingAtRatio
                    await updateOverride(id: hash, override: ov)
                }
                await activityLog.log(.info, category: .engine, "REST uploaded torrent '\(filename ?? meta.name)'")
                return true
            } catch {
                await activityLog.log(.error, category: .engine, "REST .torrent upload rejected: \(error.localizedDescription)")
                return false
            }
        case .pause(let hashHex):
            guard let hash = InfoHash(string: hashHex), sessions[hash] != nil else { return false }
            await pause(id: hash)
            return true
        case .resume(let hashHex):
            guard let hash = InfoHash(string: hashHex), sessions[hash] != nil else { return false }
            await resume(id: hash)
            return true
        case .recheck(let hashHex):
            guard let hash = InfoHash(string: hashHex), sessions[hash] != nil else { return false }
            await recheck(id: hash)
            return true
        case .remove(let hashHex, let deleteFiles):
            guard let hash = InfoHash(string: hashHex), sessions[hash] != nil else { return false }
            await remove(id: hash, deleteFiles: deleteFiles)
            return true
        case .setFilePriority(let hashHex, let fileIndex, let priority):
            guard let hash = InfoHash(string: hashHex), sessions[hash] != nil else { return false }
            await setFilePriority(id: hash, fileIndex: fileIndex, priority: priority)
            return true
        case .updateOverride(let hashHex, let category, let tags, let downloadLimit, let uploadLimit):
            guard let hash = InfoHash(string: hashHex), let session = sessions[hash] else { return false }
            var ov = await session.currentOverride()
            if let tags {
                ov.tags = tags
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
            switch downloadLimit {
            case .unchanged: break
            case .unlimited: ov.downloadLimitBytesPerSec = nil
            case .bytes(let b): ov.downloadLimitBytesPerSec = b
            }
            switch uploadLimit {
            case .unchanged: break
            case .unlimited: ov.uploadLimitBytesPerSec = nil
            case .bytes(let b): ov.uploadLimitBytesPerSec = b
            }
            if let category {
                await session.setCategory(category)
            }
            await updateOverride(id: hash, override: ov)
            return true
        case .updateGlobalLimits(let dl, let ul):
            var s = settings
            if let dl { s.globalDownloadLimitBytesPerSec = max(0, dl) }
            if let ul { s.globalUploadLimitBytesPerSec = max(0, ul) }
            await updateSettings(s)
            settingsChangeHandler?(s)
            return true
        case .updateGlass(let glass):
            var s = settings
            s.liquidGlass = glass
            await updateSettings(s)
            settingsChangeHandler?(s)
            return true
        }
    }

    private func configureRSS() async {
        guard settings.rssPollingEnabled, !settings.rssRules.isEmpty else {
            await rssManager.stop()
            return
        }
        await rssManager.configure(rules: settings.rssRules) { [weak self] item, rule in
            Task { await self?.handleRSSMatch(item: item, rule: rule) }
        }
    }

    private func handleRSSMatch(item: RSSFeedItem, rule: RSSRule) async {
        rssMatchedHistory.insert(item, at: 0)
        if rssMatchedHistory.count > 100 { rssMatchedHistory.removeLast(rssMatchedHistory.count - 100) }
        await activityLog.log(.info, category: .rss, "Matched '\(item.title)' via rule '\(rule.name)'")
        if item.link.lowercased().hasPrefix("magnet:?"), let magnet = MagnetLink(urlString: item.link) {
            _ = try? await addMagnet(magnet, options: AddTorrentOptions(destinationDirectory: settings.defaultDownloadDirectory, category: rule.category))
        }
    }

    public func pollRSSNow() async {
        await rssManager.pollAll()
    }

    public func rssHistory() -> [RSSFeedItem] {
        rssMatchedHistory
    }

    public func updateOverride(id: InfoHash, override: TorrentOverride) async {
        await sessions[id]?.updateOverride(override)
        await publishSnapshots()
    }

    public func moveStorage(id: InfoHash, to newDirectory: URL) async throws {
        try await sessions[id]?.moveStorage(to: newDirectory)
        await publishSnapshots()
    }

    public func replaceTrackers(id: InfoHash, urls: [URL]) async {
        await sessions[id]?.replaceTrackers(urls)
        await publishSnapshots()
    }

    public func removeTracker(id: InfoHash, url: URL) async {
        await sessions[id]?.removeTracker(url)
        await publishSnapshots()
    }

    public func dhtNodeCount() async -> Int {
        await dht.routingNodeCount
    }

    public func totalBannedHosts() async -> Int {
        var total = 0
        for s in sessions.values {
            total += await s.bannedHostCount()
        }
        return total
    }

    public func diagnosticsEntries() async -> [ActivityLogEntry] {
        await activityLog.snapshot()
    }

    public func clearDiagnostics() async {
        await activityLog.clear()
    }

    public func currentBandwidthStats() async -> BandwidthStats {
        await statsStore.current()
    }

    public func wasCrashRecovered() async -> Bool {
        await statsStore.recoveredFromUncleanExit
    }

    private func handlePowerStateChange(lowPower: Bool, onBattery: Bool) async {
        self.isLowPowerMode = lowPower
        self.isOnBattery = onBattery
        await applyEffectiveRateLimits()
        if settings.pauseOnBattery && onBattery {
            await pauseAll()
        }
    }

    private func activeSessionCount(stateFilter: TorrentState) async -> Int {
        var count = 0
        for s in sessions.values {
            if await s.state == stateFilter { count += 1 }
        }
        return count
    }

    public func allSnapshots() async -> [TorrentSnapshot] {
        var snaps: [TorrentSnapshot] = []
        snaps.reserveCapacity(sessions.count)
        for session in sessions.values {
            snaps.append(await session.makeSnapshot())
        }
        return snaps.sorted { $0.addedAt < $1.addedAt }
    }

    public func streamURL(for id: InfoHash, fileIndex: Int) async -> URL? {
        await streamingServer.streamURL(infoHash: id, fileIndex: fileIndex)
    }

    public func portMappingStatus() async -> PortMappingResult? {
        await portMapper.activeMapping
    }

    public func blocklistEntryCount() -> Int {
        runtimeConfig.blocklistCount
    }

    private func persist(record: ResumeRecord, torrentData: Data?) async {
        await resumeStore.save(record: record, torrentData: torrentData)
    }

    private func registerContinuation(id: UUID, continuation: AsyncStream<[TorrentSnapshot]>.Continuation) {
        continuations[id] = continuation
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func publishSnapshots(force: Bool = false) async {
        guard !continuations.isEmpty else { return }
        var snaps: [TorrentSnapshot] = []
        snaps.reserveCapacity(sessions.count)
        var anyUpdated = force || sessions.count != lastPublishedSnapshots.count
        for (id, session) in sessions {
            if let fresh = await session.makeSnapshotIfNeeded(force: force || lastPublishedSnapshots[id] == nil) {
                lastPublishedSnapshots[id] = fresh
                snaps.append(fresh)
                anyUpdated = true
            } else if let cached = lastPublishedSnapshots[id] {
                snaps.append(cached)
            }
        }
        if !anyUpdated && !force {
            return
        }
        snaps.sort {
            if $0.override.queuePosition != $1.override.queuePosition {
                return $0.override.queuePosition < $1.override.queuePosition
            }
            return $0.addedAt < $1.addedAt
        }
        var dDelta: Int64 = 0
        var uDelta: Int64 = 0
        var downRate: Int64 = 0
        var upRate: Int64 = 0
        var hasActive = false
        var hasher = Hasher()
        var liveIDs = Set<InfoHash>()
        liveIDs.reserveCapacity(snaps.count)
        for s in snaps {
            liveIDs.insert(s.id)
            let prevD = lastReportedDownByID[s.id] ?? 0
            let prevU = lastReportedUpByID[s.id] ?? 0
            dDelta += max(0, s.sessionDownloaded - prevD)
            uDelta += max(0, s.sessionUploaded - prevU)
            lastReportedDownByID[s.id] = max(prevD, s.sessionDownloaded)
            lastReportedUpByID[s.id] = max(prevU, s.sessionUploaded)
            downRate += s.downloadRate
            upRate += s.uploadRate
            if s.state.isActive { hasActive = true }
            hasher.combine(s.id)
            hasher.combine(s.state)
            hasher.combine(s.name)
            hasher.combine(s.category)
            hasher.combine(s.verifiedBytes)
            hasher.combine(s.override.queuePosition)
        }
        if lastReportedDownByID.count != liveIDs.count {
            lastReportedDownByID = lastReportedDownByID.filter { liveIDs.contains($0.key) }
            lastReportedUpByID = lastReportedUpByID.filter { liveIDs.contains($0.key) }
        }
        let digest = hasher.finalize()

        let hasTraffic = dDelta > 0 || uDelta > 0 || downRate > 0 || upRate > 0
        if hasTraffic {
            lastZeroRateRecorded = false
            await statsStore.record(downloadedDelta: dDelta, uploadedDelta: uDelta, downRate: downRate, upRate: upRate)
            statsTickCounter += 1
            if statsTickCounter % 40 == 0 {
                await statsStore.save()
            }
        } else if !lastZeroRateRecorded {
            lastZeroRateRecorded = true
            await statsStore.save()
        }

        // Skip redundant UI broadcasts when completely idle and nothing changed.
        if !force && !hasActive && !hasTraffic && snaps.count == lastIdleSnapshotCount && digest == lastIdleStateDigest {
            return
        }
        lastIdleSnapshotCount = snaps.count
        lastIdleStateDigest = digest
        for cont in continuations.values {
            cont.yield(snaps)
        }
    }
}
