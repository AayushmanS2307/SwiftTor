import Foundation
import CryptoKit

/// Pure-Swift RC4 stream cipher and MSE/PE (Message Stream Encryption) key derivation helpers.
/// Note: MSE/PE provides traffic obfuscation against naive DPI throttling; it is not strong
/// end-to-end cryptographic confidentiality.
public struct RC4Cipher: Sendable {
    private var s: [UInt8]
    private var i: Int = 0
    private var j: Int = 0

    public init(key: Data) {
        var state = Array<UInt8>(0...255)
        let keyBytes = Array(key)
        var jIdx = 0
        if !keyBytes.isEmpty {
            for idx in 0..<256 {
                jIdx = (jIdx + Int(state[idx]) + Int(keyBytes[idx % keyBytes.count])) & 0xFF
                state.swapAt(idx, jIdx)
            }
        }
        self.s = state
    }

    /// Discards initial keystream bytes (MSE/PE drops the first 1024 bytes).
    public mutating func discard(_ count: Int) {
        guard count > 0 else { return }
        for _ in 0..<count {
            _ = nextByte()
        }
    }

    public mutating func process(_ data: Data) -> Data {
        var out = Data(count: data.count)
        out.withUnsafeMutableBytes { dstRaw in
            data.withUnsafeBytes { srcRaw in
                guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let src = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for idx in 0..<srcRaw.count {
                    dst[idx] = src[idx] ^ nextByte()
                }
            }
        }
        return out
    }

    public mutating func processInPlace(_ data: inout Data) {
        data.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for idx in 0..<raw.count {
                ptr[idx] ^= nextByte()
            }
        }
    }

    private mutating func nextByte() -> UInt8 {
        i = (i + 1) & 0xFF
        j = (j + Int(s[i])) & 0xFF
        s.swapAt(i, j)
        return s[(Int(s[i]) + Int(s[j])) & 0xFF]
    }
}

public enum MSEEncryption {
    public static let cryptoProvidePlaintext: UInt32 = 0x01
    public static let cryptoProvideRC4: UInt32 = 0x02

    /// Standard 768-bit Oakley Group 1 safe prime P used by BitTorrent MSE/PE.
    public static let primeHex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1" +
        "29024E088A67CC74020BBEA63B139B22514A08798E3404DD" +
        "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245" +
        "E485B576625E7EC6F44C42E9A63A36210000000000090563"

    public static func deriveRC4Key(sharedSecret: Data, infoHash: InfoHash, initiator: Bool) -> Data {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data((initiator ? "keyA" : "keyB").utf8))
        hasher.update(data: sharedSecret)
        hasher.update(data: infoHash.bytes)
        return Data(hasher.finalize())
    }

    public static func verificationHash(tag: String, sharedSecret: Data, infoHash: InfoHash? = nil) -> Data {
        var hasher = Insecure.SHA1()
        hasher.update(data: Data(tag.utf8))
        hasher.update(data: sharedSecret)
        if let infoHash {
            hasher.update(data: infoHash.bytes)
        }
        return Data(hasher.finalize())
    }
}
