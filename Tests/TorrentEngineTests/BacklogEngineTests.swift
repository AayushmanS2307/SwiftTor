import Foundation
import Testing
@testable import TorrentCore
@testable import TorrentNetwork
@testable import TorrentEngine

@Suite("Engine & Network Backlog Tests")
struct BacklogEngineTests {
    @Test("UTP header encode/decode round-trip and LEDBAT window backoff")
    func utpAndLEDBAT() throws {
        let header = UTPHeader(
            type: .data,
            connectionID: 4242,
            timestampMicroseconds: 123_456,
            timestampDiffMicroseconds: 5_000,
            windowSize: 65_536,
            sequenceNumber: 7,
            ackNumber: 6
        )
        let decoded = try #require(UTPHeader.decode(from: header.encode()))
        #expect(decoded == header)

        var led = LEDBATController()
        let initial = led.windowBytes
        led.onAck(oneWayDelayMicroseconds: 10_000, bytesAcked: 1400)
        led.onAck(oneWayDelayMicroseconds: 20_000, bytesAcked: 1400)
        #expect(led.windowBytes > initial)
        let beforeLoss = led.windowBytes
        led.onPacketLoss()
        #expect(led.windowBytes < beforeLoss)
    }

    @Test("SOCKS5 remote-DNS connect request uses ATYP 0x03")
    func socks5Framing() {
        let req = SOCKS5Handshake.buildConnectRequest(target: PeerEndpoint(host: "tracker.example.org", port: 6881))
        #expect(req[0] == 0x05)
        #expect(req[1] == 0x01)
        #expect(req[3] == 0x03)
        #expect(SOCKS5Handshake.isConnectReplySuccess(Data([0x05, 0x00, 0x00, 0x01])))
        #expect(!SOCKS5Handshake.isConnectReplySuccess(Data([0x05, 0x05])))
    }

    @Test("Turtle Mode schedule and Low Power Mode effective limits")
    func turtleLimits() {
        var settings = EngineSettings()
        settings.globalDownloadLimitBytesPerSec = 0
        settings.turtleDownloadLimitBytesPerSec = 250_000
        settings.turtleModeEnabled = false
        #expect(settings.effectiveLimits(lowPowerMode: false).download == 0)
        #expect(settings.effectiveLimits(lowPowerMode: true).download == 250_000)
        settings.turtleModeEnabled = true
        #expect(settings.effectiveLimits(lowPowerMode: false).download == 250_000)
    }

    @Test("Duplicate info-hash merges trackers instead of duplicating")
    func duplicateHashMergesTrackers() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftTorDup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        var settings = EngineSettings()
        settings.listenPort = 0
        settings.enableDHT = false
        settings.enableLSD = false
        let engine = PureSwiftTorrentEngine(resumeDirectory: dir, initialSettings: settings, enableBackgroundDiscovery: false)
        await engine.start()

        let hash = InfoHash(string: "0123456789abcdef0123456789abcdef01234567")!
        let m1 = MagnetLink(infoHash: hash, displayName: "Test", trackers: [URL(string: "http://t1.example/ann")!])
        let m2 = MagnetLink(infoHash: hash, displayName: "Test", trackers: [URL(string: "http://t2.example/ann")!])
        let opts = AddTorrentOptions(destinationDirectory: dir, startPaused: true)

        try await engine.addMagnet(m1, options: opts)
        try await engine.addMagnet(m2, options: opts)
        let snaps = await engine.allSnapshots()
        #expect(snaps.count == 1)
        #expect(snaps[0].trackers.count == 2)

        await engine.stop()
    }
}
