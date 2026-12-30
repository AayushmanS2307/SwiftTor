import Foundation
import CryptoKit
import Testing
@testable import Bencode
@testable import TorrentCore

@Suite("Roadmap A-G Core Protocols & Hygiene")
struct RoadmapAGTests {
    @Test("BEP 42 node ID generation & validation")
    func testBEP42() {
        let ip = "124.31.75.21"
        guard let nodeID = DHTSecurity.generateNodeID(forIPv4: ip, rand: 1) else {
            Issue.record("Expected valid BEP 42 node ID")
            return
        }
        #expect(nodeID.count == 20)
        #expect(DHTSecurity.isValid(nodeID: nodeID, forIPv4: ip))

        // Spoofing the first byte must fail validation on public IPv4
        var tampered = Array(nodeID)
        tampered[0] ^= 0xFF
        #expect(!DHTSecurity.isValid(nodeID: Data(tampered), forIPv4: ip))

        // Private/loopback IPv4 is exempt
        #expect(DHTSecurity.isValid(nodeID: Data(repeating: 0xAA, count: 20), forIPv4: "127.0.0.1"))
    }

    @Test("BEP 40 canonical peer priority is symmetric")
    func testBEP40() {
        let s1 = PeerPriority.score(localIPv4: "198.51.100.1", localPort: 51413, remoteIPv4: "203.0.113.9", remotePort: 6881)
        let s2 = PeerPriority.score(localIPv4: "203.0.113.9", localPort: 6881, remoteIPv4: "198.51.100.1", remotePort: 51413)
        #expect(s1 == s2)
    }

    @Test("BEP 44 & BEP 46 immutable and mutable signed DHT items")
    func testBEP44And46() throws {
        let imm = DHTStoredItem.immutable(value: .bytes(Data("hello world".utf8)))
        #expect(imm.verify())

        let key = Curve25519.Signing.PrivateKey()
        let hash = InfoHash(bytes: Data(repeating: 0x42, count: 20))!
        let mut = try DHTStoredItem.mutableTorrentPointer(infoHash: hash, sequence: 1, privateKey: key, salt: Data("feed".utf8))
        #expect(mut.verify())

        let tampered = DHTStoredItem(
            target: mut.target,
            value: .bytes(Data("evil".utf8)),
            sequence: mut.sequence,
            publicKey: mut.publicKey,
            signature: mut.signature,
            salt: mut.salt
        )
        #expect(!tampered.verify())
    }

    @Test("BEP 53 select-only ranges & xl= magnet parameter")
    func testBEP53AndXL() {
        let indices = BEP53.parseSelectOnly("0,2,4-7")
        #expect(indices == Set([0, 2, 4, 5, 6, 7]))
        #expect(BEP53.formatSelectOnly(indices) == "0,2,4-7")

        let uri = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=ISO&xl=123456789&so=0,3-5"
        let mag = MagnetLink(urlString: uri)
        #expect(mag != nil)
        #expect(mag?.exactLength == 123456789)
        #expect(mag?.selectedFileIndices == Set([0, 3, 4, 5]))
        #expect(mag?.uriString.contains("xl=123456789") == true)
        #expect(mag?.uriString.contains("so=0,3-5") == true)
    }

    @Test("BEP 55 holepunch & BEP 21 upload_only round-trip")
    func testBEP55And21() {
        let msg = HolepunchMessage.rendezvous(host: "203.0.113.5", port: 51413)
        #expect(HolepunchMessage.decode(from: msg.encode()) == msg)

        let err = HolepunchMessage.error(host: "198.51.100.8", port: 6881, code: HolepunchMessage.ErrorCode.notConnected.rawValue)
        #expect(HolepunchMessage.decode(from: err.encode()) == err)

        let hs = ExtendedProtocol.Handshake(extensions: ["ut_metadata": 1, "ut_holepunch": 3], uploadOnly: true)
        let decoded = ExtendedProtocol.Handshake.decode(from: hs.encode())
        #expect(decoded?.uploadOnly == true)
        #expect(decoded?.extensions["ut_holepunch"] == 3)
    }

    @Test("BEP 47 padding detection")
    func testBEP47() {
        #expect(BEP47.isPaddingFile(pathComponents: [".pad", "16384"], attributes: nil))
        #expect(BEP47.isPaddingFile(pathComponents: ["file.bin"], attributes: "p"))
        #expect(!BEP47.isPaddingFile(pathComponents: ["ubuntu.iso"], attributes: "x"))
        #expect(BEP47.isExecutable(attributes: "px"))
    }

    @Test("Anti-leech filter, tracker list parser & YAML serializer")
    func testSwarmHygiene() throws {
        let filter = BadClientFilter(enabled: true)
        #expect(filter.blockedReason(peerID: Data("-XL0012-123456789012".utf8), clientName: "Xunlei") != nil)
        #expect(filter.blockedReason(peerID: Data("-TR4000-123456789012".utf8), clientName: "Transmission 4") == nil)

        let trackers = TrackerListParser.parse(text: """
        # Best trackers
        udp://tracker.example.org:6969/announce
        udp://tracker.example.org:6969/announce
        https://tracker.example.net/announce
        ftp://not-a-tracker.example.com
        """)
        #expect(trackers.count == 2)

        struct Sample: Codable { let name: String; let enabled: Bool; let limit: Int }
        let yaml = try ConfigSerializer.exportYAML(Sample(name: "SwiftTor", enabled: true, limit: 512))
        #expect(yaml.contains("name: \"SwiftTor\""))
        #expect(yaml.contains("enabled: true"))
        #expect(yaml.contains("limit: 512"))
    }

    @Test("Tag rules and nested subcategory paths")
    func testTagRulesAndSubcategories() {
        let rule = TagRule(
            name: "Linux ISOs",
            trackerHostContains: "ubuntu.com",
            nameRegex: "ubuntu.*\\.iso$",
            minSizeBytes: 1_000_000,
            assignCategory: "Linux/Ubuntu",
            addTags: ["os", "iso"]
        )
        #expect(rule.matches(name: "ubuntu-24.04.iso", sizeBytes: 4_000_000, trackers: [URL(string: "https://torrent.ubuntu.com/announce")!], isPrivate: false))
        #expect(!rule.matches(name: "video.mp4", sizeBytes: 4_000_000, trackers: [URL(string: "https://torrent.ubuntu.com/announce")!], isPrivate: false))
        #expect(SubcategoryPath.parentCategory(of: "Linux/Ubuntu") == "Linux")
        #expect(SubcategoryPath.components(for: "Linux/../Ubuntu") == ["Linux", "Ubuntu"])
    }

    @Test("TorrentCreator recommends large piece sizes for multi-TB datasets")
    func testLargePieceRecommendation() {
        let tb: Int64 = 1024 * 1024 * 1024 * 1024
        #expect(TorrentCreator.recommendedPieceLength(for: 2 * tb) >= 32 * 1024 * 1024)
        #expect(TorrentCreator.recommendedPieceLength(for: 10 * tb) == 128 * 1024 * 1024)
    }
}
