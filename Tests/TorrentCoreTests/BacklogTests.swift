import Foundation
import Testing
@testable import Bencode
@testable import TorrentCore

@Suite("Tier 1 & Tier 2 Feature Tests")
struct BacklogCoreTests {
    @Test("IPBlocklist parses P2P ranges, merges overlaps, and searches in O(log n)")
    func ipBlocklist() {
        let text = """
        # comment line
        Range A:10.0.0.1-10.0.0.10
        Range B:10.0.0.5-10.0.0.20
        Single Host:192.168.1.99-192.168.1.99
        """
        let list = IPBlocklist(text: text)
        #expect(list.count == 2)
        #expect(list.isBlocked("10.0.0.1"))
        #expect(list.isBlocked("10.0.0.15"))
        #expect(list.isBlocked("10.0.0.20"))
        #expect(!list.isBlocked("10.0.0.21"))
        #expect(list.isBlocked("192.168.1.99"))
        #expect(!list.isBlocked("8.8.8.8"))
    }

    @Test("RC4Cipher round-trips encrypted stream symmetrically")
    func rc4RoundTrip() {
        let key = Data("swifttor-mse-key".utf8)
        let plain = Data("Hello BitTorrent MSE/PE obfuscation!".utf8)
        var enc = RC4Cipher(key: key)
        enc.discard(1024)
        let cipher = enc.process(plain)
        #expect(cipher != plain)

        var dec = RC4Cipher(key: key)
        dec.discard(1024)
        #expect(dec.process(cipher) == plain)
    }

    @Test("TorrentCreator builds valid single-file torrent matching round-trip metadata")
    func torrentCreator() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("SwiftTorCreate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("demo.bin")
        let payload = Data((0..<40_000).map { UInt8($0 & 0xFF) })
        try payload.write(to: fileURL)

        let meta = try TorrentCreator.create(
            from: fileURL,
            options: TorrentCreateOptions(
                trackers: [URL(string: "udp://tracker.example.com:6969")!],
                comment: "unit-test",
                isPrivate: true,
                pieceLength: 16_384
            )
        )
        #expect(meta.name == "demo.bin")
        #expect(meta.totalLength == 40_000)
        #expect(meta.pieceCount == 3)
        #expect(meta.isPrivate)
        #expect(meta.comment == "unit-test")

        let decodedAgain = try TorrentMetadata.decode(from: meta.encodeTorrentFile())
        #expect(decodedAgain.infoHash == meta.infoHash)
    }

    @Test("BEP 52 MerkleTreeV2 computes deterministic SHA-256 roots")
    func merkleV2() {
        let a = MerkleTreeV2.fileRoot(for: Data(repeating: 0xAA, count: 40_000))
        let b = MerkleTreeV2.fileRoot(for: Data(repeating: 0xAA, count: 40_000))
        let c = MerkleTreeV2.fileRoot(for: Data(repeating: 0xAB, count: 40_000))
        #expect(a.count == 32)
        #expect(a == b)
        #expect(a != c)
    }

    @Test("RSSFeedParser extracts items and RSSRule filters with regex")
    func rssParsingAndFiltering() {
        let xml = """
        <?xml version="1.0"?>
        <rss version="2.0"><channel>
          <item><title>Ubuntu 26.04 Desktop ISO</title><link>magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567</link><guid>g1</guid></item>
          <item><title>Ubuntu 26.04 Beta ISO</title><link>magnet:?xt=urn:btih:1123456789abcdef0123456789abcdef01234567</link><guid>g2</guid></item>
        </channel></rss>
        """
        let items = RSSFeedParser().parse(data: Data(xml.utf8))
        #expect(items.count == 2)

        let rule = RSSRule(
            name: "Ubuntu Final",
            feedURL: URL(string: "https://example.com/rss")!,
            includeRegex: "Ubuntu.*ISO",
            excludeRegex: "Beta"
        )
        #expect(rule.matches(title: items[0].title))
        #expect(!rule.matches(title: items[1].title))
    }
}
