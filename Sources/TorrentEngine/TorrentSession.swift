import Foundation
import Bencode
import TorrentCore
import TorrentNetwork

/// Per-torrent coordinator actor handling peer connections, trackers, metadata resolution,
/// piece scheduling, endgame mode, choking/unchoking, rate limiting, and statistics.
public actor TorrentSession {
    public let infoHash: InfoHash
    public let peerID: Data
    public let addedAt: Date
    public private(set) var destinationDirectory: URL
    public private(set) var category: String
    public private(set) var metadata: TorrentMetadata?
    public private(set) var magnetTrackers: [URL]
    public private(set) var displayName: String
    public private(set) var magnetURI: String
    public private(set) var state: TorrentState
    public private(set) var errorMessage: String?
    public private(set) var completedAt: Date?
    public private(set) var strategy: PieceSelectionStrategy
    public private(set) var override: TorrentOverride = TorrentOverride()

    private let webSeedClient = WebSeedClient()
    private var webSeedTask: Task<Void, Never>?
    private let activityLog: ActivityLog?

    private var bitfield: Bitfield {
        didSet { pieceMapDirty = true; snapshotDirty = true }
    }
    private var filePriorities: [FilePriority]
    private var piecePicker: PiecePicker
    private var pieceStore: PieceStore?

    // Incremental byte/piece caches & snapshot memoization
    private var pieceMapDirty = true
    private var snapshotDirty = true
    private var metadataPersisted = false
    private var cachedVerifiedBytes: Int64 = 0
    private var cachedWantedBytes: Int64 = 0
    private var cachedWantedPieceCount: Int = 0
    private var cachedCompletedWantedPieces: Int = 0
    private var cachedPieceStates: [PieceCellState] = []
    private var cachedFileSnapshots: [FileSnapshot] = []

    private var sessionDownloaded: Int64 = 0
    private var sessionUploaded: Int64 = 0
    private var totalDownloaded: Int64
    private var totalUploaded: Int64
    private var bytesDownloadedThisTick: Int64 = 0
    private var bytesUploadedThisTick: Int64 = 0
    private var downloadRate: Int64 = 0
    private var uploadRate: Int64 = 0
    private var speedHistory: [SpeedSample] = []
    private var sampleSeq: Int = 0
    private var lastTickInstant: ContinuousClock.Instant = ContinuousClock.now
    private let clock = ContinuousClock()

    // Shared services from engine
    private let globalDownloadLimiter: TokenBucketLimiter
    private let globalUploadLimiter: TokenBucketLimiter
    private let listenPortProvider: @Sendable () -> UInt16
    private let settingsProvider: @Sendable () -> EngineSettings
    private let blocklistCheck: @Sendable (String) -> Bool
    private let onDHTLookup: @Sendable (InfoHash) -> Void
    private let onLSDAnnounce: @Sendable (InfoHash) -> Void
    private let onCompleted: @Sendable (TorrentSnapshot) -> Void
    private let onPersistNeeded: @Sendable (ResumeRecord, Data?) -> Void

    private let httpTracker = HTTPTrackerClient()
    private let udpTracker = UDPTrackerClient()

    // Peer state
    private struct ActivePeer {
        let id: String
        let endpoint: PeerEndpoint
        let connection: PeerConnection
        let source: String
        var peerID: Data = Data()
        var clientName: String = "Connecting…"
        var bitfield: Bitfield
        var peerChoking: Bool = true
        var amChoking: Bool = true
        var peerInterested: Bool = false
        var amInterested: Bool = false
        var remoteMetadataID: UInt8?
        var remotePexID: UInt8?
        var remoteHolepunchID: UInt8?
        var isPartialSeed: Bool = false
        var remoteMetadataSize: Int?
        var rttMilliseconds: Int?
        var overheadBytesPerSec: Int64 = 0
        var inFlight: Set<BlockRequest> = []
        var downloadedBytes: Int64 = 0
        var uploadedBytes: Int64 = 0
        var lastTickDown: Int64 = 0
        var lastTickUp: Int64 = 0
        var downRate: Int64 = 0
        var upRate: Int64 = 0
        var badPieceStrikes: Int = 0
        var task: Task<Void, Never>?
    }

    private var activePeers: [String: ActivePeer] = [:]
    private var knownPeers: [PeerEndpoint: String] = [:] // endpoint -> discovery source
    private let maxKnownPeers = 2_500
    private var bannedHosts: Set<String> = []
    private var assignedPieces: [Int: Set<BlockRequest>] = [:] // pieceIndex -> requested blocks
    private var pieceOwnerPeer: [Int: String] = [:] // pieceIndex -> last peer ID for strike attribution
    private var inProgressPieces: Set<Int> = [] {
        didSet { pieceMapDirty = true }
    }
    private var completedBlocksPerPiece: [Int: Set<Int>] = [:]

    // Metadata assembly (BEP 9)
    private var metadataBuffer: Data?
    private var metadataPieceReceived: Set<Int> = []
    private var metadataTotalSize: Int?

    // Trackers state
    private struct TrackerState {
        let url: URL
        let tier: Int
        var status: String = "Idle"
        var seeders: Int = 0
        var leechers: Int = 0
        var lastAnnounce: Date?
        var nextAnnounce: Date?
    }
    private var trackerStates: [TrackerState] = []

    // Background loops
    private var mainLoopTask: Task<Void, Never>?
    private var isPaused: Bool
    private var tickCount: Int = 0
    private var optimisticPeerID: String?

    public init(
        infoHash: InfoHash,
        peerID: Data,
        metadata: TorrentMetadata?,
        magnet: MagnetLink?,
        destinationDirectory: URL,
        category: String,
        strategy: PieceSelectionStrategy,
        resumeBitfield: Bitfield?,
        resumeFilePriorities: [FilePriority]?,
        totalDownloaded: Int64,
        totalUploaded: Int64,
        startPaused: Bool,
        addedAt: Date,
        completedAt: Date?,
        globalDownloadLimiter: TokenBucketLimiter,
        globalUploadLimiter: TokenBucketLimiter,
        listenPortProvider: @escaping @Sendable () -> UInt16,
        settingsProvider: @escaping @Sendable () -> EngineSettings,
        blocklistCheck: @escaping @Sendable (String) -> Bool = { _ in false },
        activityLog: ActivityLog? = nil,
        onDHTLookup: @escaping @Sendable (InfoHash) -> Void,
        onLSDAnnounce: @escaping @Sendable (InfoHash) -> Void,
        onCompleted: @escaping @Sendable (TorrentSnapshot) -> Void,
        onPersistNeeded: @escaping @Sendable (ResumeRecord, Data?) -> Void
    ) {
        self.infoHash = infoHash
        self.peerID = peerID
        self.metadata = metadata
        self.destinationDirectory = destinationDirectory
        self.category = category
        self.strategy = strategy
        self.totalDownloaded = totalDownloaded
        self.totalUploaded = totalUploaded
        self.addedAt = addedAt
        self.completedAt = completedAt
        self.isPaused = startPaused
        self.globalDownloadLimiter = globalDownloadLimiter
        self.globalUploadLimiter = globalUploadLimiter
        self.listenPortProvider = listenPortProvider
        self.settingsProvider = settingsProvider
        self.blocklistCheck = blocklistCheck
        self.activityLog = activityLog
        self.onDHTLookup = onDHTLookup
        self.onLSDAnnounce = onLSDAnnounce
        self.onCompleted = onCompleted
        self.onPersistNeeded = onPersistNeeded

        if let metadata {
            self.displayName = metadata.name
            self.magnetTrackers = metadata.allTrackers
            self.magnetURI = MagnetLink(
                infoHash: infoHash,
                displayName: metadata.name,
                trackers: Array(metadata.allTrackers.prefix(5))
            ).uriString
            let count = metadata.pieceCount
            self.bitfield = resumeBitfield.flatMap { $0.count == count ? $0 : nil } ?? Bitfield(count: count)
            let prios: [FilePriority]
            if let saved = resumeFilePriorities, saved.count == metadata.files.count {
                prios = saved
            } else {
                prios = Array(repeating: .normal, count: metadata.files.count)
            }
            self.filePriorities = prios
            var picker = PiecePicker(
                pieceCount: count,
                strategy: strategy,
                prioritizeFirstAndLastPieces: settingsProvider().firstAndLastPiecePriority
            )
            picker.updatePriorities(metadata: metadata, filePriorities: prios)
            self.piecePicker = picker
            self.pieceStore = try? PieceStore(metadata: metadata, destinationDirectory: destinationDirectory)
            let acct = Self.computeAccounting(metadata: metadata, bitfield: self.bitfield, picker: picker)
            self.cachedWantedBytes = acct.wantedBytes
            self.cachedVerifiedBytes = acct.verifiedBytes
            self.cachedWantedPieceCount = acct.wantedCount
            self.cachedCompletedWantedPieces = acct.completedWanted

            var states: [TrackerState] = []
            for (tierIdx, tier) in metadata.announceList.enumerated() {
                for url in tier {
                    states.append(TrackerState(url: url, tier: tierIdx))
                }
            }
            if states.isEmpty, let single = metadata.announce {
                states.append(TrackerState(url: single, tier: 0))
            }
            self.trackerStates = states

            if startPaused {
                self.state = .paused
            } else if acct.wantedCount > 0 && acct.completedWanted == acct.wantedCount {
                self.state = .seeding
            } else {
                self.state = .downloading
            }
        } else {
            self.displayName = magnet?.displayName ?? "Magnet \(infoHash.hexString.prefix(8))"
            self.magnetTrackers = magnet?.trackers ?? []
            self.magnetURI = magnet?.uriString ?? "magnet:?xt=urn:btih:\(infoHash.hexString)"
            self.bitfield = Bitfield(count: 0)
            self.filePriorities = []
            self.piecePicker = PiecePicker(pieceCount: 0, strategy: strategy)
            self.trackerStates = (magnet?.trackers ?? []).map { TrackerState(url: $0, tier: 0) }
            if let eps = magnet?.peerEndpoints {
                for ep in eps {
                    self.knownPeers[ep] = "Magnet"
                }
            }
            self.state = startPaused ? .paused : .fetchingMetadata
        }
    }

    // MARK: - Lifecycle

    public func start() async {
        guard !isPaused else { return }
        if let store = pieceStore {
            do {
                let s = settingsProvider()
                await store.configureCache(
                    limitBytes: s.diskCacheLimitMB * 1024 * 1024,
                    useMemoryMappedReads: s.useMemoryMappedReads,
                    applyQuarantine: s.applyQuarantine
                )
                try await store.prepareFiles()
            } catch {
                state = .error
                errorMessage = error.localizedDescription
                return
            }
        }

        if metadata != nil {
            state = isCompleteCached ? .seeding : .downloading
        } else {
            state = .fetchingMetadata
        }
        snapshotDirty = true
        errorMessage = nil
        lastTickInstant = clock.now
        startMainLoop()
        Task { [weak self] in
            await self?.announceAllTrackers(event: .started)
        }
        triggerDiscovery()
        connectMorePeers()
        startWebSeedLoopIfNeeded()
    }

    public func updateOverride(_ newOverride: TorrentOverride) {
        self.override = newOverride
        if let customName = newOverride.displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines), !customName.isEmpty {
            self.displayName = customName
        } else if let metadata {
            self.displayName = metadata.name
        }
        persistNow()
    }

    public func currentOverride() -> TorrentOverride {
        override
    }

    public func setCategory(_ newCategory: String) {
        self.category = newCategory
        persistNow()
    }

    public func moveStorage(to newDestinationDirectory: URL) async throws {
        guard let store = pieceStore else {
            self.destinationDirectory = newDestinationDirectory
            persistNow()
            return
        }
        let wasActive = !isPaused
        if wasActive {
            await pause()
        }
        let s = settingsProvider()
        _ = try await store.moveStorage(to: newDestinationDirectory, preferAPFSClone: s.preferAPFSClone)
        self.destinationDirectory = newDestinationDirectory
        if let metadata {
            let newStore = try PieceStore(
                metadata: metadata,
                destinationDirectory: newDestinationDirectory,
                keepUnwantedInFolder: s.keepUnwantedFilesFolder.isEmpty ? nil : s.keepUnwantedFilesFolder,
                filePriorities: filePriorities
            )
            await newStore.configureCache(
                limitBytes: s.diskCacheLimitMB * 1024 * 1024,
                useMemoryMappedReads: s.useMemoryMappedReads,
                applyQuarantine: s.applyQuarantine
            )
            self.pieceStore = newStore
        }
        await activityLog?.log(.info, category: .engine, "Moved '\(displayName)' to \(newDestinationDirectory.path)")
        if wasActive {
            await resume()
        } else {
            persistNow()
        }
    }

    public func replaceTrackers(_ urls: [URL]) {
        trackerStates = urls.enumerated().map { TrackerState(url: $0.element, tier: $0.offset) }
        magnetTrackers = urls
        persistNow()
    }

    public func removeTracker(_ url: URL) {
        trackerStates.removeAll { $0.url == url }
        magnetTrackers.removeAll { $0 == url }
        persistNow()
    }

    public func bannedHostCount() -> Int {
        bannedHosts.count
    }

    private func startWebSeedLoopIfNeeded() {
        webSeedTask?.cancel()
        guard let metadata, !metadata.webSeeds.isEmpty else { return }
        webSeedTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.fetchOneWebSeedPieceIfNeeded()
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private func fetchOneWebSeedPieceIfNeeded() async {
        guard !isPaused, let metadata, let store = pieceStore, let baseURL = metadata.webSeeds.first else { return }
        // Pick first wanted missing piece not currently in progress
        var target: Int?
        for i in 0..<metadata.pieceCount {
            if !bitfield.contains(i) && piecePicker.piecePriorities[i] > .skip && !inProgressPieces.contains(i) {
                target = i
                break
            }
        }
        guard let pieceIndex = target else { return }
        inProgressPieces.insert(pieceIndex)
        do {
            let data = try await webSeedClient.fetchPiece(metadata: metadata, pieceIndex: pieceIndex, webSeedBaseURL: baseURL)
            guard !isPaused, !Task.isCancelled else {
                inProgressPieces.remove(pieceIndex)
                return
            }
            let result = try await store.writeBlock(pieceIndex: pieceIndex, offset: 0, data: data)
            if result == .verified {
                bitfield.set(pieceIndex, true)
                if piecePicker.piecePriorities[pieceIndex] > .skip {
                    cachedVerifiedBytes = min(cachedWantedBytes, cachedVerifiedBytes + Int64(metadata.lengthOfPiece(at: pieceIndex)))
                    cachedCompletedWantedPieces += 1
                }
                inProgressPieces.remove(pieceIndex)
                sessionDownloaded += Int64(data.count)
                totalDownloaded += Int64(data.count)
                bytesDownloadedThisTick += Int64(data.count)
                await activityLog?.log(.info, category: .webseed, "Verified piece #\(pieceIndex) for '\(displayName)' via HTTP WebSeed")
                if isCompleteCached, state != .seeding {
                    state = .seeding
                    completedAt = Date()
                    try? await pieceStore?.flushCache()
                    await pieceStore?.quarantineAllFilesIfEnabled()
                    let snap = makeSnapshot()
                    onCompleted(snap)
                    persistNow()
                }
            } else {
                inProgressPieces.remove(pieceIndex)
            }
        } catch {
            inProgressPieces.remove(pieceIndex)
            await activityLog?.log(.warning, category: .webseed, "WebSeed fetch failed for piece #\(pieceIndex): \(error.localizedDescription)")
        }
    }

    public func pause() async {
        isPaused = true
        state = .paused
        downloadRate = 0
        uploadRate = 0
        mainLoopTask?.cancel()
        mainLoopTask = nil
        webSeedTask?.cancel()
        webSeedTask = nil
        await disconnectAllPeers()
        await announceAllTrackers(event: .stopped)
        persistNow()
    }

    public func resume() async {
        guard isPaused || state == .error || state == .completed else { return }
        isPaused = false
        await start()
        persistNow()
    }

    public func stop() async {
        mainLoopTask?.cancel()
        mainLoopTask = nil
        webSeedTask?.cancel()
        webSeedTask = nil
        await disconnectAllPeers()
        if !isPaused {
            await announceAllTrackers(event: .stopped)
        }
        await pieceStore?.closeAll()
        persistNow()
    }

    public func deleteData() async {
        await stop()
        let moveToTrash = settingsProvider().deleteToTrash
        await pieceStore?.deleteFiles(moveToTrash: moveToTrash)
    }

    public func recheck() async {
        guard let store = pieceStore else { return }
        let wasPaused = isPaused
        state = .checking
        mainLoopTask?.cancel()
        mainLoopTask = nil
        await disconnectAllPeers()

        let verified = await store.verifyAllPieces()
        bitfield = verified
        if let metadata {
            recomputeAccountingCaches(metadata: metadata, bitfield: bitfield, picker: piecePicker)
        }
        inProgressPieces.removeAll()
        assignedPieces.removeAll()
        completedBlocksPerPiece.removeAll()

        if wasPaused {
            state = .paused
        } else if isCompleteCached {
            state = .seeding
            startMainLoop()
        } else {
            state = .downloading
            startMainLoop()
            connectMorePeers()
        }
        persistNow()
    }

    public func setFilePriority(fileIndex: Int, priority: FilePriority) {
        guard let metadata, fileIndex >= 0 && fileIndex < filePriorities.count else { return }
        filePriorities[fileIndex] = priority
        piecePicker.updatePriorities(metadata: metadata, filePriorities: filePriorities)
        recomputeAccountingCaches(metadata: metadata, bitfield: bitfield, picker: piecePicker)
        if !isPaused {
            if isCompleteCached {
                state = .seeding
            } else if state == .seeding || state == .completed {
                state = .downloading
                connectMorePeers()
            }
        }
        persistNow()
    }

    public func setStrategy(_ newStrategy: PieceSelectionStrategy) {
        strategy = newStrategy
        piecePicker.strategy = newStrategy
        persistNow()
    }

    public func fileURL(for fileIndex: Int) async -> URL? {
        await pieceStore?.fileURL(for: fileIndex)
    }

    /// Merges newly supplied trackers/peers into an existing torrent (duplicate info-hash handling).
    public func mergeTrackers(_ urls: [URL], extraPeers: [PeerEndpoint] = []) {
        let existing = Set(trackerStates.map(\.url))
        let maxTier = trackerStates.map(\.tier).max() ?? 0
        for url in urls where !existing.contains(url) {
            trackerStates.append(TrackerState(url: url, tier: maxTier + 1))
            if !magnetTrackers.contains(url) {
                magnetTrackers.append(url)
            }
        }
        if !extraPeers.isEmpty {
            addDiscoveredPeers(extraPeers, source: "Merged")
        }
        persistNow()
    }

    public func addDiscoveredPeers(_ endpoints: [PeerEndpoint], source: String) {
        guard !isPaused else { return }
        for ep in endpoints where !bannedHosts.contains(ep.host) && !blocklistCheck(ep.host) && ep.port > 0 {
            if knownPeers[ep] == nil {
                guard knownPeers.count < maxKnownPeers else { break }
                knownPeers[ep] = source
            }
        }
        connectMorePeers()
    }

    public func connectDirectPeer(_ endpoint: PeerEndpoint) {
        knownPeers[endpoint] = "Manual"
        if !isPaused {
            startPeerTask(endpoint: endpoint, source: "Manual", accepted: nil, preHandshake: nil)
        }
    }

    public func acceptIncoming(connection: PeerConnection, handshake: PeerHandshake) {
        guard !isPaused else {
            Task { await connection.close() }
            return
        }
        let settings = settingsProvider()
        guard activePeers.count < settings.maxPeersPerTorrent else {
            Task { await connection.close() }
            return
        }
        startPeerTask(
            endpoint: connection.endpoint,
            source: "Incoming",
            accepted: connection,
            preHandshake: handshake
        )
    }

    public func reannounceNow() async {
        await announceAllTrackers(event: .none)
        triggerDiscovery()
    }

    // MARK: - Main Maintenance Loop (1 Hz)

    private func startMainLoop() {
        mainLoopTask?.cancel()
        mainLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { break }
                await self?.tick()
            }
        }
    }

    private func tick() {
        tickCount += 1
        let now = clock.now
        let elapsed = lastTickInstant.duration(to: now)
        lastTickInstant = now
        let dt = max(0.25, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)

        let instantDown = Int64(Double(bytesDownloadedThisTick) / dt)
        let instantUp = Int64(Double(bytesUploadedThisTick) / dt)
        bytesDownloadedThisTick = 0
        bytesUploadedThisTick = 0

        let prevDownRate = downloadRate
        let prevUpRate = uploadRate
        downloadRate = downloadRate == 0 ? instantDown : Int64(Double(downloadRate) * 0.55 + Double(instantDown) * 0.45)
        uploadRate = uploadRate == 0 ? instantUp : Int64(Double(uploadRate) * 0.55 + Double(instantUp) * 0.45)
        if downloadRate != prevDownRate || uploadRate != prevUpRate {
            snapshotDirty = true
        }

        for key in activePeers.keys {
            guard var peer = activePeers[key] else { continue }
            peer.downRate = Int64(Double(peer.lastTickDown) / dt)
            peer.upRate = Int64(Double(peer.lastTickUp) / dt)
            peer.lastTickDown = 0
            peer.lastTickUp = 0
            activePeers[key] = peer
        }

        sampleSeq += 1
        speedHistory.append(SpeedSample(id: sampleSeq, timestamp: Date(), downloadRate: downloadRate, uploadRate: uploadRate))
        if speedHistory.count > 60 {
            speedHistory.removeFirst(speedHistory.count - 60)
        }

        // Check seeding stop ratio & seed-time rules (non-pause actions are handled by TorrentManager)
        if state == .seeding {
            let currentSettings = settingsProvider()
            if currentSettings.seedingGoalAction == .pause {
                if let targetRatio = currentSettings.stopSeedingAtRatio, targetRatio > 0 {
                    let denom = max(totalDownloaded, verifiedBytes())
                    if denom > 0, Double(totalUploaded) / Double(denom) >= targetRatio {
                        Task { [weak self] in await self?.pause() }
                        return
                    }
                }
                if let maxMinutes = currentSettings.stopSeedingAfterMinutes, maxMinutes > 0, let completedAt {
                    if Date().timeIntervalSince(completedAt) >= TimeInterval(maxMinutes * 60) {
                        Task { [weak self] in await self?.pause() }
                        return
                    }
                }
            }
        }

        // Tit-for-Tat choking / unchoking every 10s (optimistic unchoke every 30s)
        if tickCount % 10 == 0 {
            reconcileChoking(rotateOptimistic: tickCount % 30 == 0)
        }

        // Reconnect peer pool every 5s
        if tickCount % 5 == 0 {
            connectMorePeers()
        }

        // Re-announce DHT/LSD every 60s (strictly skipped for private torrents)
        if tickCount % 60 == 0 {
            triggerDiscovery()
        }

        // Periodically save fast-resume every 30s
        if tickCount % 30 == 0 {
            persistNow()
        }

        // Schedule due tracker re-announces
        let currentDate = Date()
        for idx in trackerStates.indices {
            if let next = trackerStates[idx].nextAnnounce, next <= currentDate {
                let url = trackerStates[idx].url
                trackerStates[idx].nextAnnounce = currentDate.addingTimeInterval(300)
                Task { [weak self] in
                    await self?.announceTracker(url: url, index: idx, event: .none)
                }
            }
        }
    }

    private func reconcileChoking(rotateOptimistic: Bool) {
        let interested = activePeers.values.filter { $0.peerInterested }
        guard !interested.isEmpty else { return }

        if rotateOptimistic || optimisticPeerID == nil || activePeers[optimisticPeerID!] == nil {
            let choked = interested.filter { $0.amChoking }
            optimisticPeerID = (choked.isEmpty ? interested : choked).randomElement()?.id
        }

        let sorted = interested.sorted {
            if state == .seeding {
                return $0.upRate < $1.upRate // Favor hungry leechers fairly
            }
            return $0.downRate > $1.downRate // Tit-for-Tat reciprocity
        }

        var unchokedSet = Set(sorted.prefix(4).map(\.id))
        if let opt = optimisticPeerID {
            unchokedSet.insert(opt)
        }

        for id in activePeers.keys {
            guard var peer = activePeers[id] else { continue }
            let shouldChoke = !unchokedSet.contains(id)
            if peer.amChoking != shouldChoke {
                peer.amChoking = shouldChoke
                activePeers[id] = peer
                let conn = peer.connection
                Task { try? await conn.send(shouldChoke ? .choke : .unchoke) }
            }
        }
    }

    // MARK: - Discovery & Trackers

    private func triggerDiscovery() {
        let settings = settingsProvider()
        // BEP 27: strictly disable DHT & LSD for private torrents
        if metadata?.isPrivate == true { return }
        if settings.enableDHT {
            onDHTLookup(infoHash)
        }
        if settings.enableLSD {
            onLSDAnnounce(infoHash)
        }
    }

    private func announceAllTrackers(event: TrackerEvent) async {
        let snapshot = trackerStates
        for (idx, tracker) in snapshot.enumerated() {
            await announceTracker(url: tracker.url, index: idx, event: event)
        }
    }

    private func announceTracker(url: URL, index: Int, event: TrackerEvent) async {
        guard index < trackerStates.count else { return }
        let left = max(0, (metadata?.totalLength ?? 0) - verifiedBytes())
        let req = TrackerAnnounceRequest(
            infoHash: infoHash,
            peerID: peerID,
            port: listenPortProvider(),
            uploaded: sessionUploaded,
            downloaded: sessionDownloaded,
            left: left,
            event: event
        )

        trackerStates[index].status = "Updating…"
        do {
            let response: TrackerAnnounceResponse
            let hostLower = (url.host ?? "").lowercased()
            let s = settingsProvider()
            if url.scheme?.lowercased() == "udp" {
                if PrivacyRoute.isOnionHost(hostLower) || PrivacyRoute.isI2PHost(hostLower) {
                    throw TrackerError.networkFailure("Blocked clearnet UDP announce to privacy tracker \(hostLower).")
                }
                response = try await udpTracker.announce(url: url, request: req)
            } else {
                response = try await httpTracker.announce(
                    url: url,
                    request: req,
                    torSOCKS5Port: s.torSOCKS5Port,
                    i2pHTTPProxyPort: s.i2pHTTPProxyPort
                )
            }
            trackerStates[index].status = "Working"
            trackerStates[index].seeders = response.seeders
            trackerStates[index].leechers = response.leechers
            trackerStates[index].lastAnnounce = Date()
            trackerStates[index].nextAnnounce = Date().addingTimeInterval(max(60, response.interval))
            snapshotDirty = true
            addDiscoveredPeers(response.peers, source: "Tracker")
        } catch {
            guard index < trackerStates.count, trackerStates[index].url == url else { return }
            trackerStates[index].status = error.localizedDescription
            trackerStates[index].nextAnnounce = Date().addingTimeInterval(180)
            snapshotDirty = true
            await activityLog?.log(.warning, category: .tracker, "[\(displayName)] \(url.host ?? url.absoluteString): \(error.localizedDescription)")
        }
    }

    // MARK: - Peer Connections

    private func connectMorePeers() {
        guard !isPaused else { return }
        let settings = settingsProvider()
        let capacity = max(0, settings.maxPeersPerTorrent - activePeers.count)
        guard capacity > 0 else { return }

        let activeEndpoints = Set(activePeers.values.map(\.endpoint))
        var connected = 0
        for (endpoint, source) in knownPeers {
            if connected >= capacity { break }
            if activeEndpoints.contains(endpoint) || bannedHosts.contains(endpoint.host) { continue }
            startPeerTask(endpoint: endpoint, source: source, accepted: nil, preHandshake: nil)
            connected += 1
        }
    }

    private func startPeerTask(
        endpoint: PeerEndpoint,
        source: String,
        accepted: PeerConnection?,
        preHandshake: PeerHandshake?
    ) {
        let peerKey = "\(endpoint.description)#\(UUID().uuidString.prefix(6))"
        let s = settingsProvider()
        let socks: SOCKS5Config? = (s.socks5Host?.isEmpty == false)
            ? SOCKS5Config(host: s.socks5Host!, port: s.socks5Port, username: s.socks5Username, password: s.socks5Password)
            : nil
        let conn = accepted ?? PeerConnection(
            endpoint: endpoint,
            bindInterfaceName: s.bindInterfaceName,
            socks5Config: socks
        )
        let entry = ActivePeer(
            id: peerKey,
            endpoint: endpoint,
            connection: conn,
            source: source,
            bitfield: Bitfield(count: metadata?.pieceCount ?? 0)
        )
        activePeers[peerKey] = entry
        snapshotDirty = true

        let task = Task<Void, Never> { [weak self] in
            await self?.runPeerLoop(peerKey: peerKey, connection: conn, isIncoming: accepted != nil, preHandshake: preHandshake)
        }
        activePeers[peerKey]?.task = task
    }

    private func runPeerLoop(
        peerKey: String,
        connection: PeerConnection,
        isIncoming: Bool,
        preHandshake: PeerHandshake?
    ) async {
        defer {
            Task { [weak self] in
                await connection.close()
                await self?.removePeer(peerKey: peerKey)
            }
        }

        do {
            if !isIncoming {
                let connectStart = clock.now
                do {
                    try await connection.connect(timeout: 10)
                } catch {
                    if settingsProvider().enableActiveHolepunchInit,
                       let failedPeer = activePeers[peerKey],
                       failedPeer.source != "Holepunch" {
                        await initiateHolepunchRendezvous(for: failedPeer.endpoint)
                    }
                    throw error
                }
                let elapsed = connectStart.duration(to: clock.now)
                let ms = Int((Double(elapsed.components.seconds) * 1000.0) + (Double(elapsed.components.attoseconds) / 1e15))
                activePeers[peerKey]?.rttMilliseconds = max(1, ms)
            }

            let ourHandshake = PeerHandshake(infoHash: infoHash, peerID: peerID)
            let remoteHandshake: PeerHandshake
            if let preHandshake {
                remoteHandshake = preHandshake
                try await connection.sendHandshake(ourHandshake)
            } else {
                try await connection.sendHandshake(ourHandshake)
                remoteHandshake = try await connection.receiveHandshake()
            }

            guard remoteHandshake.infoHash == infoHash, remoteHandshake.peerID != peerID else {
                return
            }

            guard updatePeerHandshake(peerKey: peerKey, handshake: remoteHandshake) else {
                return
            }

            // BEP 10 extended handshake
            if remoteHandshake.supportsExtensions {
                let settings = settingsProvider()
                var exts: [String: UInt8] = [
                    "ut_metadata": ExtendedProtocol.localMetadataID,
                    "ut_holepunch": ExtendedProtocol.localHolepunchID
                ]
                if settings.enablePEX && metadata?.isPrivate != true {
                    exts["ut_pex"] = ExtendedProtocol.localPexID
                }
                let isUploadOnly = metadata != nil && isCompleteCached
                let extHs = ExtendedProtocol.Handshake(
                    extensions: exts,
                    metadataSize: metadata?.rawInfoBytes.count,
                    client: PeerID.clientName,
                    listenPort: listenPortProvider(),
                    uploadOnly: isUploadOnly
                )
                try await connection.send(
                    .extended(
                        id: ExtendedProtocol.handshakeID,
                        payload: extHs.encode(isPrivate: metadata?.isPrivate ?? false)
                    )
                )
            }

            // Send our bitfield immediately if we have metadata & pieces
            if metadata != nil && bitfield.setCount > 0 {
                try await connection.send(.bitfield(bitfield.wireData))
            }

            // Unchoke immediately if fewer than 4 active upload slots
            if activePeers.values.filter({ !$0.amChoking }).count < 4 {
                activePeers[peerKey]?.amChoking = false
                try await connection.send(.unchoke)
            }

            // Receive loop
            while !Task.isCancelled {
                let message = try await connection.receiveMessage()
                try await handlePeerMessage(peerKey: peerKey, message: message)
            }
        } catch {
            // Normal disconnect / timeout
        }
    }

    private func initiateHolepunchRendezvous(for target: PeerEndpoint) async {
        guard let relay = activePeers.values.first(where: { $0.endpoint != target && $0.remoteHolepunchID != nil }),
              let relayExtID = relay.remoteHolepunchID else { return }
        let msg = HolepunchMessage.rendezvous(host: target.host, port: target.port)
        try? await relay.connection.send(.extended(id: relayExtID, payload: msg.encode()))
        await activityLog?.log(.info, category: .peer, "BEP 55 sent rendezvous for \(target) via relay \(relay.endpoint)")
    }

    private func updatePeerHandshake(peerKey: String, handshake: PeerHandshake) -> Bool {
        guard var peer = activePeers[peerKey] else { return false }
        peer.peerID = handshake.peerID
        peer.clientName = PeerID.decodeClientName(from: handshake.peerID)
        let filter = BadClientFilter(enabled: settingsProvider().antiLeechEnabled)
        if let reason = filter.blockedReason(peerID: handshake.peerID, clientName: peer.clientName) {
            let conn = peer.connection
            let host = peer.endpoint.host
            bannedHosts.insert(host)
            removePeer(peerKey: peerKey)
            Task { [activityLog] in
                await conn.close()
                await activityLog?.log(.warning, category: .peer, "Anti-leech blocked \(peer.clientName) (\(host)): matched \(reason)")
            }
            return false
        }
        activePeers[peerKey] = peer
        return true
    }

    private func removePeer(peerKey: String) {
        guard let removed = activePeers.removeValue(forKey: peerKey) else { return }
        snapshotDirty = true
        if metadata != nil {
            piecePicker.removePeerBitfield(removed.bitfield)
        }
        for req in removed.inFlight {
            assignedPieces[req.pieceIndex]?.remove(req)
            if assignedPieces[req.pieceIndex]?.isEmpty == true {
                assignedPieces.removeValue(forKey: req.pieceIndex)
                if !bitfield.contains(req.pieceIndex) {
                    inProgressPieces.remove(req.pieceIndex)
                }
            }
        }
    }

    private func disconnectAllPeers() async {
        let peers = Array(activePeers.values)
        activePeers.removeAll()
        for peer in peers {
            peer.task?.cancel()
            await peer.connection.close()
        }
        inProgressPieces.removeAll()
        assignedPieces.removeAll()
        if let metadata {
            piecePicker = PiecePicker(pieceCount: metadata.pieceCount, strategy: strategy)
            piecePicker.updatePriorities(metadata: metadata, filePriorities: filePriorities)
        }
    }

    // MARK: - Message Handling

    private func handlePeerMessage(peerKey: String, message: PeerMessage) async throws {
        guard var peer = activePeers[peerKey] else { return }

        switch message {
        case .keepAlive:
            break

        case .choke:
            peer.peerChoking = true
            for req in peer.inFlight {
                assignedPieces[req.pieceIndex]?.remove(req)
                if assignedPieces[req.pieceIndex]?.isEmpty == true {
                    assignedPieces.removeValue(forKey: req.pieceIndex)
                    if !bitfield.contains(req.pieceIndex) {
                        inProgressPieces.remove(req.pieceIndex)
                    }
                }
            }
            peer.inFlight.removeAll()
            activePeers[peerKey] = peer

        case .unchoke:
            peer.peerChoking = false
            activePeers[peerKey] = peer
            try await scheduleRequests(for: peerKey)

        case .interested:
            peer.peerInterested = true
            activePeers[peerKey] = peer

        case .notInterested:
            peer.peerInterested = false
            activePeers[peerKey] = peer

        case .have(let index):
            if let metadata, index >= 0 && index < metadata.pieceCount {
                if !peer.bitfield.contains(index) {
                    peer.bitfield.set(index, true)
                    piecePicker.peerGainedPiece(index)
                }
                activePeers[peerKey] = peer
                try await evaluateInterest(for: peerKey)
                try await scheduleRequests(for: peerKey)
            }

        case .bitfield(let data):
            if let metadata, let parsed = Bitfield(count: metadata.pieceCount, wireData: data) {
                piecePicker.removePeerBitfield(peer.bitfield)
                peer.bitfield = parsed
                piecePicker.addPeerBitfield(parsed)
                activePeers[peerKey] = peer
                try await evaluateInterest(for: peerKey)
                try await scheduleRequests(for: peerKey)
            }

        case .request(let req):
            guard !peer.amChoking, let store = pieceStore, bitfield.contains(req.pieceIndex) else { return }
            guard req.length > 0 && req.length <= PeerProtocolConstants.maxBlockSize else { return }
            await globalUploadLimiter.consume(req.length)
            let block = try await store.readBlock(pieceIndex: req.pieceIndex, offset: req.offset, length: req.length)
            if !block.isEmpty {
                try await peer.connection.send(.piece(index: req.pieceIndex, begin: req.offset, block: block))
                sessionUploaded += Int64(block.count)
                totalUploaded += Int64(block.count)
                bytesUploadedThisTick += Int64(block.count)
                activePeers[peerKey]?.uploadedBytes += Int64(block.count)
                activePeers[peerKey]?.lastTickUp += Int64(block.count)
            }

        case .piece(let index, let begin, let block):
            guard let metadata, let store = pieceStore else { return }
            guard index >= 0, index < metadata.pieceCount else { return }
            let expectedPieceLen = metadata.lengthOfPiece(at: index)
            guard begin >= 0, begin <= expectedPieceLen, block.count <= expectedPieceLen - begin else { return }
            await globalDownloadLimiter.consume(block.count)

            let req = BlockRequest(pieceIndex: index, offset: begin, length: block.count)
            activePeers[peerKey]?.inFlight.remove(req)
            activePeers[peerKey]?.downloadedBytes += Int64(block.count)
            activePeers[peerKey]?.lastTickDown += Int64(block.count)
            assignedPieces[index]?.remove(req)
            sessionDownloaded += Int64(block.count)
            totalDownloaded += Int64(block.count)
            bytesDownloadedThisTick += Int64(block.count)
            pieceOwnerPeer[index] = peerKey

            if bitfield.contains(index) {
                // Late duplicate from endgame mode
                try await scheduleRequests(for: peerKey)
                return
            }

            var blockSet = completedBlocksPerPiece[index] ?? []
            blockSet.insert(begin)
            completedBlocksPerPiece[index] = blockSet

            let result: PieceStore.BlockWriteResult
            do {
                result = try await store.writeBlock(pieceIndex: index, offset: begin, data: block)
            } catch let storeError as PieceStoreError {
                // Gracefully pause on genuine write-time errors (e.g. ENOSPC / disk full)
                isPaused = true
                state = .error
                errorMessage = storeError.localizedDescription
                downloadRate = 0
                uploadRate = 0
                mainLoopTask?.cancel()
                mainLoopTask = nil
                await disconnectAllPeers()
                persistNow()
                return
            }
            switch result {
            case .incomplete:
                break

            case .verified:
                bitfield.set(index, true)
                if piecePicker.piecePriorities[index] > .skip {
                    cachedVerifiedBytes = min(cachedWantedBytes, cachedVerifiedBytes + Int64(metadata.lengthOfPiece(at: index)))
                    cachedCompletedWantedPieces += 1
                }
                inProgressPieces.remove(index)
                assignedPieces.removeValue(forKey: index)
                completedBlocksPerPiece.removeValue(forKey: index)
                pieceOwnerPeer.removeValue(forKey: index)

                // Broadcast `have` to all peers & cancel duplicate endgame requests
                let haveMsg = PeerMessage.have(pieceIndex: index)
                for otherID in activePeers.keys {
                    guard let other = activePeers[otherID] else { continue }
                    let dupes = other.inFlight.filter { $0.pieceIndex == index }
                    activePeers[otherID]?.inFlight.subtract(dupes)
                    Task {
                        try? await other.connection.send(haveMsg)
                        for dup in dupes {
                            try? await other.connection.send(.cancel(dup))
                        }
                    }
                }

                // Check completion
                if isCompleteCached, state != .seeding {
                    state = .seeding
                    completedAt = Date()
                    try? await pieceStore?.flushCache()
                    await pieceStore?.quarantineAllFilesIfEnabled()
                    let snap = makeSnapshot()
                    onCompleted(snap)
                    persistNow()
                    Task { [weak self] in
                        await self?.announceAllTrackers(event: .completed)
                    }
                }

            case .corrupt:
                inProgressPieces.remove(index)
                assignedPieces.removeValue(forKey: index)
                completedBlocksPerPiece.removeValue(forKey: index)
                let culpritID = pieceOwnerPeer.removeValue(forKey: index)
                if let culpritID, var culprit = activePeers[culpritID] {
                    culprit.badPieceStrikes += 1
                    activePeers[culpritID] = culprit
                    if culprit.badPieceStrikes >= 3 {
                        bannedHosts.insert(culprit.endpoint.host)
                        await activityLog?.log(.warning, category: .peer, "Banned peer \(culprit.endpoint.host) after 3 corrupt pieces")
                        await culprit.connection.close()
                    }
                }
            }

            // Re-evaluate interest & keep pipeline full
            _ = metadata
            try await scheduleRequests(for: peerKey)

        case .cancel:
            break

        case .port:
            break

        case .extended(let extID, let payload):
            try await handleExtended(peerKey: peerKey, extID: extID, payload: payload)
        }
    }

    private func handleExtended(peerKey: String, extID: UInt8, payload: Data) async throws {
        guard var peer = activePeers[peerKey] else { return }

        if extID == ExtendedProtocol.handshakeID {
            guard let hs = ExtendedProtocol.Handshake.decode(from: payload) else { return }
            peer.remoteMetadataID = hs.extensions["ut_metadata"]
            peer.remotePexID = hs.extensions["ut_pex"]
            peer.remoteHolepunchID = hs.extensions["ut_holepunch"]
            peer.isPartialSeed = hs.uploadOnly ?? false
            peer.remoteMetadataSize = hs.metadataSize
            if let client = hs.client, !client.isEmpty {
                peer.clientName = client
            }
            activePeers[peerKey] = peer

            // Kick off BEP 9 metadata download if this is a magnet link
            if metadata == nil,
               let remoteMetaID = hs.extensions["ut_metadata"],
               let size = hs.metadataSize,
               size > 0 && size <= 16_777_216 {
                if metadataBuffer == nil {
                    metadataTotalSize = size
                    metadataBuffer = Data(count: size)
                }
                let pieceCount = (size + PeerProtocolConstants.metadataPieceSize - 1) / PeerProtocolConstants.metadataPieceSize
                for p in 0..<pieceCount where !metadataPieceReceived.contains(p) {
                    let req = ExtendedProtocol.MetadataMessage.request(piece: p).encode()
                    try await peer.connection.send(.extended(id: remoteMetaID, payload: req))
                }
            }
        } else if extID == ExtendedProtocol.localMetadataID {
            guard let msg = ExtendedProtocol.MetadataMessage.decode(from: payload) else { return }
            switch msg {
            case .request(let piece):
                guard piece >= 0, let remoteID = peer.remoteMetadataID, let rawInfo = metadata?.rawInfoBytes else { return }
                let (start, mulOverflow) = piece.multipliedReportingOverflow(by: PeerProtocolConstants.metadataPieceSize)
                guard !mulOverflow, start >= 0, start < rawInfo.count else {
                    let rej = ExtendedProtocol.MetadataMessage.reject(piece: piece).encode()
                    try await peer.connection.send(.extended(id: remoteID, payload: rej))
                    return
                }
                let end = min(rawInfo.count, start + PeerProtocolConstants.metadataPieceSize)
                let slice = Data(rawInfo[start..<end])
                let reply = ExtendedProtocol.MetadataMessage.data(piece: piece, totalSize: rawInfo.count, bytes: slice).encode()
                try await peer.connection.send(.extended(id: remoteID, payload: reply))

            case .data(let piece, let totalSize, let bytes):
                guard metadata == nil, piece >= 0, totalSize > 0 && totalSize <= 16_777_216 else { return }
                let (offset, mulOverflow) = piece.multipliedReportingOverflow(by: PeerProtocolConstants.metadataPieceSize)
                guard !mulOverflow, offset >= 0, offset < totalSize else { return }
                let expectedPieceLen = min(PeerProtocolConstants.metadataPieceSize, totalSize - offset)
                guard bytes.count == expectedPieceLen else { return }
                if metadataBuffer == nil {
                    metadataTotalSize = totalSize
                    metadataBuffer = Data(count: totalSize)
                }
                guard totalSize == metadataTotalSize, var buf = metadataBuffer else { return }
                // Detach from actor storage before mutating so CoW refcount remains 1 (no full copy per 16 KiB piece).
                metadataBuffer = nil
                guard bytes.count <= buf.count - offset else {
                    metadataBuffer = buf
                    return
                }
                buf.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
                metadataPieceReceived.insert(piece)

                let needed = (totalSize + PeerProtocolConstants.metadataPieceSize - 1) / PeerProtocolConstants.metadataPieceSize
                if metadataPieceReceived.count >= needed {
                    await finalizeResolvedMetadata(rawInfo: buf)
                } else {
                    metadataBuffer = buf
                }

            case .reject:
                break
            }
        } else if extID == ExtendedProtocol.localPexID {
            // BEP 27: strictly ignore PEX on private torrents
            guard settingsProvider().enablePEX && metadata?.isPrivate != true else { return }
            guard let dict = try? BencodeDecoder().decode(payload) else { return }
            var found: [PeerEndpoint] = []
            if let added = dict["added"]?.dataValue {
                found.append(contentsOf: ExtendedProtocol.parseCompactIPv4Peers(added))
            }
            if let added6 = dict["added6"]?.dataValue {
                found.append(contentsOf: ExtendedProtocol.parseCompactIPv6Peers(added6))
            }
            if !found.isEmpty {
                addDiscoveredPeers(found, source: "PEX")
            }
        } else if extID == ExtendedProtocol.localHolepunchID {
            // BEP 55: Active NAT Holepunching negotiation (`ut_holepunch`)
            guard let msg = HolepunchMessage.decode(from: payload) else { return }
            switch msg {
            case .rendezvous(let host, let port):
                guard let requesterExtID = peer.remoteHolepunchID else { return }
                let targetEndpoint = PeerEndpoint(host: host, port: port)
                if let targetPeer = activePeers.values.first(where: { $0.endpoint == targetEndpoint }) {
                    if let targetExtID = targetPeer.remoteHolepunchID {
                        let toTarget = HolepunchMessage.connect(host: peer.endpoint.host, port: peer.endpoint.port)
                        let toRequester = HolepunchMessage.connect(host: host, port: port)
                        try? await targetPeer.connection.send(.extended(id: targetExtID, payload: toTarget.encode()))
                        try? await peer.connection.send(.extended(id: requesterExtID, payload: toRequester.encode()))
                        await activityLog?.log(.info, category: .peer, "BEP 55 relayed holepunch between \(peer.endpoint) and \(targetEndpoint)")
                    } else {
                        let err = HolepunchMessage.error(host: host, port: port, code: HolepunchMessage.ErrorCode.noSupport.rawValue)
                        try? await peer.connection.send(.extended(id: requesterExtID, payload: err.encode()))
                    }
                } else {
                    let err = HolepunchMessage.error(host: host, port: port, code: HolepunchMessage.ErrorCode.notConnected.rawValue)
                    try? await peer.connection.send(.extended(id: requesterExtID, payload: err.encode()))
                }

            case .connect(let host, let port):
                let target = PeerEndpoint(host: host, port: port)
                await activityLog?.log(.info, category: .peer, "BEP 55 holepunch connect request to \(target)")
                addDiscoveredPeers([target], source: "Holepunch")

            case .error(let host, let port, let code):
                await activityLog?.log(.warning, category: .peer, "BEP 55 holepunch error \(code) for \(host):\(port)")
            }
        }
    }

    private func finalizeResolvedMetadata(rawInfo: Data) async {
        // Step 1: Validate and decode bencoded info dictionary (retries from other peers on mismatch)
        let meta: TorrentMetadata
        do {
            meta = try TorrentMetadata.decodeFromInfoBytes(rawInfo, expectedHash: infoHash, trackers: magnetTrackers)
        } catch {
            self.metadataBuffer = nil
            self.metadataPieceReceived.removeAll()
            self.metadataTotalSize = nil
            return
        }

        self.metadata = meta
        self.displayName = meta.name
        self.bitfield = Bitfield(count: meta.pieceCount)
        self.filePriorities = Array(repeating: .normal, count: meta.files.count)
        var picker = PiecePicker(pieceCount: meta.pieceCount, strategy: strategy)
        picker.updatePriorities(metadata: meta, filePriorities: self.filePriorities)
        self.piecePicker = picker
        self.recomputeAccountingCaches(metadata: meta, bitfield: self.bitfield, picker: picker)
        self.metadataPersisted = false
        self.metadataBuffer = nil
        self.metadataPieceReceived.removeAll()

        // Resize peer bitfields to match resolved piece count
        for key in activePeers.keys {
            if let p = activePeers[key], p.bitfield.count == 0 {
                activePeers[key]?.bitfield = Bitfield(count: meta.pieceCount)
            }
        }

        // Step 2: Prepare files on disk (surface filesystem errors explicitly instead of retrying metadata)
        do {
            let s = settingsProvider()
            let store = try PieceStore(metadata: meta, destinationDirectory: destinationDirectory)
            await store.configureCache(
                limitBytes: s.diskCacheLimitMB * 1024 * 1024,
                useMemoryMappedReads: s.useMemoryMappedReads,
                applyQuarantine: s.applyQuarantine
            )
            try await store.prepareFiles()
            self.pieceStore = store
            self.state = isPaused ? .paused : .downloading
            self.errorMessage = nil
            if !isPaused {
                startWebSeedLoopIfNeeded()
            }
        } catch {
            self.isPaused = true
            self.state = .error
            self.errorMessage = error.localizedDescription
            self.mainLoopTask?.cancel()
            self.mainLoopTask = nil
            await disconnectAllPeers()
        }
        persistNow()
    }

    // MARK: - Piece Request Pipelining & Endgame

    private func evaluateInterest(for peerKey: String) async throws {
        guard var peer = activePeers[peerKey], metadata != nil else { return }
        let wants = piecePicker.nextPiece(have: bitfield, peerBitfield: peer.bitfield, inProgress: []) != nil
        if wants != peer.amInterested {
            peer.amInterested = wants
            activePeers[peerKey] = peer
            try await peer.connection.send(wants ? .interested : .notInterested)
        }
    }

    private func scheduleRequests(for peerKey: String) async throws {
        guard let metadata, let initialPeer = activePeers[peerKey], !initialPeer.peerChoking else { return }
        let maxPipeline = 32
        guard initialPeer.inFlight.count < maxPipeline else { return }

        if !initialPeer.amInterested {
            try await evaluateInterest(for: peerKey)
        }

        // Re-read peer state from actor storage around every await so concurrent choke/receive/disconnect
        // events are never clobbered by a stale value-type struct copy.
        while let current = activePeers[peerKey], !current.peerChoking, current.inFlight.count < maxPipeline {
            if let pieceIndex = piecePicker.nextPiece(have: bitfield, peerBitfield: current.bitfield, inProgress: inProgressPieces) {
                let requests = makeBlockRequests(metadata: metadata, pieceIndex: pieceIndex, excluding: completedBlocksPerPiece[pieceIndex] ?? [])
                if requests.isEmpty {
                    inProgressPieces.insert(pieceIndex)
                    continue
                }
                inProgressPieces.insert(pieceIndex)
                var aborted = false
                for req in requests {
                    guard let live = activePeers[peerKey], !live.peerChoking, live.inFlight.count < maxPipeline else {
                        aborted = true
                        break
                    }
                    activePeers[peerKey]?.inFlight.insert(req)
                    assignedPieces[pieceIndex, default: []].insert(req)
                    try await live.connection.send(.request(req))
                }
                if aborted { break }
            } else if piecePicker.shouldEnterEndgame(have: bitfield, inProgress: inProgressPieces) {
                // Endgame: duplicate missing blocks from in-flight pieces across idle unchoked peers
                var sentAny = false
                var aborted = false
                for pieceIndex in inProgressPieces {
                    guard let live = activePeers[peerKey], !live.peerChoking, live.inFlight.count < maxPipeline else {
                        aborted = true
                        break
                    }
                    guard live.bitfield.contains(pieceIndex) && !bitfield.contains(pieceIndex) else { continue }
                    let reqs = makeBlockRequests(metadata: metadata, pieceIndex: pieceIndex, excluding: completedBlocksPerPiece[pieceIndex] ?? [])
                    for req in reqs {
                        guard let cur = activePeers[peerKey], !cur.peerChoking, cur.inFlight.count < maxPipeline else {
                            aborted = true
                            break
                        }
                        if cur.inFlight.contains(req) { continue }
                        activePeers[peerKey]?.inFlight.insert(req)
                        assignedPieces[pieceIndex, default: []].insert(req)
                        try await cur.connection.send(.request(req))
                        sentAny = true
                    }
                    if aborted { break }
                }
                if aborted || !sentAny { break }
            } else {
                break
            }
        }
    }

    private func makeBlockRequests(metadata: TorrentMetadata, pieceIndex: Int, excluding receivedOffsets: Set<Int>) -> [BlockRequest] {
        let pieceLen = metadata.lengthOfPiece(at: pieceIndex)
        let blockSize = PeerProtocolConstants.standardBlockSize
        var out: [BlockRequest] = []
        var offset = 0
        while offset < pieceLen {
            if !receivedOffsets.contains(offset) {
                let len = min(blockSize, pieceLen - offset)
                out.append(BlockRequest(pieceIndex: pieceIndex, offset: offset, length: len))
            }
            offset += blockSize
        }
        return out
    }

    // MARK: - Persistence & Snapshots

    public func persistNow() {
        snapshotDirty = true
        let record = ResumeRecord(
            infoHashHex: infoHash.hexString,
            displayName: displayName,
            magnetURI: magnetURI,
            destinationDirectory: destinationDirectory,
            category: category,
            strategy: strategy,
            bitfield: metadata != nil ? bitfield : nil,
            filePriorities: filePriorities,
            totalDownloaded: totalDownloaded,
            totalUploaded: totalUploaded,
            isPaused: isPaused,
            addedAt: addedAt,
            completedAt: completedAt,
            hasTorrentMetadata: metadata != nil
        )
        // Metadata is immutable once resolved; emit the encoded .torrent payload only once per session.
        let torrentBytes: Data?
        if !metadataPersisted, let metadata {
            torrentBytes = metadata.encodeTorrentFile()
            metadataPersisted = true
        } else {
            torrentBytes = nil
        }
        onPersistNeeded(record, torrentBytes)
    }

    public func makeSnapshotIfNeeded(force: Bool = false) -> TorrentSnapshot? {
        let activelyTransferring = (
            state == .downloading
            || state == .fetchingMetadata
            || state == .checking
            || !activePeers.isEmpty
            || downloadRate > 0
            || uploadRate > 0
        )
        guard force || snapshotDirty || activelyTransferring else {
            return nil
        }
        return makeSnapshot()
    }

    public func makeSnapshot() -> TorrentSnapshot {
        snapshotDirty = false
        let verified = cachedVerifiedBytes
        let wanted = cachedWantedBytes
        let remaining = max(0, wanted - verified)
        let eta: TimeInterval? = (state == .downloading && downloadRate > 0)
            ? TimeInterval(remaining) / TimeInterval(downloadRate)
            : nil

        let availScore: Double
        if let metadata {
            if pieceMapDirty {
                var cells: [PieceCellState] = []
                cells.reserveCapacity(metadata.pieceCount)
                for i in 0..<metadata.pieceCount {
                    if bitfield.contains(i) {
                        cells.append(.complete)
                    } else if piecePicker.piecePriorities[i] == .skip {
                        cells.append(.skipped)
                    } else if inProgressPieces.contains(i) {
                        cells.append(.inProgress)
                    } else {
                        cells.append(.missing)
                    }
                }
                cachedPieceStates = cells
                cachedFileSnapshots = metadata.files.map { file in
                    let range = metadata.pieceRange(forFileAt: file.id)
                    var completed: Int64 = 0
                    for p in range where bitfield.contains(p) {
                        let pStart = metadata.byteOffsetOfPiece(at: p)
                        let pEnd = pStart + Int64(metadata.lengthOfPiece(at: p))
                        let overlapStart = max(pStart, file.offset)
                        let overlapEnd = min(pEnd, file.endOffset)
                        completed += max(0, overlapEnd - overlapStart)
                    }
                    let prio = file.id < filePriorities.count ? filePriorities[file.id] : .normal
                    return FileSnapshot(
                        id: file.id,
                        pathComponents: file.pathComponents,
                        relativePath: file.relativePath,
                        displayName: file.displayName,
                        length: file.length,
                        bytesCompleted: min(file.length, completed),
                        priority: prio
                    )
                }
                pieceMapDirty = false
            }
            let availSum = piecePicker.availability.reduce(0, +)
            availScore = metadata.pieceCount > 0 ? Double(availSum) / Double(metadata.pieceCount) : 0
        } else {
            if !cachedPieceStates.isEmpty { cachedPieceStates = [] }
            if !cachedFileSnapshots.isEmpty { cachedFileSnapshots = [] }
            pieceMapDirty = false
            availScore = 0
        }
        let pieceStates = cachedPieceStates
        let fileSnapshots = cachedFileSnapshots

        let geoIP: OfflineGeoIP?
        if activePeers.isEmpty {
            geoIP = nil
        } else {
            let geoPath = settingsProvider().geoIPDatabasePath.trimmingCharacters(in: .whitespacesAndNewlines)
            geoIP = geoPath.isEmpty ? nil : OfflineGeoIP.load(from: URL(fileURLWithPath: geoPath))
        }

        let peerSnaps = activePeers.values.map { p in
            var flags = ""
            if !p.peerChoking { flags += "D" }
            if !p.amChoking && p.peerInterested { flags += "U" }
            if p.amInterested { flags += "I" }
            if p.peerInterested { flags += "i" }
            if p.isPartialSeed { flags += "P" }
            if p.source == "Holepunch" { flags += "H" }
            else if p.remoteHolepunchID != nil { flags += "h" }
            let totalRate = p.downRate + p.upRate
            let overhead = totalRate > 0 ? max(64, Int64(Double(totalRate) * 0.04)) : 0
            let country = geoIP?.countryCode(for: p.endpoint.host)
            return PeerSnapshot(
                id: p.id,
                endpoint: p.endpoint,
                clientName: p.clientName,
                progress: p.bitfield.fractionComplete,
                downloadRate: p.downRate,
                uploadRate: p.upRate,
                flags: flags.isEmpty ? "—" : flags,
                source: p.source,
                rttMilliseconds: p.rttMilliseconds,
                countryCode: country,
                overheadBytesPerSec: overhead
            )
        }.sorted { $0.downloadRate > $1.downloadRate }

        let seedCount = activePeers.values.filter { $0.bitfield.isComplete && $0.bitfield.count > 0 }.count

        let trackerSnaps = trackerStates.map {
            TrackerSnapshot(
                url: $0.url,
                tier: $0.tier,
                status: $0.status,
                seeders: $0.seeders,
                leechers: $0.leechers,
                lastAnnounce: $0.lastAnnounce,
                nextAnnounce: $0.nextAnnounce
            )
        }

        return TorrentSnapshot(
            id: infoHash,
            name: displayName,
            state: state,
            errorMessage: errorMessage,
            destinationURL: destinationDirectory,
            category: category,
            isPrivate: metadata?.isPrivate ?? false,
            isMultiFile: metadata?.isMultiFile ?? false,
            strategy: strategy,
            totalLength: metadata?.totalLength ?? 0,
            wantedLength: wanted,
            verifiedBytes: verified,
            sessionDownloaded: sessionDownloaded,
            sessionUploaded: sessionUploaded,
            totalUploaded: totalUploaded,
            totalDownloaded: totalDownloaded,
            downloadRate: downloadRate,
            uploadRate: uploadRate,
            etaSeconds: eta,
            pieceCount: metadata?.pieceCount ?? 0,
            pieceLength: metadata?.pieceLength ?? 0,
            completedPieces: bitfield.setCount,
            pieceStates: pieceStates,
            connectedPeers: activePeers.count,
            connectedSeeds: seedCount,
            totalKnownPeers: knownPeers.count,
            availability: availScore,
            addedAt: addedAt,
            completedAt: completedAt,
            comment: metadata?.comment,
            magnetURI: magnetURI,
            override: override,
            files: fileSnapshots,
            peers: peerSnaps,
            trackers: trackerSnaps,
            speedHistory: speedHistory
        )
    }

    // MARK: - Helpers

    private var isCompleteCached: Bool {
        cachedWantedPieceCount > 0 && cachedCompletedWantedPieces == cachedWantedPieceCount
    }

    private static func computeAccounting(
        metadata: TorrentMetadata,
        bitfield: Bitfield,
        picker: PiecePicker
    ) -> (wantedBytes: Int64, verifiedBytes: Int64, wantedCount: Int, completedWanted: Int) {
        var wanted: Int64 = 0
        var verified: Int64 = 0
        var wantedCount = 0
        var completedWanted = 0
        for i in 0..<metadata.pieceCount where picker.piecePriorities[i] > .skip {
            let len = Int64(metadata.lengthOfPiece(at: i))
            wanted += len
            wantedCount += 1
            if bitfield.contains(i) {
                verified += len
                completedWanted += 1
            }
        }
        return (wanted, min(verified, wanted), wantedCount, completedWanted)
    }

    private func recomputeAccountingCaches(metadata: TorrentMetadata, bitfield: Bitfield, picker: PiecePicker) {
        let acct = Self.computeAccounting(metadata: metadata, bitfield: bitfield, picker: picker)
        cachedWantedBytes = acct.wantedBytes
        cachedVerifiedBytes = acct.verifiedBytes
        cachedWantedPieceCount = acct.wantedCount
        cachedCompletedWantedPieces = acct.completedWanted
        pieceMapDirty = true
        snapshotDirty = true
    }

    private func verifiedBytes() -> Int64 {
        cachedVerifiedBytes
    }

    private func wantedBytes() -> Int64 {
        cachedWantedBytes
    }
}
