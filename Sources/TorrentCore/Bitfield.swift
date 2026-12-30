import Foundation

/// Compact MSB-first bitfield matching the BitTorrent wire specification (BEP 3).
public struct Bitfield: Sendable, Equatable, Codable {
    public let count: Int
    public private(set) var bytes: [UInt8]
    public private(set) var setCount: Int

    public init(count: Int, filled: Bool = false) {
        self.count = max(0, count)
        let byteCount = (self.count + 7) / 8
        if filled && self.count > 0 {
            var arr = [UInt8](repeating: 0xFF, count: byteCount)
            let remainder = self.count % 8
            if remainder != 0 {
                let mask = UInt8(0xFF) << (8 - remainder)
                arr[byteCount - 1] = mask
            }
            self.bytes = arr
            self.setCount = self.count
        } else {
            self.bytes = [UInt8](repeating: 0, count: byteCount)
            self.setCount = 0
        }
    }

    /// Initializes from wire bytes, masking spare trailing bits and validating length.
    public init?(count: Int, wireData: Data) {
        let expectedBytes = (max(0, count) + 7) / 8
        guard wireData.count == expectedBytes else { return nil }
        self.count = max(0, count)
        var arr = [UInt8](unsafeUninitializedCapacity: expectedBytes) { dst, initializedCount in
            wireData.withUnsafeBytes { raw in
                let src = raw.bindMemory(to: UInt8.self)
                for i in 0..<expectedBytes {
                    dst[i] = src[i]
                }
            }
            initializedCount = expectedBytes
        }
        if self.count > 0 {
            let remainder = self.count % 8
            if remainder != 0 {
                let mask = UInt8(0xFF) << (8 - remainder)
                arr[expectedBytes - 1] &= mask
            }
        }
        var totalSet = 0
        for byte in arr { totalSet += byte.nonzeroBitCount }
        self.bytes = arr
        self.setCount = totalSet
    }

    public func contains(_ index: Int) -> Bool {
        guard index >= 0 && index < count else { return false }
        let byteIndex = index >> 3
        let bitOffset = 7 - (index & 7)
        return (bytes[byteIndex] & (1 << bitOffset)) != 0
    }

    public mutating func set(_ index: Int, _ value: Bool = true) {
        guard index >= 0 && index < count else { return }
        let byteIndex = index >> 3
        let mask = UInt8(1 << (7 - (index & 7)))
        let wasSet = (bytes[byteIndex] & mask) != 0
        if value && !wasSet {
            bytes[byteIndex] |= mask
            setCount += 1
        } else if !value && wasSet {
            bytes[byteIndex] &= ~mask
            setCount -= 1
        }
    }

    public var isComplete: Bool {
        setCount == count
    }

    public var fractionComplete: Double {
        guard count > 0 else { return 0 }
        return Double(setCount) / Double(count)
    }

    public var wireData: Data {
        Data(bytes)
    }

    public var isEmpty: Bool {
        setCount == 0
    }

    public func intersects(_ other: Bitfield) -> Bool {
        let limit = min(bytes.count, other.bytes.count)
        for i in 0..<limit {
            if (bytes[i] & other.bytes[i]) != 0 { return true }
        }
        return false
    }
}
