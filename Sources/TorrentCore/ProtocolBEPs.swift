import Foundation
import CryptoKit
import Darwin
import Bencode

// MARK: - CRC32C (Castagnoli) used by BEP 40 & BEP 42

public enum CRC32C {
    private static let table: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256)
        let poly: UInt32 = 0x82F6_3B78
        for i in 0..<256 {
            var crc = UInt32(i)
            for _ in 0..<8 {
                if (crc & 1) != 0 {
                    crc = (crc >> 1) ^ poly
                } else {
                    crc >>= 1
                }
            }
            t[i] = crc
        }
        return t
    }()

    public static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = (crc >> 8) ^ table[idx]
        }
        return ~crc
    }

    public static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = (crc >> 8) ^ table[idx]
        }
        return ~crc
    }
}

// MARK: - BEP 42: DHT Security Extension

/// Cryptographically binds DHT node IDs to external IPv4 addresses to deter Sybil attacks.
public enum DHTSecurity {
    private static let ipv4Mask: [UInt8] = [0x03, 0x0F, 0x3F, 0xFF]

    /// Computes the required 21-bit prefix (first 2 bytes + top 5 bits of byte 2).
    public static func expectedPrefix(forIPv4 ip: String, rand: UInt8) -> [UInt8]? {
        guard let octets = parseStrictIPv4(ip) else { return nil }
        let r = rand & 0x07
        var masked = [UInt8](repeating: 0, count: 4)
        for i in 0..<4 {
            masked[i] = octets[i] & ipv4Mask[i]
        }
        masked[0] |= r << 5
        let crc = CRC32C.checksum(masked)
        return [
            UInt8((crc >> 24) & 0xFF),
            UInt8((crc >> 16) & 0xFF),
            UInt8((crc >> 8) & 0xF8)
        ]
    }

    /// Generates a valid BEP 42 node ID for the given external IPv4 address.
    public static func generateNodeID(forIPv4 ip: String, rand: UInt8 = UInt8.random(in: 0...255)) -> Data? {
        guard let prefix = expectedPrefix(forIPv4: ip, rand: rand) else { return nil }
        var id = (0..<20).map { _ in UInt8.random(in: 0...255) }
        id[0] = prefix[0]
        id[1] = prefix[1]
        id[2] = (prefix[2] & 0xF8) | (id[2] & 0x07)
        id[19] = rand
        return Data(id)
    }

    /// Validates whether a remote peer's node ID matches BEP 42 for its source IPv4.
    /// Local/loopback/RFC1918 addresses are always allowed per BEP 42 guidance.
    public static func isValid(nodeID: Data, forIPv4 ip: String) -> Bool {
        guard nodeID.count == 20 else { return false }
        if isExemptIPv4(ip) { return true }
        let bytes = Array(nodeID)
        guard let expected = expectedPrefix(forIPv4: ip, rand: bytes[19]) else { return false }
        return bytes[0] == expected[0]
            && bytes[1] == expected[1]
            && (bytes[2] & 0xF8) == (expected[2] & 0xF8)
    }

    public static func isExemptIPv4(_ ip: String) -> Bool {
        guard let o = parseStrictIPv4(ip) else { return true }
        if o[0] == 10 || o[0] == 127 || o[0] == 0 { return true }
        if o[0] == 192 && o[1] == 168 { return true }
        if o[0] == 172 && (16...31).contains(o[1]) { return true }
        if o[0] == 169 && o[1] == 254 { return true }
        return false
    }

    static func parseStrictIPv4(_ ip: String) -> [UInt8]? {
        let parts = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(4)
        for p in parts {
            guard let n = UInt8(p) else { return nil }
            out.append(n)
        }
        return out
    }
}

// MARK: - BEP 40: Canonical Peer Priority

public enum PeerPriority {
    /// Computes deterministic symmetric peer priority per BEP 40 using CRC32C.
    public static func score(localIPv4: String, localPort: UInt16, remoteIPv4: String, remotePort: UInt16) -> UInt32 {
        let a = ipv4Bytes(localIPv4)
        let b = ipv4Bytes(remoteIPv4)
        if let a, let b {
            let mask: [UInt8]
            if a[0] != b[0] || a[1] != b[1] {
                mask = [0xFF, 0xFF, 0x55, 0x55]
            } else if a[2] != b[2] {
                mask = [0xFF, 0xFF, 0xFF, 0x55]
            } else {
                // Same /24: include ports so multiple local peers stay distinct
                var buf = [UInt8]()
                let p1 = [a[0], a[1], a[2], a[3], UInt8(localPort >> 8), UInt8(localPort & 0xFF)]
                let p2 = [b[0], b[1], b[2], b[3], UInt8(remotePort >> 8), UInt8(remotePort & 0xFF)]
                if p1.lexicographicallyPrecedes(p2) {
                    buf.append(contentsOf: p1); buf.append(contentsOf: p2)
                } else {
                    buf.append(contentsOf: p2); buf.append(contentsOf: p1)
                }
                return CRC32C.checksum(buf)
            }
            let ma = zip(a, mask).map(&)
            let mb = zip(b, mask).map(&)
            var buf = [UInt8]()
            if ma.lexicographicallyPrecedes(mb) {
                buf.append(contentsOf: ma); buf.append(contentsOf: mb)
            } else {
                buf.append(contentsOf: mb); buf.append(contentsOf: ma)
            }
            return CRC32C.checksum(buf)
        }
        // Fallback deterministic score for hostnames/IPv6
        let pair = [localIPv4, remoteIPv4].sorted().joined(separator: "|")
        return CRC32C.checksum(Data(pair.utf8))
    }

    private static func ipv4Bytes(_ ip: String) -> [UInt8]? {
        DHTSecurity.parseStrictIPv4(ip)
    }
}

// MARK: - BEP 44 / BEP 46: DHT Arbitrary Data & Mutable Torrents

public struct DHTStoredItem: Sendable, Equatable {
    public let target: Data // 20-byte SHA-1 key
    public let value: BencodeValue
    public let sequence: Int64?
    public let publicKey: Data?
    public let signature: Data?
    public let salt: Data?

    public init(
        target: Data,
        value: BencodeValue,
        sequence: Int64? = nil,
        publicKey: Data? = nil,
        signature: Data? = nil,
        salt: Data? = nil
    ) {
        self.target = target
        self.value = value
        self.sequence = sequence
        self.publicKey = publicKey
        self.signature = signature
        self.salt = salt
    }

    /// Creates an immutable BEP 44 item whose target is `SHA1(bencode(v))`.
    public static func immutable(value: BencodeValue) -> DHTStoredItem {
        let encoded = BencodeEncoder().encode(value)
        let target = Data(Insecure.SHA1.hash(data: encoded))
        return DHTStoredItem(target: target, value: value)
    }

    /// Creates and signs a mutable BEP 44 item using Ed25519 (`Curve25519.Signing`).
    public static func mutable(
        value: BencodeValue,
        sequence: Int64,
        privateKey: Curve25519.Signing.PrivateKey,
        salt: Data = Data()
    ) throws -> DHTStoredItem {
        let encodedValue = BencodeEncoder().encode(value)
        let signPayload = mutableSignatureBuffer(encodedValue: encodedValue, sequence: sequence, salt: salt)
        let signature = try privateKey.signature(for: signPayload)
        let pubBytes = privateKey.publicKey.rawRepresentation
        var targetInput = Data()
        targetInput.append(pubBytes)
        targetInput.append(salt)
        let target = Data(Insecure.SHA1.hash(data: targetInput))
        return DHTStoredItem(
            target: target,
            value: value,
            sequence: sequence,
            publicKey: pubBytes,
            signature: signature,
            salt: salt.isEmpty ? nil : salt
        )
    }

    /// Creates a BEP 46 mutable torrent pointer value (`{"ih": <20-byte info_hash>}`).
    public static func mutableTorrentPointer(
        infoHash: InfoHash,
        sequence: Int64,
        privateKey: Curve25519.Signing.PrivateKey,
        salt: Data = Data()
    ) throws -> DHTStoredItem {
        let payload: BencodeValue = .dictionary([Data("ih".utf8): .bytes(infoHash.bytes)])
        return try mutable(value: payload, sequence: sequence, privateKey: privateKey, salt: salt)
    }

    public func verify() -> Bool {
        let encoded = BencodeEncoder().encode(value)
        if let seq = sequence, let pub = publicKey, let sig = signature {
            guard encoded.count <= 1000,
                  let key = try? Curve25519.Signing.PublicKey(rawRepresentation: pub) else { return false }
            let saltBytes = salt ?? Data()
            var targetInput = Data()
            targetInput.append(pub)
            targetInput.append(saltBytes)
            guard Data(Insecure.SHA1.hash(data: targetInput)) == target else { return false }
            let buf = Self.mutableSignatureBuffer(encodedValue: encoded, sequence: seq, salt: saltBytes)
            return key.isValidSignature(sig, for: buf)
        } else {
            return encoded.count <= 1000 && Data(Insecure.SHA1.hash(data: encoded)) == target
        }
    }

    private static func mutableSignatureBuffer(encodedValue: Data, sequence: Int64, salt: Data) -> Data {
        var buf = Data()
        if !salt.isEmpty {
            buf.append(contentsOf: "4:salt\(salt.count):".utf8)
            buf.append(salt)
        }
        buf.append(contentsOf: "3:seqi\(sequence)e1:v".utf8)
        buf.append(encodedValue)
        return buf
    }
}

// MARK: - BEP 47: Padding Files & Extended Attributes

public enum BEP47 {
    public static func isPaddingFile(pathComponents: [String], attributes: String? = nil) -> Bool {
        if let attributes, attributes.contains("p") { return true }
        return pathComponents.contains { $0.hasPrefix(".pad") || $0.hasPrefix("_____padding_file_") }
    }

    public static func isExecutable(attributes: String?) -> Bool {
        attributes?.contains("x") == true
    }

    public static func isHidden(attributes: String?) -> Bool {
        attributes?.contains("h") == true
    }

    public static func isSymlink(attributes: String?) -> Bool {
        attributes?.contains("l") == true
    }

    public static func applyExecutableBitIfNeeded(at url: URL, attributes: String?) {
        guard isExecutable(attributes: attributes) else { return }
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let perms = attrs[.posixPermissions] as? NSNumber {
            let updated = perms.intValue | 0o111
            try? fm.setAttributes([.posixPermissions: NSNumber(value: updated)], ofItemAtPath: url.path)
        }
    }
}

// MARK: - BEP 53: Select-Only Magnet Ranges (`so=`)

public enum BEP53 {
    /// Parses `so=0,2,4-7` into a set of zero-based file indices.
    public static func parseSelectOnly(_ value: String) -> Set<Int> {
        var result = Set<Int>()
        for token in value.split(separator: ",") {
            let trimmed = token.trimmingCharacters(in: .whitespaces)
            if let dash = trimmed.firstIndex(of: "-") {
                let startStr = trimmed[..<dash]
                let endStr = trimmed[trimmed.index(after: dash)...]
                if let start = Int(startStr), let end = Int(endStr), start >= 0, end >= start, (end - start) <= 100_000 {
                    for i in start...end { result.insert(i) }
                }
            } else if let idx = Int(trimmed), idx >= 0 {
                result.insert(idx)
            }
        }
        return result
    }

    /// Formats a set of file indices into compact BEP 53 range notation (`0,2,4-7`).
    public static func formatSelectOnly(_ indices: Set<Int>) -> String {
        let sorted = indices.filter { $0 >= 0 }.sorted()
        guard !sorted.isEmpty else { return "" }
        var ranges: [String] = []
        var start = sorted[0]
        var end = sorted[0]
        for idx in sorted.dropFirst() {
            if idx == end + 1 {
                end = idx
            } else {
                ranges.append(start == end ? "\(start)" : "\(start)-\(end)")
                start = idx
                end = idx
            }
        }
        ranges.append(start == end ? "\(start)" : "\(start)-\(end)")
        return ranges.joined(separator: ",")
    }
}

// MARK: - BEP 55: Holepunch Extension (`ut_holepunch`)

public enum HolepunchMessage: Sendable, Equatable {
    public enum MsgType: UInt8, Sendable {
        case rendezvous = 0
        case connect = 1
        case error = 2
    }

    public enum ErrorCode: UInt32, Sendable {
        case noSuchPeer = 1
        case notConnected = 2
        case noSupport = 3
        case noSelf = 4
    }

    case rendezvous(host: String, port: UInt16)
    case connect(host: String, port: UInt16)
    case error(host: String, port: UInt16, code: UInt32)

    public func encode() -> Data {
        var out = Data()
        switch self {
        case .rendezvous(let host, let port):
            out.append(MsgType.rendezvous.rawValue)
            appendAddress(host: host, port: port, into: &out)
        case .connect(let host, let port):
            out.append(MsgType.connect.rawValue)
            appendAddress(host: host, port: port, into: &out)
        case .error(let host, let port, let code):
            out.append(MsgType.error.rawValue)
            appendAddress(host: host, port: port, into: &out)
            out.appendBigEndian(code)
        }
        return out
    }

    public static func decode(from data: Data) -> HolepunchMessage? {
        let bytes = Array(data)
        guard bytes.count >= 8, let type = MsgType(rawValue: bytes[0]) else { return nil }
        let addrType = bytes[1]
        var offset = 2
        let host: String
        if addrType == 0 {
            guard bytes.count >= offset + 6 else { return nil }
            host = "\(bytes[offset]).\(bytes[offset+1]).\(bytes[offset+2]).\(bytes[offset+3])"
            offset += 4
        } else if addrType == 1 {
            guard bytes.count >= offset + 18 else { return nil }
            var groups: [String] = []
            for g in 0..<8 {
                let hi = UInt16(bytes[offset + g * 2])
                let lo = UInt16(bytes[offset + g * 2 + 1])
                groups.append(String((hi << 8) | lo, radix: 16))
            }
            host = groups.joined(separator: ":")
            offset += 16
        } else {
            return nil
        }
        let port = (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
        offset += 2

        switch type {
        case .rendezvous: return .rendezvous(host: host, port: port)
        case .connect: return .connect(host: host, port: port)
        case .error:
            guard bytes.count >= offset + 4 else { return nil }
            let code = (UInt32(bytes[offset]) << 24)
                | (UInt32(bytes[offset+1]) << 16)
                | (UInt32(bytes[offset+2]) << 8)
                | UInt32(bytes[offset+3])
            return .error(host: host, port: port, code: code)
        }
    }

    private func appendAddress(host: String, port: UInt16, into out: inout Data) {
        if let octets = DHTSecurity.parseStrictIPv4(host) {
            out.append(0) // IPv4
            out.append(contentsOf: octets)
        } else {
            out.append(1) // IPv6 placeholder zeros if invalid
            var addr = in6_addr()
            if inet_pton(AF_INET6, host, &addr) == 1 {
                Swift.withUnsafeBytes(of: &addr) { out.append(contentsOf: $0) }
            } else {
                out.append(contentsOf: [UInt8](repeating: 0, count: 16))
            }
        }
        out.appendBigEndian(port)
    }
}
