import Foundation
import Bencode

public enum PeerProtocolConstants {
    public static let protocolString = "BitTorrent protocol"
    public static let handshakeLength = 68
    public static let standardBlockSize = 16_384 // 16 KiB
    public static let maxBlockSize = 131_072     // 128 KiB safety cap
    public static let maxFrameLength = 2_097_152 // 2 MiB safety cap
    public static let metadataPieceSize = 16_384 // BEP 9

    /// Extension reserved bytes: BEP 10 (bit 20 from right -> byte 5 bit 0x10) & DHT (byte 7 bit 0x01).
    public static let defaultReservedBytes: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, 0x10, 0x00, 0x01]
}

public struct PeerHandshake: Sendable, Equatable {
    public let reserved: [UInt8]
    public let infoHash: InfoHash
    public let peerID: Data

    public init(reserved: [UInt8] = PeerProtocolConstants.defaultReservedBytes, infoHash: InfoHash, peerID: Data) {
        self.reserved = reserved
        self.infoHash = infoHash
        self.peerID = peerID
    }

    public var supportsExtensions: Bool {
        reserved.count == 8 && (reserved[5] & 0x10) != 0
    }

    public var supportsDHT: Bool {
        reserved.count == 8 && (reserved[7] & 0x01) != 0
    }

    public func encode() -> Data {
        var out = Data(capacity: PeerProtocolConstants.handshakeLength)
        out.append(19)
        out.append(contentsOf: PeerProtocolConstants.protocolString.utf8)
        out.append(contentsOf: reserved)
        out.append(infoHash.bytes)
        out.append(peerID.prefix(20))
        while out.count < PeerProtocolConstants.handshakeLength {
            out.append(0)
        }
        return out
    }

    public static func decode(from data: Data) -> PeerHandshake? {
        guard data.count >= PeerProtocolConstants.handshakeLength else { return nil }
        let bytes = Array(data.prefix(PeerProtocolConstants.handshakeLength))
        guard bytes[0] == 19 else { return nil }
        let proto = String(bytes: bytes[1..<20], encoding: .ascii)
        guard proto == PeerProtocolConstants.protocolString else { return nil }
        let reserved = Array(bytes[20..<28])
        guard let infoHash = InfoHash(bytes: Data(bytes[28..<48])) else { return nil }
        let peerID = Data(bytes[48..<68])
        return PeerHandshake(reserved: reserved, infoHash: infoHash, peerID: peerID)
    }
}

public struct BlockRequest: Sendable, Hashable {
    public let pieceIndex: Int
    public let offset: Int
    public let length: Int

    public init(pieceIndex: Int, offset: Int, length: Int) {
        self.pieceIndex = pieceIndex
        self.offset = offset
        self.length = length
    }
}

public enum PeerMessage: Sendable, Equatable {
    case keepAlive
    case choke
    case unchoke
    case interested
    case notInterested
    case have(pieceIndex: Int)
    case bitfield(Data)
    case request(BlockRequest)
    case piece(index: Int, begin: Int, block: Data)
    case cancel(BlockRequest)
    case port(UInt16)
    case extended(id: UInt8, payload: Data)

    public func encode() -> Data {
        switch self {
        case .keepAlive:
            return Data([0, 0, 0, 0])
        case .choke:
            return Data([0, 0, 0, 1, 0])
        case .unchoke:
            return Data([0, 0, 0, 1, 1])
        case .interested:
            return Data([0, 0, 0, 1, 2])
        case .notInterested:
            return Data([0, 0, 0, 1, 3])
        case .have(let index):
            var out = Data(capacity: 9)
            out.appendBigEndian(UInt32(5))
            out.append(4)
            out.appendBigEndian(UInt32(clamping: index))
            return out
        case .bitfield(let payload):
            var out = Data(capacity: 5 + payload.count)
            out.appendBigEndian(UInt32(1 + payload.count))
            out.append(5)
            out.append(payload)
            return out
        case .request(let req):
            var out = Data(capacity: 17)
            out.appendBigEndian(UInt32(13))
            out.append(6)
            out.appendBigEndian(UInt32(clamping: req.pieceIndex))
            out.appendBigEndian(UInt32(clamping: req.offset))
            out.appendBigEndian(UInt32(clamping: req.length))
            return out
        case .piece(let index, let begin, let block):
            var out = Data(capacity: 13 + block.count)
            out.appendBigEndian(UInt32(9 + block.count))
            out.append(7)
            out.appendBigEndian(UInt32(clamping: index))
            out.appendBigEndian(UInt32(clamping: begin))
            out.append(block)
            return out
        case .cancel(let req):
            var out = Data(capacity: 17)
            out.appendBigEndian(UInt32(13))
            out.append(8)
            out.appendBigEndian(UInt32(clamping: req.pieceIndex))
            out.appendBigEndian(UInt32(clamping: req.offset))
            out.appendBigEndian(UInt32(clamping: req.length))
            return out
        case .port(let listenPort):
            var out = Data(capacity: 7)
            out.appendBigEndian(UInt32(3))
            out.append(9)
            out.appendBigEndian(listenPort)
            return out
        case .extended(let extID, let payload):
            var out = Data(capacity: 6 + payload.count)
            out.appendBigEndian(UInt32(2 + payload.count))
            out.append(20)
            out.append(extID)
            out.append(payload)
            return out
        }
    }

    /// Decodes a message body (excluding the 4-byte length prefix). Empty body is `keepAlive`.
    public static func decode(body: Data) -> PeerMessage? {
        guard !body.isEmpty else { return .keepAlive }
        let msgID = body[body.startIndex]
        let payload = body.dropFirst()

        switch msgID {
        case 0: return .choke
        case 1: return .unchoke
        case 2: return .interested
        case 3: return .notInterested
        case 4:
            guard payload.count == 4, let idx = payload.readUInt32BigEndian(at: 0) else { return nil }
            return .have(pieceIndex: Int(idx))
        case 5:
            return .bitfield(Data(payload))
        case 6:
            guard payload.count == 12,
                  let idx = payload.readUInt32BigEndian(at: 0),
                  let off = payload.readUInt32BigEndian(at: 4),
                  let len = payload.readUInt32BigEndian(at: 8),
                  len <= PeerProtocolConstants.maxBlockSize else { return nil }
            return .request(BlockRequest(pieceIndex: Int(idx), offset: Int(off), length: Int(len)))
        case 7:
            guard payload.count >= 8,
                  let idx = payload.readUInt32BigEndian(at: 0),
                  let off = payload.readUInt32BigEndian(at: 4) else { return nil }
            let blockStart = payload.index(payload.startIndex, offsetBy: 8)
            return .piece(index: Int(idx), begin: Int(off), block: Data(payload[blockStart...]))
        case 8:
            guard payload.count == 12,
                  let idx = payload.readUInt32BigEndian(at: 0),
                  let off = payload.readUInt32BigEndian(at: 4),
                  let len = payload.readUInt32BigEndian(at: 8) else { return nil }
            return .cancel(BlockRequest(pieceIndex: Int(idx), offset: Int(off), length: Int(len)))
        case 9:
            guard payload.count == 2, let p = payload.readUInt16BigEndian(at: 0) else { return nil }
            return .port(p)
        case 20:
            guard payload.count >= 1 else { return nil }
            let extID = payload[payload.startIndex]
            let rest = payload.dropFirst()
            return .extended(id: extID, payload: Data(rest))
        default:
            return nil
        }
    }
}

/// BEP 10 extended handshake & BEP 9 / BEP 11 helpers.
public enum ExtendedProtocol {
    public static let handshakeID: UInt8 = 0
    public static let localMetadataID: UInt8 = 1
    public static let localPexID: UInt8 = 2
    public static let localHolepunchID: UInt8 = 3

    public struct Handshake: Sendable {
        public let extensions: [String: UInt8]
        public let metadataSize: Int?
        public let client: String?
        public let listenPort: UInt16?
        /// BEP 21 partial seed signal (`upload_only`).
        public let uploadOnly: Bool?

        public init(
            extensions: [String: UInt8],
            metadataSize: Int? = nil,
            client: String? = nil,
            listenPort: UInt16? = nil,
            uploadOnly: Bool? = nil
        ) {
            self.extensions = extensions
            self.metadataSize = metadataSize
            self.client = client
            self.listenPort = listenPort
            self.uploadOnly = uploadOnly
        }

        public func encode(isPrivate: Bool = false) -> Data {
            var m: [Data: BencodeValue] = [:]
            for (name, id) in extensions {
                if isPrivate && name == "ut_pex" { continue }
                m[Data(name.utf8)] = .integer(Int64(id))
            }
            var dict: [Data: BencodeValue] = [Data("m".utf8): .dictionary(m)]
            if let metadataSize {
                dict[Data("metadata_size".utf8)] = .integer(Int64(metadataSize))
            }
            if let client {
                dict[Data("v".utf8)] = .bytes(Data(client.utf8))
            }
            if let listenPort, listenPort > 0 {
                dict[Data("p".utf8)] = .integer(Int64(listenPort))
            }
            if let uploadOnly, uploadOnly {
                dict[Data("upload_only".utf8)] = .integer(1)
            }
            return BencodeEncoder().encode(.dictionary(dict))
        }

        public static func decode(from data: Data) -> Handshake? {
            guard let val = try? BencodeDecoder().decode(data) else { return nil }
            var exts: [String: UInt8] = [:]
            if let m = val["m"]?.dictionaryValue {
                for (k, v) in m {
                    if let name = String(data: k, encoding: .utf8),
                       let id = v.integerValue,
                       id >= 0 && id <= 255 {
                        exts[name] = UInt8(id)
                    }
                }
            }
            let metaSize = val["metadata_size"]?.integerValue.map(Int.init)
            let client = val["v"]?.stringValue
            let port = val["p"]?.integerValue.flatMap { UInt16(exactly: $0) }
            let uploadOnly = val["upload_only"]?.integerValue.map { $0 != 0 }
            return Handshake(extensions: exts, metadataSize: metaSize, client: client, listenPort: port, uploadOnly: uploadOnly)
        }
    }

    public enum MetadataMessage: Sendable {
        case request(piece: Int)
        case data(piece: Int, totalSize: Int, bytes: Data)
        case reject(piece: Int)

        public func encode() -> Data {
            let encoder = BencodeEncoder()
            switch self {
            case .request(let piece):
                return encoder.encode(.dictionary([
                    Data("msg_type".utf8): .integer(0),
                    Data("piece".utf8): .integer(Int64(piece))
                ]))
            case .data(let piece, let totalSize, let bytes):
                var out = encoder.encode(.dictionary([
                    Data("msg_type".utf8): .integer(1),
                    Data("piece".utf8): .integer(Int64(piece)),
                    Data("total_size".utf8): .integer(Int64(totalSize))
                ]))
                out.append(bytes)
                return out
            case .reject(let piece):
                return encoder.encode(.dictionary([
                    Data("msg_type".utf8): .integer(2),
                    Data("piece".utf8): .integer(Int64(piece))
                ]))
            }
        }

        public static func decode(from payload: Data) -> MetadataMessage? {
            let decoder = BencodeDecoder(allowTrailingData: true)
            guard let result = try? decoder.decodeWithMetadata(payload),
                  let msgType = result.value["msg_type"]?.integerValue,
                  let piece = result.value["piece"]?.integerValue else { return nil }
            switch msgType {
            case 0:
                guard piece >= 0, let p = Int(exactly: piece) else { return nil }
                return .request(piece: p)
            case 1:
                guard piece >= 0, let p = Int(exactly: piece),
                      let totalSize = result.value["total_size"]?.integerValue,
                      totalSize >= 0, let sz = Int(exactly: totalSize) else { return nil }
                let restStart = payload.index(payload.startIndex, offsetBy: result.bytesConsumed)
                let bytes = Data(payload[restStart...])
                return .data(piece: p, totalSize: sz, bytes: bytes)
            case 2:
                guard piece >= 0, let p = Int(exactly: piece) else { return nil }
                return .reject(piece: p)
            default:
                return nil
            }
        }
    }

    /// Parses compact IPv4 peers from `ut_pex` `added` or tracker `peers` (6 bytes per peer).
    public static func parseCompactIPv4Peers(_ data: Data) -> [PeerEndpoint] {
        guard data.count.isMultiple(of: 6) else { return [] }
        var peers: [PeerEndpoint] = []
        peers.reserveCapacity(data.count / 6)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i + 6 <= bytes.count {
                let port = (UInt16(bytes[i + 4]) << 8) | UInt16(bytes[i + 5])
                if port > 0 {
                    let host = "\(bytes[i]).\(bytes[i + 1]).\(bytes[i + 2]).\(bytes[i + 3])"
                    peers.append(PeerEndpoint(host: host, port: port))
                }
                i += 6
            }
        }
        return peers
    }

    /// Parses compact IPv6 peers from `ut_pex` `added6` or tracker `peers6` (18 bytes per peer).
    public static func parseCompactIPv6Peers(_ data: Data) -> [PeerEndpoint] {
        guard data.count.isMultiple(of: 18) else { return [] }
        var peers: [PeerEndpoint] = []
        peers.reserveCapacity(data.count / 18)
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var i = 0
            while i + 18 <= bytes.count {
                let port = (UInt16(bytes[i + 16]) << 8) | UInt16(bytes[i + 17])
                if port > 0 {
                    var host = ""
                    host.reserveCapacity(39)
                    for g in 0..<8 {
                        if g > 0 { host.append(":") }
                        let hi = UInt16(bytes[i + g * 2])
                        let lo = UInt16(bytes[i + g * 2 + 1])
                        host.append(String((hi << 8) | lo, radix: 16))
                    }
                    peers.append(PeerEndpoint(host: host, port: port))
                }
                i += 18
            }
        }
        return peers
    }
}

public extension Data {
    mutating func appendBigEndian(_ value: UInt32) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    mutating func appendBigEndian(_ value: UInt16) {
        var be = value.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }

    func readUInt32BigEndian(at offset: Int) -> UInt32? {
        guard count >= offset + 4 else { return nil }
        let idx = index(startIndex, offsetBy: offset)
        let b0 = UInt32(self[idx])
        let b1 = UInt32(self[index(idx, offsetBy: 1)])
        let b2 = UInt32(self[index(idx, offsetBy: 2)])
        let b3 = UInt32(self[index(idx, offsetBy: 3)])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    func readUInt16BigEndian(at offset: Int) -> UInt16? {
        guard count >= offset + 2 else { return nil }
        let idx = index(startIndex, offsetBy: offset)
        let b0 = UInt16(self[idx])
        let b1 = UInt16(self[index(idx, offsetBy: 1)])
        return (b0 << 8) | b1
    }
}
