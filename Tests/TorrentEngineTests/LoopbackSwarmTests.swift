import Foundation
import CryptoKit
import Testing
@testable import Bencode
@testable import TorrentCore
@testable import TorrentEngine

@Suite("Loopback Swarm & Storage Integration Tests")
struct LoopbackSwarmTests {
    /// Builds a valid `.torrent` fixture and writes its payload into `seedDir`.
    private func makeSyntheticTorrent(
        name: String,
        payload: Data,
        pieceLength: Int = 32_768,
        isPrivate: Bool = false,
        seedDir: URL
    ) throws -> TorrentMetadata {
        let fm = FileManager.default
        try fm.createDirectory(at: seedDir, withIntermediateDirectories: true)
        try payload.write(to: seedDir.appendingPathComponent(name))

        var pieces = Data()
        var offset = 0
        while offset < payload.count {
            let end = min(offset + pieceLength, payload.count)
            pieces.append(contentsOf: Insecure.SHA1.hash(data: payload[offset..<end]))
            offset = end
        }

        var info: [Data: BencodeValue] = [
            Data("length".utf8): .integer(Int64(payload.count)),
            Data("name".utf8): .bytes(Data(name.utf8)),
            Data("piece length".utf8): .integer(Int64(pieceLength)),
            Data("pieces".utf8): .bytes(pieces)
        ]
        if isPrivate {
            info[Data("private".utf8)] = .integer(1)
        }
        let torrentBytes = BencodeEncoder().encode(.dictionary([Data("info".utf8): .dictionary(info)]))
        return try TorrentMetadata.decode(from: torrentBytes)
    }

    @Test("End-to-end loopback transfer between seeder and leecher engines")
    func localSeederToLeecherTransfer() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftTorTest-\(UUID().uuidString)")
        let seedDir = root.appendingPathComponent("seed", isDirectory: true)
        let leechDir = root.appendingPathComponent("leech", isDirectory: true)
        let seedState = root.appendingPathComponent("seed-state", isDirectory: true)
        let leechState = root.appendingPathComponent("leech-state", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 192 KiB deterministic payload (6 pieces of 32 KiB)
        var payload = Data(count: 196_608)
        for i in 0..<payload.count {
            payload[i] = UInt8((i * 37 + 13) & 0xFF)
        }

        let meta = try makeSyntheticTorrent(
            name: "sample-payload.bin",
            payload: payload,
            pieceLength: 32_768,
            isPrivate: true, // Also verifies private mode skips DHT/LSD
            seedDir: seedDir
        )

        var seedSettings = EngineSettings()
        seedSettings.listenPort = 0
        seedSettings.enableDHT = false
        seedSettings.enableLSD = false
        seedSettings.enablePEX = false

        let leechSettings = seedSettings

        let seeder = PureSwiftTorrentEngine(
            resumeDirectory: seedState,
            initialSettings: seedSettings,
            enableBackgroundDiscovery: false
        )
        let leecher = PureSwiftTorrentEngine(
            resumeDirectory: leechState,
            initialSettings: leechSettings,
            enableBackgroundDiscovery: false
        )

        await seeder.start()
        await leecher.start()
        defer {
            Task {
                await seeder.stop()
                await leecher.stop()
            }
        }

        let seedPort = await seeder.boundListenPort()
        #expect(seedPort > 0)

        try await seeder.addTorrent(metadata: meta, options: AddTorrentOptions(destinationDirectory: seedDir))
        await seeder.recheck(id: meta.infoHash)

        // Start leecher and connect directly to loopback seeder
        let leechStream = leecher.snapshotStream()
        try await leecher.addTorrent(metadata: meta, options: AddTorrentOptions(destinationDirectory: leechDir))
        await leecher.connectPeer(id: meta.infoHash, endpoint: PeerEndpoint(host: "127.0.0.1", port: seedPort))

        // Wait up to 10s for full SHA-1 verified download
        var completed = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        for await snaps in leechStream {
            if let snap = snaps.first(where: { $0.id == meta.infoHash }),
               snap.completedPieces == meta.pieceCount {
                completed = true
                break
            }
            if ContinuousClock.now >= deadline { break }
        }
        #expect(completed, "Leecher should complete all \(meta.pieceCount) pieces from loopback seeder")

        let downloadedURL = leechDir.appendingPathComponent("sample-payload.bin")
        let downloaded = try Data(contentsOf: downloadedURL)
        #expect(downloaded == payload)

        await seeder.stop()
        await leecher.stop()
    }

    @Test("PieceStore rejects corrupted piece data without committing")
    func corruptPieceRejected() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftTorCorrupt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let good = Data(repeating: 0x55, count: 16_384)
        let meta = try makeSyntheticTorrent(name: "check.bin", payload: good, pieceLength: 16_384, seedDir: root.appendingPathComponent("src"))
        let store = try PieceStore(metadata: meta, destinationDirectory: root.appendingPathComponent("dst"))
        try await store.prepareFiles()

        var bad = good
        bad[0] ^= 0xFF
        let badResult = try await store.writeBlock(pieceIndex: 0, offset: 0, data: bad)
        #expect(badResult == .corrupt)

        let goodResult = try await store.writeBlock(pieceIndex: 0, offset: 0, data: good)
        #expect(goodResult == .verified)
    }

    @Test("ResumeStore persists and restores records atomically")
    func resumeStoreRoundTrip() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftTorResume-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ResumeStore(baseDirectory: root)
        var bf = Bitfield(count: 8)
        bf.set(0, true)
        bf.set(3, true)

        let rec = ResumeRecord(
            infoHashHex: "0123456789abcdef0123456789abcdef01234567",
            displayName: "Example",
            magnetURI: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567",
            destinationDirectory: root,
            category: "Software",
            strategy: .sequential,
            bitfield: bf,
            filePriorities: [.normal],
            totalDownloaded: 1024,
            totalUploaded: 2048,
            isPaused: true,
            addedAt: Date(),
            completedAt: nil,
            hasTorrentMetadata: false
        )
        await store.save(record: rec, torrentData: nil)
        let loaded = await store.loadAll()
        #expect(loaded.count == 1)
        #expect(loaded[0].0.displayName == "Example")
        #expect(loaded[0].0.bitfield == bf)
        #expect(loaded[0].0.strategy == .sequential)
    }
}
