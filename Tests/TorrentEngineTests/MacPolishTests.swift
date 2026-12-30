import Foundation
import Testing
@testable import TorrentEngine

@Suite("macOS Security, Telemetry & Pairing Tests")
struct MacPolishTests {
    @Test("OfflineGeoIP parses CSV ranges and resolves country flags")
    func testOfflineGeoIP() {
        let csv = """
        # Sample ranges
        1.0.0.0,1.0.0.255,AU
        198.51.100.0,198.51.100.255,US
        203.0.113.0,203.0.113.255,JP
        """
        let db = OfflineGeoIP.parse(csv: csv)
        #expect(db.count == 3)
        #expect(db.countryCode(for: "198.51.100.42") == "US")
        #expect(db.countryCode(for: "203.0.113.9") == "JP")
        #expect(db.countryCode(for: "10.0.0.1") == nil)
        #expect(OfflineGeoIP.flagEmoji(for: "US") == "🇺🇸")
    }

    @Test("MacKeychain redacts secrets from JSON-serialized EngineSettings")
    func testKeychainRedaction() {
        var s = EngineSettings()
        s.restAPIToken = "super-secret"
        s.restTLSPassphrase = "tls-pass"
        s.prowlarrAPIKey = "prow-key"
        s.debridAPIKey = "debrid-key"
        s.socks5Password = "sock-pass"

        let redacted = MacKeychain.redactedCopy(of: s)
        #expect(redacted.restAPIToken.isEmpty)
        #expect(redacted.restTLSPassphrase.isEmpty)
        #expect(redacted.prowlarrAPIKey.isEmpty)
        #expect(redacted.debridAPIKey.isEmpty)
        #expect(redacted.socks5Password == nil)
    }

    @Test("StatsStore accumulates dailyHistory buckets for bar chart")
    func testStatsDailyHistory() async {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-stats-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let store = StatsStore(baseDirectory: tmp)
        _ = await store.loadOnLaunch()
        await store.record(downloadedDelta: 5_000_000, uploadedDelta: 1_500_000, downRate: 2_000_000, upRate: 500_000)
        let snap = await store.current()
        #expect(snap.dailyHistory.count == 1)
        #expect(snap.dailyHistory[0].downloaded == 5_000_000)
        #expect(snap.dailyHistory[0].uploaded == 1_500_000)
    }

    @Test("LocalRESTServer refuses LAN exposure without Bearer token")
    func testRESTServerLANSafety() async throws {
        let server = LocalRESTServer()
        _ = try await server.start(
            port: 0,
            token: "",
            allowLAN: true,
            statusProvider: { [] },
            actionHandler: { _, _ in true }
        )
        let lanActive = await server.isLANEnabled
        #expect(!lanActive)
        await server.stop()
    }

    @Test("CategoryTemplate preserves path and seeding ratio")
    func testCategoryTemplate() {
        let tpl = CategoryTemplate(category: "Media", saveDirectoryPath: "/tmp/Media", stopSeedingAtRatio: 1.5, stopSeedingAfterMinutes: 120)
        #expect(tpl.saveDirectoryURL?.path == "/tmp/Media")
        #expect(tpl.stopSeedingAtRatio == 1.5)
    }

    @Test("LiquidGlassConfig clamps intensity/angle/tint and round-trips Codable")
    func testLiquidGlassConfig() throws {
        let cfg = LiquidGlassConfig(
            enabled: true,
            style: .clear,
            intensity: 1.7,
            refractionAngle: 420.0,
            tintStrength: -0.4,
            wholeApp: true,
            sidebar: false,
            toolbar: false
        )
        #expect(cfg.intensity == 1.0)
        #expect(cfg.refractionAngle == 360.0)
        #expect(cfg.tintStrength == 0.0)
        let data = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(LiquidGlassConfig.self, from: data)
        #expect(decoded == cfg)
        #expect(decoded.style == .clear)
        #expect(decoded.wholeApp == true)
        #expect(decoded.toolbar == false)

        // Backward-compatible decode of legacy JSON missing refractionAngle/tintStrength/tintHex/toolbar.
        let legacyJSON = """
        {"enabled":true,"style":"frosted","intensity":0.6,"wholeApp":false,"sidebar":true,"torrentList":false,"inspector":true,"speedPill":true,"menuBar":true,"sheetsAndPanels":true}
        """.data(using: .utf8)!
        let legacy = try JSONDecoder().decode(LiquidGlassConfig.self, from: legacyJSON)
        #expect(legacy.intensity == 0.6)
        #expect(legacy.refractionAngle == 45.0)
        #expect(legacy.tintStrength == 0.20)
        #expect(legacy.tintHex == "")
        #expect(legacy.toolbar == true)
    }

    @Test("LiquidGlassPreset cases and tintHex normalization/sanitization")
    func testLiquidGlassPresetsAndTintHex() throws {
        #expect(LiquidGlassPreset.allCases == [.off, .subtle, .frosted, .crystalClear, .midnight])
        #expect(LiquidGlassPreset.off.config.enabled == false)
        #expect(LiquidGlassPreset.off.config.intensity == 0.0)
        #expect(LiquidGlassPreset.subtle.config.enabled == true)
        #expect(LiquidGlassPreset.frosted.config.style == .frosted)
        #expect(LiquidGlassPreset.crystalClear.config.style == .clear)
        #expect(LiquidGlassPreset.crystalClear.config.wholeApp == true)
        #expect(LiquidGlassPreset.midnight.config.tintHex == "#3B4CCA")

        #expect(LiquidGlassConfig.normalizeHex("") == "")
        #expect(LiquidGlassConfig.normalizeHex("   ") == "")
        #expect(LiquidGlassConfig.normalizeHex("#0f8") == "#00FF88")
        #expect(LiquidGlassConfig.normalizeHex("abc123") == "#ABC123")
        #expect(LiquidGlassConfig.normalizeHex(" #ff00aa ") == "#FF00AA")
        #expect(LiquidGlassConfig.normalizeHex("#ZZZZZZ") == "")
        #expect(LiquidGlassConfig.normalizeHex("#12345") == "")
        #expect(LiquidGlassConfig.normalizeHex("#12345678") == "")

        let custom = LiquidGlassConfig(tintHex: "  #3a9f1b ")
        #expect(custom.tintHex == "#3A9F1B")
        let decoded = try JSONDecoder().decode(LiquidGlassConfig.self, from: JSONEncoder().encode(custom))
        #expect(decoded.tintHex == "#3A9F1B")

        // EngineSettings backward-compatible decode without TLS fields.
        let minimalSettings = """
        {"listenPort":52000,"enableRestAPI":true}
        """.data(using: .utf8)!
        let decodedSettings = try JSONDecoder().decode(EngineSettings.self, from: minimalSettings)
        #expect(decodedSettings.listenPort == 52000)
        #expect(decodedSettings.enableRestAPI == true)
        #expect(decodedSettings.restUseTLS == false)
        #expect(decodedSettings.restTLSCertPath == "")
        #expect(decodedSettings.restTLSPassphrase == "")
    }

    @Test("qBittorrent v2 hash parsing handles all, empty, single, pipe-delimited, and encoded hashes")
    func testQBV2HashParsing() {
        #expect(LocalRESTServer.parseQBTorrentHashes(from: "") == nil)
        #expect(LocalRESTServer.parseQBTorrentHashes(from: "hashes=all") == nil)
        #expect(LocalRESTServer.parseQBTorrentHashes(from: "hashes=ALL") == nil)
        #expect(LocalRESTServer.parseQBTorrentHashes(from: "hashes=abc|all") == nil)
        #expect(LocalRESTServer.parseQBTorrentHashes(from: "hashes=0123abcd") == ["0123abcd"])
        #expect(LocalRESTServer.parseQBTorrentHashes(from: "hashes=aaa|bbb|ccc") == ["aaa", "bbb", "ccc"])
        #expect(LocalRESTServer.parseQBTorrentHashes(from: "hashes=aaa%7Cbbb") == ["aaa", "bbb"])
        #expect(LocalRESTServer.parseQBTorrentHashes(from: "", query: "hashes=111%7C222") == ["111", "222"])
    }

    @Test("REST multipart/form-data and JSON/raw .torrent upload parsing preserves binary bytes")
    func testRESTMultipartAndUploadParsing() throws {
        let boundary = "----SwiftTorBoundary123"
        let contentType = "multipart/form-data; boundary=\"\(boundary)\""
        let binaryTorrent = Data([0x64, 0x38, 0x3A, 0x61, 0x00, 0xFF, 0xFE, 0x65]) // non-UTF8 bytes

        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"torrents\"; filename=\"sample.torrent\"\r\n".utf8))
        body.append(Data("Content-Type: application/x-bittorrent\r\n\r\n".utf8))
        body.append(binaryTorrent)
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"category\"\r\n\r\n".utf8))
        body.append(Data("Media\r\n".utf8))
        body.append(Data("--\(boundary)--\r\n".utf8))

        // Ensure text field lookup does NOT accidentally return the preceding binary file part.
        #expect(LocalRESTServer.extractMultipartFormValue(named: "urls", contentType: contentType, body: body) == nil)
        #expect(LocalRESTServer.extractMultipartFormValue(named: "category", contentType: contentType, body: body) == "Media")

        let filePart = LocalRESTServer.extractMultipartPart(named: ["torrents", "file"], contentType: contentType, body: body)
        #expect(filePart?.filename == "sample.torrent")
        #expect(filePart?.data == binaryTorrent)

        // JSON base64 upload
        let jsonPayload = try JSONSerialization.data(withJSONObject: [
            "data": binaryTorrent.base64EncodedString(),
            "filename": "ubuntu.torrent",
            "category": "Software",
            "startPaused": true
        ])
        let jsonParsed = LocalRESTServer.parseUploadPayload(contentType: "application/json", body: jsonPayload)
        #expect(jsonParsed?.data == binaryTorrent)
        #expect(jsonParsed?.filename == "ubuntu.torrent")
        #expect(jsonParsed?.category == "Software")
        #expect(jsonParsed?.startPaused == true)

        // Raw binary `.torrent` upload
        let rawParsed = LocalRESTServer.parseUploadPayload(contentType: "application/x-bittorrent", body: binaryTorrent)
        #expect(rawParsed?.data == binaryTorrent)

        // Priority parsing
        #expect(LocalRESTServer.parseFilePriority("skip") == .skip)
        #expect(LocalRESTServer.parseFilePriority("HIGH") == .high)
        #expect(LocalRESTServer.parseFilePriority(1) == .low)
        #expect(LocalRESTServer.parseFilePriority("bogus") == nil)
        #expect(LocalRESTServer.parseFilePriority(true) == nil)
    }

    @Test("LocalRESTServer fails loudly when TLS is enabled without a valid PKCS#12 identity")
    func testRESTServerTLSFailsLoudly() async {
        let server = LocalRESTServer()
        var threw = false
        do {
            _ = try await server.start(
                port: 0,
                token: "tok",
                allowLAN: false,
                useTLS: true,
                tlsCertPath: "/nonexistent/missing.p12",
                tlsPassphrase: "wrong",
                statusProvider: { [] },
                actionHandler: { _, _ in true }
            )
        } catch {
            threw = true
            #expect(error.localizedDescription.contains("TLS"))
        }
        #expect(threw)
        let tlsEnabled = await server.isTLSEnabled
        #expect(!tlsEnabled)
        await server.stop()
    }

    @Test("LocalRESTServer serves live v1 endpoints, SSE events, glass sync, and enforces Bearer auth")
    func testRESTServerLiveEndpoints() async throws {
        let server = LocalRESTServer()
        let glassBox = GlassBox()
        let port = try await server.start(
            port: 0,
            token: "secret123",
            allowLAN: false,
            statusProvider: { [] },
            settingsProvider: {
                var s = EngineSettings()
                s.liquidGlass = glassBox.current
                return s
            },
            actionHandler: { _, _ in true },
            extendedActionHandler: { action in
                if case .updateGlass(let cfg) = action {
                    glassBox.current = cfg
                    return true
                }
                return true
            }
        )
        defer { Task { await server.stop() } }

        // Unauthorized request returns 401
        var unauthReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/torrents")!)
        unauthReq.timeoutInterval = 3
        let (_, unauthResp) = try await URLSession.shared.data(for: unauthReq)
        #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

        // POST + GET /api/v1/glass sync
        var postGlass = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/glass")!)
        postGlass.httpMethod = "POST"
        postGlass.setValue("Bearer secret123", forHTTPHeaderField: "Authorization")
        postGlass.setValue("application/json", forHTTPHeaderField: "Content-Type")
        postGlass.httpBody = try JSONEncoder().encode(LiquidGlassConfig(style: .clear, tintHex: " #12abef "))
        let (postData, postResp) = try await URLSession.shared.data(for: postGlass)
        #expect((postResp as? HTTPURLResponse)?.statusCode == 200)
        let saved = try JSONDecoder().decode(LiquidGlassConfig.self, from: postData)
        #expect(saved.style == .clear)
        #expect(saved.tintHex == "#12ABEF")

        // SSE /api/v1/events returns text/event-stream and first status frame
        var sseReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/events")!)
        sseReq.setValue("Bearer secret123", forHTTPHeaderField: "Authorization")
        sseReq.timeoutInterval = 4
        let (bytes, sseResp) = try await URLSession.shared.bytes(for: sseReq)
        let httpSSE = sseResp as? HTTPURLResponse
        #expect(httpSSE?.statusCode == 200)
        #expect(httpSSE?.value(forHTTPHeaderField: "Content-Type")?.contains("text/event-stream") == true)
        var gotDataLine = false
        for try await line in bytes.lines {
            if line.hasPrefix("data: ") {
                gotDataLine = line.contains("\"torrents\"")
                break
            }
        }
        #expect(gotDataLine)
    }

    @Test("Weekly Turtle schedule days, quota, seeding goal action, and daemon profiles decode safely")
    func testAutomationWaveSettings() throws {
        var s = EngineSettings()
        s.turtleScheduleEnabled = true
        s.turtleScheduleStartHour = 9
        s.turtleScheduleEndHour = 18
        s.turtleScheduleDays = [2, 3, 4, 5, 6] // Mon–Fri
        s.monthlyQuotaGB = 500
        s.seedingGoalAction = .moveToArchive
        s.archiveDirectoryPath = "/tmp/Archive"
        s.remoteDaemonProfiles = [RemoteDaemonProfile(name: "NAS", urlString: "http://nas.local:8089", hasToken: true)]

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let monNoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 12))!
        let sunNoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 12))!
        #expect(s.isTurtleScheduleActive(at: monNoon, calendar: cal) == true)
        #expect(s.isTurtleScheduleActive(at: sunNoon, calendar: cal) == false)

        let encoded = try JSONEncoder().encode(s)
        let decoded = try JSONDecoder().decode(EngineSettings.self, from: encoded)
        #expect(decoded.monthlyQuotaGB == 500)
        #expect(decoded.seedingGoalAction == .moveToArchive)
        #expect(decoded.remoteDaemonProfiles.count == 1)
    }

    @Test("ResumeStore keeps rolling last 5 redacted settings backups")
    func testRollingSettingsBackups() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-backup-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ResumeStore(baseDirectory: dir)
        var s = EngineSettings()
        for i in 1...8 {
            s.maxPeersPerTorrent = 20 + i
            await store.saveSettings(s)
        }
        let backups = await store.listSettingsBackups()
        #expect(backups.count == 5)
        let restored = await store.restoreSettingsBackup(url: backups[0])
        #expect(restored != nil)
    }

    @Test("LocalStreamingServer converts SRT to VTT and builds M3U playlists")
    func testStreamingHelpers() {
        let srt = "1\r\n00:00:01,500 --> 00:00:03,250\r\nHello world\r\n"
        let vtt = LocalStreamingServer.convertSRTToVTT(srt)
        #expect(vtt.hasPrefix("WEBVTT\n\n"))
        #expect(vtt.contains("00:00:01.500 --> 00:00:03.250"))

        let m3u = LocalStreamingServer.buildM3UPlaylist(port: 9001, infoHashHex: "abcd", fileCount: 2)
        #expect(m3u.hasPrefix("#EXTM3U\n"))
        #expect(m3u.contains("http://127.0.0.1:9001/stream/abcd/0"))
        #expect(m3u.contains("http://127.0.0.1:9001/stream/abcd/1"))

        // Non-UTF-8 Windows-1252 subtitle decodes cleanly instead of returning nil.
        let win1252 = "Café — 00:00:01,000 --> 00:00:02,000".data(using: .windowsCP1252)!
        #expect(LocalStreamingServer.decodeSubtitleText(win1252)?.contains("Café") == true)
    }

    @Test("MacKeychain redacts remoteDaemonToken alongside all other secrets")
    func testRemoteDaemonTokenRedacted() {
        var s = EngineSettings()
        s.remoteDaemonToken = "top-secret-daemon-token"
        let redacted = MacKeychain.redactedCopy(of: s)
        #expect(redacted.remoteDaemonToken.isEmpty)
    }

    @Test("ResumeStore rapid backups keep strictly the newest 5 snapshots")
    func testRapidBackupOrdering() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-rapid-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ResumeStore(baseDirectory: dir)
        var s = EngineSettings()
        for i in 1...8 {
            s.maxPeersPerTorrent = 10 + i
            await store.saveSettings(s)
        }
        let backups = await store.listSettingsBackups()
        #expect(backups.count == 5)
        let newest = await store.restoreSettingsBackup(url: backups[0])
        // The backup taken right before save #8 contains value 17.
        #expect(newest?.maxPeersPerTorrent == 17)
    }

    @Test("ThemeConfig round-trips, preserves legacy settings decoding, and computes WCAG contrast")
    func testThemesAndContrast() throws {
        // Default theme config
        let def = ThemeConfig()
        #expect(def.theme == .system)
        #expect(def.contrast == .standard)
        #expect(def.contrastBoost == 0.0)
        #expect(def.followSystemContrast == true)
        #expect(def.customAccentHex == "")

        // Round-trip Codable with custom theme, contrast boost, and normalized 3-digit hex accent
        let cfg = ThemeConfig(
            theme: .oled,
            contrast: .high,
            contrastBoost: 1.4,
            followSystemContrast: false,
            customAccentHex: "#0af"
        )
        #expect(cfg.contrastBoost == 1.0)
        #expect(cfg.customAccentHex == "#00AAFF")
        let encoded = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(ThemeConfig.self, from: encoded)
        #expect(decoded == cfg)

        // Legacy JSON missing "theme" decodes cleanly to default ThemeConfig
        let legacySettings = "{}".data(using: .utf8)!
        let decodedSettings = try JSONDecoder().decode(EngineSettings.self, from: legacySettings)
        #expect(decodedSettings.theme == ThemeConfig())

        // Follow system contrast bumps effective boost to >= 0.5 when macOS Increase Contrast is on
        let std = ThemeConfig(theme: .graphite, contrast: .standard, contrastBoost: 0.0, followSystemContrast: true)
        #expect(std.effectiveBoost(systemHighContrast: false) == 0.0)
        #expect(std.effectiveBoost(systemHighContrast: true) == 0.5)

        // Higher contrast increases border width, secondary text contrast ratio, and every theme achieves AA+
        let lowP = std.resolvedPalette(systemIsDark: true, systemHighContrast: false)
        let highP = ThemeConfig(theme: .graphite, contrast: .high, contrastBoost: 1.0, followSystemContrast: true)
            .resolvedPalette(systemIsDark: true, systemHighContrast: false)
        #expect(highP.borderWidth > lowP.borderWidth)
        #expect(highP.secondaryContrastRatio > lowP.secondaryContrastRatio)
        for theme in AppTheme.allCases {
            let p = ThemeConfig(theme: theme, contrast: .standard).resolvedPalette(systemIsDark: theme.isDark ?? true, systemHighContrast: false)
            #expect(p.textContrastRatio >= 4.5, "Expected AA contrast for \(theme.rawValue), got \(p.textContrastRatio)")
        }
    }
}

private final class GlassBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _cfg = LiquidGlassConfig()
    var current: LiquidGlassConfig {
        get { lock.lock(); defer { lock.unlock() }; return _cfg }
        set { lock.lock(); defer { lock.unlock() }; _cfg = newValue }
    }
}
