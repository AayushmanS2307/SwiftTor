import Foundation
import Testing
@testable import TorrentCore
@testable import TorrentNetwork
@testable import TorrentEngine

@Suite("Next-Wave Backlog Tests")
struct NextWaveTests {
    @Test("SmartFilterRule evaluates compound size, ratio, private, and tag predicates")
    func smartFilterEvaluation() {
        let rule = SmartFilterRule(name: "Large Low Ratio", query: "size > 5 GB AND ratio < 1.0 AND tag = linux")
        let sixGB: Int64 = 6 * 1024 * 1024 * 1024
        let twoGB: Int64 = 2 * 1024 * 1024 * 1024
        #expect(rule.matches(totalBytes: sixGB, ratio: 0.4, progress: 0.8, isPrivate: false, state: "downloading", tags: ["linux"], category: "Software", name: "Ubuntu"))
        #expect(!rule.matches(totalBytes: twoGB, ratio: 0.4, progress: 0.8, isPrivate: false, state: "downloading", tags: ["linux"], category: "Software", name: "Alpine"))
        #expect(!rule.matches(totalBytes: sixGB, ratio: 1.5, progress: 1.0, isPrivate: false, state: "seeding", tags: ["linux"], category: "Software", name: "Ubuntu"))
        #expect(!rule.matches(totalBytes: sixGB, ratio: 0.2, progress: 0.5, isPrivate: false, state: "downloading", tags: ["media"], category: "Media", name: "Clip"))
    }

    @Test("FileTreeBuilder constructs collapsible folders with accurate sizes and filtering")
    func fileTreeBuilder() {
        let inputs = [
            FileTreeLeafInput(fileIndex: 0, pathComponents: ["Season 1", "Ep01.mkv"], length: 1000, completedBytes: 500, priority: .normal),
            FileTreeLeafInput(fileIndex: 1, pathComponents: ["Season 1", "Ep02.mkv"], length: 2000, completedBytes: 2000, priority: .high),
            FileTreeLeafInput(fileIndex: 2, pathComponents: ["README.txt"], length: 100, completedBytes: 0, priority: .skip)
        ]
        let tree = FileTreeBuilder.build(from: inputs)
        #expect(tree.count == 2)
        let folder = tree.first { $0.isFolder }!
        #expect(folder.name == "Season 1")
        #expect(folder.totalLength == 3000)
        #expect(folder.completedBytes == 2500)
        #expect(folder.leafIndices.count == 2)
        #expect(folder.prioritySummary == .high)

        let filtered = FileTreeBuilder.build(from: inputs, filter: "ep02")
        #expect(filtered.first?.children.count == 1)
    }

    @Test("ActivityLog maintains bounded newest-first entries")
    func activityLog() async {
        let log = ActivityLog(maxEntries: 50)
        await log.log(.info, category: .network, "Listening on 51413")
        await log.log(.warning, category: .tracker, "Tracker timeout")
        let snap = await log.snapshot()
        #expect(snap.count == 2)
        #expect(snap[0].level == .warning)
        await log.clear()
        #expect(await log.snapshot().isEmpty)
    }

    @Test("StatsStore persists lifetime bandwidth and detects unclean shutdown")
    func statsStorePersistence() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftTorStats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let s1 = StatsStore(baseDirectory: dir)
        _ = await s1.loadOnLaunch()
        await s1.record(downloadedDelta: 10_000, uploadedDelta: 4_000, downRate: 5_000, upRate: 2_000)
        await s1.save() // Intentionally do NOT call markCleanShutdown()

        let s2 = StatsStore(baseDirectory: dir)
        let loaded = await s2.loadOnLaunch()
        #expect(await s2.recoveredFromUncleanExit)
        #expect(loaded.lifetimeDownloaded == 10_000)
        #expect(loaded.peakDownloadRate == 5_000)

        await s2.markCleanShutdown()
        let s3 = StatsStore(baseDirectory: dir)
        _ = await s3.loadOnLaunch()
        #expect(!(await s3.recoveredFromUncleanExit))
    }

    @Test("UpdateChecker compares semantic versions correctly")
    func versionCompare() {
        #expect(UpdateChecker.compareVersions("1.2.0", "1.1.9") == .orderedDescending)
        #expect(UpdateChecker.compareVersions("1.0.0", "1.0.0") == .orderedSame)
        #expect(UpdateChecker.compareVersions("0.9.5", "1.0.0") == .orderedAscending)
    }

    @Test("LocalRESTServer serves built-in Web UI and enforces Bearer token on API")
    func webUIAndAuth() async throws {
        let server = LocalRESTServer()
        let port = try await server.start(
            port: 0,
            token: "secret123",
            statusProvider: { [] },
            actionHandler: { action, _ in action == "toggle-turtle" }
        )
        defer { Task { await server.stop() } }

        // Web UI root returns HTML 200
        let (htmlData, htmlResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)
        #expect((htmlResp as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: htmlData, as: UTF8.self).contains("SwiftTor Remote"))

        // Unauthenticated API returns 401
        let (_, unauthResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/api/v1/torrents")!)
        #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

        // Authenticated API returns 200
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/torrents")!)
        req.setValue("Bearer secret123", forHTTPHeaderField: "Authorization")
        let (_, authResp) = try await URLSession.shared.data(for: req)
        #expect((authResp as? HTTPURLResponse)?.statusCode == 200)
    }

    @Test("UTPMultiplexer binds UDP socket and tracks open/close connections")
    func utpMultiplexerLifecycle() async {
        let mux = UTPMultiplexer()
        let port = await mux.start(port: 0) { _, _ in }
        #expect(port > 0)
        let connID = await mux.openConnection(to: PeerEndpoint(host: "127.0.0.1", port: port))
        #expect(await mux.activeConnectionCount() >= 1)
        await mux.closeConnection(connectionID: connID)
        await mux.stop()
    }
}
