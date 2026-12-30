import Foundation
import CryptoKit

/// A 20-byte BitTorrent v1 info hash (SHA-1 of the raw bencoded `info` dictionary).
public struct InfoHash: Sendable, Hashable, Codable, CustomStringConvertible {
    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == 20 else { return nil }
        self.bytes = bytes
    }

    /// Computes the SHA-1 digest of raw `info` dictionary bytes using CryptoKit.
    public static func sha1(of rawInfoBytes: Data) -> InfoHash {
        let digest = Insecure.SHA1.hash(data: rawInfoBytes)
        return InfoHash(bytes: Data(digest))!
    }

    /// Parses a 40-character hexadecimal string or a 32-character Base32 string.
    public init?(string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count == 40, let data = Data(hexString: trimmed), data.count == 20 {
            self.bytes = data
        } else if trimmed.count == 32, let data = Data(base32String: trimmed), data.count == 20 {
            self.bytes = data
        } else {
            return nil
        }
    }

    public var hexString: String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    public var percentEncoded: String {
        bytes.map { String(format: "%%%02X", $0) }.joined()
    }

    public var description: String {
        hexString
    }
}

public extension Data {
    init?(hexString: String) {
        guard hexString.count.isMultiple(of: 2) else { return nil }
        var data = Data(capacity: hexString.count / 2)
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let nextIndex = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<nextIndex], radix: 16) else { return nil }
            data.append(byte)
            index = nextIndex
        }
        self = data
    }

    /// RFC 4648 Base32 decoder (case-insensitive, padding optional) for magnet BTIH URNs.
    init?(base32String: String) {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var lookup = [UInt8: UInt8]()
        for (i, ch) in alphabet.enumerated() {
            lookup[ch.asciiValue!] = UInt8(i)
        }
        var buffer: UInt64 = 0
        var bitsLeft = 0
        var output = Data()

        for scalar in base32String.uppercased().utf8 {
            if scalar == UInt8(ascii: "=") { break }
            guard let value = lookup[scalar] else { return nil }
            buffer = (buffer << 5) | UInt64(value)
            bitsLeft += 5
            if bitsLeft >= 8 {
                bitsLeft -= 8
                output.append(UInt8((buffer >> bitsLeft) & 0xFF))
            }
        }
        self = output
    }
}
