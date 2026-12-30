import Foundation
import CryptoKit

/// BitTorrent v2 (BEP 52) SHA-256 Merkle tree hashing and root verification utilities.
public enum MerkleTreeV2 {
    public static let blockSize = 16_384 // 16 KiB leaf block size mandated by BEP 52

    /// Computes the BEP 52 padded binary SHA-256 Merkle root for a file payload.
    public static func fileRoot(for data: Data) -> Data {
        if data.isEmpty {
            return Data(SHA256.hash(data: Data()))
        }
        var leaves: [Data] = []
        var offset = data.startIndex
        while offset < data.endIndex {
            let end = min(data.index(offset, offsetBy: blockSize, limitedBy: data.endIndex) ?? data.endIndex, data.endIndex)
            leaves.append(Data(SHA256.hash(data: data[offset..<end])))
            offset = end
        }
        return computeRoot(fromLeaves: leaves)
    }

    /// Streams a file in 16 KiB BEP 52 leaf chunks without loading the full file into memory.
    public static func fileRoot(fileURL: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var leaves: [Data] = []
        while let chunk = try handle.read(upToCount: blockSize), !chunk.isEmpty {
            leaves.append(Data(SHA256.hash(data: chunk)))
        }
        if leaves.isEmpty {
            return Data(SHA256.hash(data: Data()))
        }
        return computeRoot(fromLeaves: leaves)
    }

    /// Computes the root from an array of 32-byte leaf hashes, padding up to the next power of 2
    /// with zero hashes per BEP 52.
    public static func computeRoot(fromLeaves rawLeaves: [Data]) -> Data {
        guard !rawLeaves.isEmpty else { return Data(repeating: 0, count: 32) }
        if rawLeaves.count == 1 { return rawLeaves[0] }

        var level = rawLeaves
        var targetCount = 1
        while targetCount < level.count {
            targetCount <<= 1
        }
        let zeroHash = Data(repeating: 0, count: 32)
        while level.count < targetCount {
            level.append(zeroHash)
        }

        while level.count > 1 {
            var next: [Data] = []
            next.reserveCapacity(level.count / 2)
            var i = 0
            while i < level.count {
                var hasher = SHA256()
                hasher.update(data: level[i])
                hasher.update(data: level[i + 1])
                next.append(Data(hasher.finalize()))
                i += 2
            }
            level = next
        }
        return level[0]
    }

    /// Extracts a 32-byte BEP 52 `pieces root` or truncated 20-byte v1-compatible `btmh` info hash hex.
    public static func infoHashV2(from rawInfoBytes: Data) -> Data {
        Data(SHA256.hash(data: rawInfoBytes))
    }

    public static func truncatedV1CompatibleHex(from v2Hash: Data) -> String {
        v2Hash.prefix(20).map { String(format: "%02x", $0) }.joined()
    }
}
