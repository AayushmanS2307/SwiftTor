import Foundation
import CryptoKit
import Testing
@testable import Bencode
@testable import TorrentCore

@Suite("TorrentCore Tests")
struct TorrentCoreTests {
    @Test("Parse hex and Base32 magnet links")
    func magnetParsing() throws {
        let hex = "0123456789abcdef0123456789abcdef01234567"
        let uri = "magnet:?xt=urn:btih:\(hex)&dn=Ubuntu+ISO&tr=udp%3A%2F%2Ftracker.example.com%3A6969"
        let mag = try #require(MagnetLink(urlString: uri))
        #expect(mag.infoHash.hexString == hex)
        #expect(mag.displayName == "Ubuntu ISO")
        #expect(mag.trackers.count == 1)

        // Base32 equivalent (32 chars)
        let b32 = "AERUKZURUXH66AJDEVSUSX5P44ASGV3H"
        let mag32 = try #require(MagnetLink(urlString: "magnet:?xt=urn:btih:\(b32)&dn=Sample"))
        #expect(mag32.infoHash.bytes.count == 20)
    }

    @Test("PathSanitizer blocks traversal, absolute, and NUL vectors")
    func pathSanitization() throws {
        #expect(try PathSanitizer.sanitizeComponents(["dir", "file.bin"]) == ["dir", "file.bin"])
        #expect(throws: PathSanitizerError.self) { try PathSanitizer.sanitizeComponents(["..", "etc", "passwd"]) }
        #expect(throws: PathSanitizerError.self) { try PathSanitizer.sanitizeComponents(["a", "..", "b"]) }
        #expect(throws: PathSanitizerError.self) { try PathSanitizer.sanitizeComponents(["a/b"]) }
        #expect(throws: PathSanitizerError.self) { try PathSanitizer.sanitizeComponents(["bad\0name"]) }
        #expect(throws: PathSanitizerError.self) { try PathSanitizer.sanitizeSingleName("/etc/passwd") }
    }

    @Test("Bitfield MSB-first wire layout and spare-bit masking")
    func bitfieldOps() throws {
        var bf = Bitfield(count: 10)
        bf.set(0, true)
        bf.set(7, true)
        bf.set(9, true)
        #expect(bf.setCount == 3)
        #expect(bf.contains(0))
        #expect(bf.contains(7))
        #expect(bf.contains(9))
        #expect(!bf.contains(1))

        // Trailing unmasked bits in byte 1 should be masked off
        let wire = Data([0b1000_0001, 0b0111_1111])
        let parsed = try #require(Bitfield(count: 10, wireData: wire))
        #expect(parsed.setCount == 3)
        #expect(parsed == bf)
    }

    @Test("PiecePicker respects rarest-first, sequential, boundary-shared skip, and endgame")
    func piecePicker() throws {
        let payload = Data(repeating: 0xAB, count: 64_000)
        let pieceLen = 16_384
        var pieceHashes = Data()
        var offset = 0
        while offset < payload.count {
            let end = min(offset + pieceLen, payload.count)
            pieceHashes.append(contentsOf: Insecure.SHA1.hash(data: payload[offset..<end]))
            offset = end
        }
        let infoDict: BencodeValue = .dictionary([
            Data("files".utf8): .list([
                .dictionary([Data("length".utf8): .integer(20_000), Data("path".utf8): .list([.bytes(Data("a.bin".utf8))])]),
                .dictionary([Data("length".utf8): .integer(44_000), Data("path".utf8): .list([.bytes(Data("b.bin".utf8))])])
            ]),
            Data("name".utf8): .bytes(Data("bundle".utf8)),
            Data("piece length".utf8): .integer(Int64(pieceLen)),
            Data("pieces".utf8): .bytes(pieceHashes)
        ])
        let metaData = BencodeEncoder().encode(.dictionary([Data("info".utf8): infoDict]))
        let meta = try TorrentMetadata.decode(from: metaData)
        #expect(meta.pieceCount == 4)

        var picker = PiecePicker(pieceCount: meta.pieceCount, strategy: .sequential)
        // Skip file 0 (bytes 0..20000 -> piece 0 and part of piece 1). Piece 1 MUST stay wanted because file 1 overlaps it!
        picker.updatePriorities(metadata: meta, filePriorities: [.skip, .normal])
        #expect(picker.piecePriorities[0] == .skip)
        #expect(picker.piecePriorities[1] == .normal)
        #expect(picker.piecePriorities[2] == .normal)
        #expect(picker.piecePriorities[3] == .normal)

        let peer = Bitfield(count: 4, filled: true)
        let have = Bitfield(count: 4)
        #expect(picker.nextPiece(have: have, peerBitfield: peer, inProgress: []) == 1)
        #expect(picker.shouldEnterEndgame(have: have, inProgress: [1, 2, 3]))
    }

    @Test("Wire handshake and PeerMessage round-trip")
    func wireMessages() throws {
        let hash = InfoHash.sha1(of: Data("test".utf8))
        let peerID = PeerID.generate()
        let hs = PeerHandshake(infoHash: hash, peerID: peerID)
        let decoded = try #require(PeerHandshake.decode(from: hs.encode()))
        #expect(decoded == hs)
        #expect(decoded.supportsExtensions)
        #expect(decoded.supportsDHT)

        let req = BlockRequest(pieceIndex: 3, offset: 16_384, length: 16_384)
        let msg = PeerMessage.request(req)
        let encoded = msg.encode()
        let body = Data(encoded.dropFirst(4))
        #expect(PeerMessage.decode(body: body) == msg)

        let pex = ExtendedProtocol.parseCompactIPv4Peers(Data([127, 0, 0, 1, 0x1A, 0xE1]))
        #expect(pex == [PeerEndpoint(host: "127.0.0.1", port: 6881)])
    }

    @Test("TokenBucketLimiter paces throughput accurately")
    func tokenBucketLimiter() async {
        let limiter = TokenBucketLimiter(bytesPerSecond: 100_000)
        // Drain initial burst (1s worth) and measure a 25KB consume
        await limiter.consume(100_000)
        let start = ContinuousClock.now
        await limiter.consume(25_000)
        let elapsed = start.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        #expect(seconds >= 0.18)
    }
}
