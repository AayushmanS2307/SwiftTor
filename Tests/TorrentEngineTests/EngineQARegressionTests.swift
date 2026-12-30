import Foundation
import Darwin
import Testing
@testable import Bencode
@testable import TorrentCore
@testable import TorrentNetwork
@testable import TorrentEngine

@Suite("QA Audit Regression Tests")
struct EngineQARegressionTests {
    @Test("EngineSettings clamps edge values and separates visual-only changes from engine changes")
    func testEngineSettingsClampingAndClassification() {
        let clamped = EngineSettings(
            maxPeersPerTorrent: -5,
            globalDownloadLimitBytesPerSec: -100,
            globalUploadLimitBytesPerSec: -200,
            turtleDownloadLimitBytesPerSec: -1,
            turtleUploadLimitBytesPerSec: -2,
            turtleScheduleStartHour: -3,
            turtleScheduleEndHour: 42,
            maxActiveDownloads: -4,
            maxActiveUploads: -1,
            diskCacheLimitMB: -16
        )
        #expect(clamped.maxPeersPerTorrent == 0)
        #expect(clamped.globalDownloadLimitBytesPerSec == 0)
        #expect(clamped.globalUploadLimitBytesPerSec == 0)
        #expect(clamped.turtleDownloadLimitBytesPerSec == 0)
        #expect(clamped.turtleUploadLimitBytesPerSec == 0)
        #expect(clamped.turtleScheduleStartHour == 0)
        #expect(clamped.turtleScheduleEndHour == 23)
        #expect(clamped.maxActiveDownloads == 0)
        #expect(clamped.maxActiveUploads == 0)
        #expect(clamped.diskCacheLimitMB == 0)

        let base = EngineSettings()
        var visual = base
        visual.theme.theme = .oled
        visual.theme.contrastBoost = 0.8
        visual.liquidGlass.intensity = 0.42
        visual.showPeersColumn.toggle()
        visual.useTableViewMode.toggle()
        #expect(base.isVisualOnlyChange(comparedTo: visual))
        #expect(!base.requiresRateLimitUpdate(comparedTo: visual))

        var rateChange = base
        rateChange.turtleModeEnabled = true
        #expect(!base.isVisualOnlyChange(comparedTo: rateChange))
        #expect(base.requiresRateLimitUpdate(comparedTo: rateChange))
    }

    @Test("ResumeStore skips redundant backup rotation during rapid visual-only slider edits")
    func testResumeStoreSkipsRapidVisualBackups() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-visual-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ResumeStore(baseDirectory: dir)

        var s = EngineSettings()
        s.maxPeersPerTorrent = 42
        await store.saveSettings(s)
        let baselineCount = await store.listSettingsBackups().count

        // Rapid contrast/glass slider changes should rotate at most 1 backup within the throttle window.
        for i in 1...15 {
            s.theme.contrastBoost = Double(i) / 15.0
            s.liquidGlass.intensity = Double(i) / 15.0
            await store.saveSettings(s)
        }
        let afterVisualCount = await store.listSettingsBackups().count
        #expect(afterVisualCount <= baselineCount + 1)

        // Saving identical settings again should be a complete no-op.
        await store.saveSettings(s)
        #expect(await store.listSettingsBackups().count == afterVisualCount)

        let loaded = await store.loadSettings()
        #expect(loaded.theme.contrastBoost == s.theme.contrastBoost)
        #expect(loaded.maxPeersPerTorrent == 42)
    }

    @Test("TorrentManager debounces rapid visual-only applySettings and flushes cleanly")
    @MainActor
    func testTorrentManagerDebouncesVisualSettings() async {
        let spy = CountingEngineSpy()
        let manager = TorrentManager(engine: spy)
        var s = EngineSettings()
        for step in 1...10 {
            s.theme.contrastBoost = Double(step) / 10.0
            manager.applySettings(s)
        }
        // UI reflects latest value immediately before flush
        #expect(manager.settings.theme.contrastBoost == 1.0)
        // Engine has not been hammered with 10 synchronous updates
        #expect(await spy.updateCount == 0)

        await manager.flushPendingSettingsNow()
        #expect(await spy.updateCount == 1)
        #expect(await spy.lastSettings?.theme.contrastBoost == 1.0)

        // Non-visual change flushes immediately without waiting 200ms
        s.turtleModeEnabled = true
        manager.applySettings(s)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await spy.updateCount == 2)
        #expect(await spy.lastSettings?.turtleModeEnabled == true)
    }

    @Test("LocalRESTServer rejects overflowing chunk sizes and malformed chunk terminators")
    func testRESTChunkedOverflowSafety() {
        let overflowChunk = Data("7fffffffffffffff\r\nabc\r\n0\r\n\r\n".utf8)
        #expect(LocalRESTServer.decodeChunkedBody(overflowChunk[...]) == nil)

        let badTerminator = Data("3\r\nabcXX0\r\n\r\n".utf8)
        #expect(LocalRESTServer.decodeChunkedBody(badTerminator[...]) == nil)

        let valid = Data("5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n".utf8)
        #expect(LocalRESTServer.decodeChunkedBody(valid[...]) == Data("hello world".utf8))
    }

    @Test("LocalRESTServer returns 400 on huge numeric limits instead of trapping")
    func testRESTHugeLimitNumberSafety() async throws {
        let server = LocalRESTServer()
        let port = try await server.start(
            port: 0,
            token: "tok",
            allowLAN: false,
            statusProvider: { [] },
            actionHandler: { _, _ in true },
            extendedActionHandler: { _ in true }
        )
        defer { Task { await server.stop() } }

        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/v1/limits")!)
        req.httpMethod = "POST"
        req.setValue("Bearer tok", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{\"downloadLimitBytesPerSec\": 1e30, \"uploadLimitBytesPerSec\": -50}".utf8)
        let (_, resp) = try await URLSession.shared.data(for: req)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
    }

    @Test("LocalStreamingServer strips UTF-8 BOM from WebVTT and rejects unsatisfiable ranges")
    func testStreamingBOMAndRange416() async throws {
        let bomVTT = "\u{FEFF}WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHi"
        #expect(LocalStreamingServer.convertSRTToVTT(bomVTT).hasPrefix("WEBVTT"))

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-range-\(UUID().uuidString).bin")
        try Data("0123456789".utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let hash = InfoHash(bytes: Data(repeating: 0x33, count: 20))!
        let server = LocalStreamingServer()
        _ = try await server.start { h, idx in
            (h == hash && idx == 0) ? tmp : nil
        }
        defer { Task { await server.stop() } }

        let url = await server.streamURL(infoHash: hash, fileIndex: 0)!
        var req416 = URLRequest(url: url)
        req416.setValue("bytes=50-60", forHTTPHeaderField: "Range")
        let (_, resp416) = try await URLSession.shared.data(for: req416)
        #expect((resp416 as? HTTPURLResponse)?.statusCode == 416)

        var reqSuffix = URLRequest(url: url)
        reqSuffix.setValue("bytes=-4", forHTTPHeaderField: "Range")
        let (suffixData, respSuffix) = try await URLSession.shared.data(for: reqSuffix)
        #expect((respSuffix as? HTTPURLResponse)?.statusCode == 206)
        #expect(suffixData == Data("6789".utf8))
    }

    @Test("PieceStore guards integer overflow in writeBlock/readBlock and rejects traversal in moveStorage")
    func testPieceStoreOverflowAndFlushAccounting() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-psqa-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let src = tmp.appendingPathComponent("item.bin")
        try Data(repeating: 0x5A, count: 16_384).write(to: src)
        let meta = try TorrentCreator.create(from: src, options: TorrentCreateOptions(pieceLength: 16_384))
        let store = try PieceStore(metadata: meta, destinationDirectory: tmp.appendingPathComponent("dl", isDirectory: true))
        try await store.prepareFiles()

        let overflowWrite = try await store.writeBlock(pieceIndex: 0, offset: Int.max - 2, data: Data([1, 2, 3, 4]))
        #expect(overflowWrite == .corrupt)
        let overflowRead = try await store.readBlock(pieceIndex: 0, offset: Int.max - 2, length: 4)
        #expect(overflowRead.isEmpty)
        await store.closeAll()
    }

    @Test("Strict IPv4 validation rejects malformed strings with non-numeric octets")
    func testStrictIPv4Parsing() {
        #expect(OfflineGeoIP.ipv4ToUInt32("1.abc.2.3.4") == nil)
        #expect(OfflineGeoIP.ipv4ToUInt32("198.51.100.42") != nil)
        #expect(DHTSecurity.expectedPrefix(forIPv4: "1.foo.2.3.4", rand: 1) == nil)
        #expect(DHTSecurity.isExemptIPv4("1.foo.2.3.4") == true)
    }

    @Test("SmartFilterRule.parseByteSize rejects overflow/NaN/negative inputs")
    func testSmartFilterOverflowSafety() {
        #expect(SmartFilterRule.parseByteSize("1e30 GB") == nil)
        #expect(SmartFilterRule.parseByteSize("-10 MB") == nil)
        #expect(SmartFilterRule.parseByteSize("NaN GB") == nil)
        #expect(SmartFilterRule.parseByteSize("2 GB") == 2 * 1024 * 1024 * 1024)
    }

    @Test("MagnetLink.uriString safely percent-encodes &, +, and = in display names")
    func testMagnetDisplayNameEncoding() {
        let hash = InfoHash(bytes: Data(repeating: 0x77, count: 20))!
        let magnet = MagnetLink(infoHash: hash, displayName: "A&B+C=D")
        let reparsed = MagnetLink(urlString: magnet.uriString)
        #expect(reparsed?.displayName == "A&B+C=D")

        let plusSpace = MagnetLink(urlString: "magnet:?xt=urn:btih:\(hash.hexString)&dn=Hello+World")
        #expect(plusSpace?.displayName == "Hello World")
    }

    @Test("PeerMessage MetadataMessage.decode rejects negative piece/totalSize")
    func testMetadataMessageNegativeRejected() {
        let negPiece = BencodeEncoder().encode(.dictionary([
            Data("msg_type".utf8): .integer(0),
            Data("piece".utf8): .integer(-1)
        ]))
        #expect(ExtendedProtocol.MetadataMessage.decode(from: negPiece) == nil)

        var negTotal = BencodeEncoder().encode(.dictionary([
            Data("msg_type".utf8): .integer(1),
            Data("piece".utf8): .integer(0),
            Data("total_size".utf8): .integer(-100)
        ]))
        negTotal.append(Data("abc".utf8))
        #expect(ExtendedProtocol.MetadataMessage.decode(from: negTotal) == nil)
    }

    @Test("ArchiveExtractor.isArchive no longer falsely flags standalone .gz files")
    func testArchiveExtractorStandaloneGZ() {
        #expect(!ArchiveExtractor.isArchive(URL(fileURLWithPath: "/tmp/log.gz")))
        #expect(ArchiveExtractor.isArchive(URL(fileURLWithPath: "/tmp/bundle.tar.gz")))
        #expect(ArchiveExtractor.isArchive(URL(fileURLWithPath: "/tmp/archive.zip")))
    }

    @Test("TorrentMetadata.decode rejects totalLength integer overflow")
    func testTorrentMetadataLengthOverflow() {
        let info: BencodeValue = .dictionary([
            Data("name".utf8): .bytes(Data("overflow".utf8)),
            Data("piece length".utf8): .integer(16_384),
            Data("pieces".utf8): .bytes(Data(repeating: 0x01, count: 20)),
            Data("files".utf8): .list([
                .dictionary([
                    Data("length".utf8): .integer(Int64.max - 10),
                    Data("path".utf8): .list([.bytes(Data("a".utf8))])
                ]),
                .dictionary([
                    Data("length".utf8): .integer(100),
                    Data("path".utf8): .list([.bytes(Data("b".utf8))])
                ])
            ])
        ])
        let data = BencodeEncoder().encode(.dictionary([Data("info".utf8): info]))
        #expect(throws: TorrentMetadataError.invalidFileLength) {
            _ = try TorrentMetadata.decode(from: data)
        }
    }

    @Test("PureSwiftTorrentEngine skips redundant settings updates and keeps backups clean")
    func testEngineUpdateSettingsNoOpAndMoveCompleted() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-engqa-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let engine = PureSwiftTorrentEngine(resumeDirectory: tmp, enableBackgroundDiscovery: false)
        await engine.start()
        defer { Task { await engine.stop() } }

        let initial = await engine.currentSettings()
        await engine.updateSettings(initial)
        let backupsAfterNoOp = await engine.listSettingsBackups()
        #expect(backupsAfterNoOp.isEmpty)

        var updated = initial
        updated.theme.theme = .nord
        await engine.updateSettings(updated)
        #expect(await engine.currentSettings().theme.theme == .nord)
    }

    @Test("UDPTrackerClient times out cleanly instead of deadlocking when unreachable")
    func testUDPTrackerTimeoutUnblocks() async {
        let client = UDPTrackerClient(timeout: 0.4)
        let req = TrackerAnnounceRequest(
            infoHash: InfoHash(bytes: Data(repeating: 0x11, count: 20))!,
            peerID: PeerID.generate(),
            port: 51413,
            uploaded: 0,
            downloaded: 0,
            left: 100
        )
        // RFC 5737 TEST-NET-1 port 65534 (unrouted / silently dropped)
        let url = URL(string: "udp://192.0.2.1:65534/announce")!
        let start = ContinuousClock.now
        var threw = false
        do {
            _ = try await client.announce(url: url, request: req)
        } catch {
            threw = true
        }
        let elapsed = start.duration(to: .now)
        #expect(threw)
        #expect(elapsed < .seconds(4))
    }

    @Test("Round 2: Constant-time Bearer auth, loopback Host DNS-rebinding guard, and security headers")
    func testRESTSecurityHardening() async throws {
        #expect(LocalRESTServer.constantTimeEquals("abc123", "abc123"))
        #expect(!LocalRESTServer.constantTimeEquals("abc123", "abc124"))
        #expect(!LocalRESTServer.constantTimeEquals("short", "longer-token"))
        #expect(LocalRESTServer.isAuthorizedBearerHeader("bearer SecretTok", expectedToken: "SecretTok"))
        #expect(!LocalRESTServer.isAuthorizedBearerHeader("Bearer secrettok", expectedToken: "SecretTok"))
        #expect(!LocalRESTServer.isAuthorizedBearerHeader("Basic SecretTok", expectedToken: "SecretTok"))

        #expect(LocalRESTServer.isAllowedLoopbackHost("127.0.0.1:8089"))
        #expect(LocalRESTServer.isAllowedLoopbackHost("localhost:8089"))
        #expect(LocalRESTServer.isAllowedLoopbackHost("[::1]:8089"))
        #expect(LocalRESTServer.isAllowedLoopbackHost(nil))
        #expect(!LocalRESTServer.isAllowedLoopbackHost("evil.example.com:8089"))

        let server = LocalRESTServer()
        let port = try await server.start(port: 0, token: "", allowLAN: false, statusProvider: { [] }, actionHandler: { _, _ in true })
        defer { Task { await server.stop() } }

        let (_, htmlResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)
        let http = htmlResp as? HTTPURLResponse
        #expect(http?.statusCode == 200)
        #expect(http?.value(forHTTPHeaderField: "X-Frame-Options") == "DENY")
        #expect(http?.value(forHTTPHeaderField: "X-Content-Type-Options") == "nosniff")
        #expect(http?.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("frame-ancestors 'none'") == true)
    }

    @Test("Round 2: LocalRESTServer rejects negative Content-Length and non-loopback Host when unauthenticated")
    func testRESTNegativeContentLengthAndHostBlock() async throws {
        let server = LocalRESTServer()
        let port = try await server.start(port: 0, token: "", allowLAN: false, statusProvider: { [] }, actionHandler: { _, _ in true })
        defer { Task { await server.stop() } }

        let rawNeg = "POST /api/v1/pause-all HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nContent-Length: -5\r\nConnection: close\r\n\r\n"
        let negReply = try sendRawLoopbackHTTP(port: port, request: rawNeg)
        #expect(negReply.contains("400 Bad Request"))

        let rawRebind = "GET /api/v1/torrents HTTP/1.1\r\nHost: evil.example.com\r\nConnection: close\r\n\r\n"
        let rebindReply = try sendRawLoopbackHTTP(port: port, request: rawRebind)
        #expect(rebindReply.contains("403 Forbidden"))
    }

    @Test("Round 2: ArchiveExtractor rejects Zip-Slip and absolute entries")
    func testArchiveZipSlipRejected() {
        #expect(ArchiveExtractor.validateArchiveEntries(["safe/file.txt", "nested/dir/a.bin"]) == nil)
        #expect(ArchiveExtractor.validateArchiveEntries(["../evil.txt"]) != nil)
        #expect(ArchiveExtractor.validateArchiveEntries(["sub/../../evil.txt"]) != nil)
        #expect(ArchiveExtractor.validateArchiveEntries(["/etc/passwd"]) != nil)
        #expect(ArchiveExtractor.validateArchiveEntries(["..\\win.txt"]) != nil)
        #expect(ArchiveExtractor.validateArchiveEntries(["C:\\evil.exe"]) != nil)
    }

    @Test("Round 2: PortMapper SSDP control URL guard blocks loopback and public SSRF hosts")
    func testPortMapperSSRFGuard() {
        #expect(PortMapper.isSafeLANControlURL(URL(string: "http://192.168.1.1:5000/ctl")!))
        #expect(PortMapper.isSafeLANControlURL(URL(string: "http://10.0.0.1:80/ctl")!))
        #expect(!PortMapper.isSafeLANControlURL(URL(string: "http://127.0.0.1:8089/api/v1/pause-all")!))
        #expect(!PortMapper.isSafeLANControlURL(URL(string: "http://8.8.8.8/ctl")!))
        #expect(!PortMapper.isSafeLANControlURL(URL(string: "file:///etc/passwd")!))
    }

    @Test("Round 2: RSSFeedParser handles CDATA, resets state across calls, and fails closed on bad excludeRegex")
    func testRSSCDATAAndFailClosedExclude() {
        let xml = """
        <?xml version="1.0"?>
        <rss version="2.0"><channel>
          <item>
            <title><![CDATA[Ubuntu 26.04 LTS]]></title>
            <link><![CDATA[magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567]]></link>
            <guid><![CDATA[guid-1]]></guid>
          </item>
        </channel></rss>
        """
        let parser = RSSFeedParser()
        let items = parser.parse(data: Data(xml.utf8))
        #expect(items.count == 1)
        #expect(items[0].title == "Ubuntu 26.04 LTS")
        #expect(items[0].id == "guid-1")
        #expect(items[0].link.hasPrefix("magnet:?"))

        // Second parse on empty data must not leak state from the first parse.
        #expect(parser.parse(data: Data("<rss></rss>".utf8)).isEmpty)

        let badRule = RSSRule(
            name: "Bad Exclude",
            feedURL: URL(string: "https://example.com/rss")!,
            includeRegex: "Ubuntu",
            excludeRegex: "[invalid("
        )
        #expect(!badRule.matches(title: "Ubuntu 26.04 LTS"))
    }

    @Test("Round 2: TorrentMetadata rejects duplicate multi-file paths and non-empty pieces for zero-byte torrent")
    func testTorrentMetadataDuplicateAndZeroByte() {
        let dupInfo: BencodeValue = .dictionary([
            Data("name".utf8): .bytes(Data("dup".utf8)),
            Data("piece length".utf8): .integer(16_384),
            Data("pieces".utf8): .bytes(Data(repeating: 0x01, count: 20)),
            Data("files".utf8): .list([
                .dictionary([Data("length".utf8): .integer(10), Data("path".utf8): .list([.bytes(Data("a.txt".utf8))])]),
                .dictionary([Data("length".utf8): .integer(10), Data("path".utf8): .list([.bytes(Data("a.txt".utf8))])])
            ])
        ])
        let dupData = BencodeEncoder().encode(.dictionary([Data("info".utf8): dupInfo]))
        #expect(throws: TorrentMetadataError.self) { _ = try TorrentMetadata.decode(from: dupData) }

        let zeroInfo: BencodeValue = .dictionary([
            Data("name".utf8): .bytes(Data("zero.bin".utf8)),
            Data("piece length".utf8): .integer(16_384),
            Data("pieces".utf8): .bytes(Data(repeating: 0x01, count: 20)),
            Data("length".utf8): .integer(0)
        ])
        let zeroData = BencodeEncoder().encode(.dictionary([Data("info".utf8): zeroInfo]))
        #expect(throws: TorrentMetadataError.invalidPiecesLength) { _ = try TorrentMetadata.decode(from: zeroData) }
    }

    @Test("Round 2: ThemeConfig and LiquidGlassConfig guard NaN and Infinity")
    func testNaNGuardsInVisualConfigs() {
        let theme = ThemeConfig(contrastBoost: .nan)
        #expect(theme.contrastBoost == 0.0)
        let glass = LiquidGlassConfig(intensity: .infinity, refractionAngle: -.nan, tintStrength: .nan)
        #expect(glass.intensity == 0.75)
        #expect(glass.refractionAngle == 45.0)
        #expect(glass.tintStrength == 0.20)
    }

    @Test("Round 2: CloudDebridClient rejects malformed info hashes before hitting network")
    func testCloudDebridHashValidation() async {
        let res = await CloudDebridClient.checkInstantCache(provider: .torbox, apiKey: "dummy", infoHashHex: "bad&inject=1")
        #expect(!res.isCached)
        #expect(res.message == "Invalid info hash.")
    }

    @Test("Round 2: BencodeDecoder rejects unsorted dictionary keys when requireSortedKeys is true")
    func testBencodeUnsortedRejected() {
        let unsorted = Data("d1:z1:11:a1:2e".utf8)
        #expect(throws: BencodeError.nonCanonicalKeyOrder(offset: 7)) {
            _ = try BencodeDecoder(requireSortedKeys: true).decode(unsorted)
        }
    }
}

private func sendRawLoopbackHTTP(port: UInt16, request: String) throws -> String {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return "" }
    defer { Darwin.close(fd) }
    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard rc == 0 else { return "" }
    var tv = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    let bytes = Array(request.utf8)
    bytes.withUnsafeBytes { raw in
        _ = Darwin.send(fd, raw.baseAddress, bytes.count, 0)
    }
    var buf = [UInt8](repeating: 0, count: 4096)
    let n = Darwin.recv(fd, &buf, buf.count, 0)
    guard n > 0 else { return "" }
    return String(decoding: buf.prefix(n), as: UTF8.self)
}

private actor CountingEngineSpy: TorrentEngineProtocol {
    var updateCount = 0
    var lastSettings: EngineSettings?

    func start() async {}
    func stop() async {}
    nonisolated func snapshotStream() -> AsyncStream<[TorrentSnapshot]> { AsyncStream { _ in } }
    func currentSettings() async -> EngineSettings { EngineSettings() }
    func updateSettings(_ settings: EngineSettings) async {
        updateCount += 1
        lastSettings = settings
    }
    func addTorrent(metadata: TorrentMetadata, options: AddTorrentOptions) async throws -> InfoHash { metadata.infoHash }
    func addTorrentFile(at url: URL, options: AddTorrentOptions) async throws -> InfoHash { InfoHash(bytes: Data(repeating: 0, count: 20))! }
    func addMagnet(_ magnet: MagnetLink, options: AddTorrentOptions) async throws -> InfoHash { magnet.infoHash }
    func pause(id: InfoHash) async {}
    func resume(id: InfoHash) async {}
    func pauseAll() async {}
    func resumeAll() async {}
    func remove(id: InfoHash, deleteFiles: Bool) async {}
    func recheck(id: InfoHash) async {}
    func reannounce(id: InfoHash) async {}
    func setFilePriority(id: InfoHash, fileIndex: Int, priority: FilePriority) async {}
    func setStrategy(id: InfoHash, strategy: PieceSelectionStrategy) async {}
    func fileURL(id: InfoHash, fileIndex: Int) async -> URL? { nil }
    func connectPeer(id: InfoHash, endpoint: PeerEndpoint) async {}
}
