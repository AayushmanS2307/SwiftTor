import Foundation

/// A strongly typed representation of a Bencode value (BEP 3).
public enum BencodeValue: Sendable, Equatable {
    case integer(Int64)
    case bytes(Data)
    case list([BencodeValue])
    case dictionary([Data: BencodeValue])

    public var integerValue: Int64? {
        if case .integer(let value) = self { return value }
        return nil
    }

    public var dataValue: Data? {
        if case .bytes(let data) = self { return data }
        return nil
    }

    public var stringValue: String? {
        guard case .bytes(let data) = self else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public var listValue: [BencodeValue]? {
        if case .list(let list) = self { return list }
        return nil
    }

    public var dictionaryValue: [Data: BencodeValue]? {
        if case .dictionary(let dict) = self { return dict }
        return nil
    }

    public subscript(key: String) -> BencodeValue? {
        guard case .dictionary(let dict) = self else { return nil }
        return dict[Data(key.utf8)]
    }

    public subscript(key: Data) -> BencodeValue? {
        guard case .dictionary(let dict) = self else { return nil }
        return dict[key]
    }
}

/// Output of decoding a Bencode payload, preserving the exact raw bytes of a
/// top-level `info` dictionary so `info_hash` can be computed without re-encoding.
public struct BencodeDecodeResult: Sendable, Equatable {
    public let value: BencodeValue
    public let rawInfoRange: Range<Data.Index>?
    public let bytesConsumed: Int

    public init(value: BencodeValue, rawInfoRange: Range<Data.Index>?, bytesConsumed: Int) {
        self.value = value
        self.rawInfoRange = rawInfoRange
        self.bytesConsumed = bytesConsumed
    }
}

public enum BencodeError: Error, Sendable, Equatable, LocalizedError {
    case unexpectedEndOfData
    case invalidToken(UInt8, offset: Int)
    case invalidInteger(offset: Int)
    case invalidStringLength(offset: Int)
    case maxDepthExceeded
    case trailingData(offset: Int)
    case duplicateDictionaryKey(offset: Int)
    case nonCanonicalKeyOrder(offset: Int)

    public var errorDescription: String? {
        switch self {
        case .unexpectedEndOfData: "Unexpected end of Bencode data."
        case .invalidToken(let byte, let offset): "Invalid Bencode token 0x\(String(byte, radix: 16)) at offset \(offset)."
        case .invalidInteger(let offset): "Invalid Bencode integer at offset \(offset)."
        case .invalidStringLength(let offset): "Invalid Bencode byte-string length at offset \(offset)."
        case .maxDepthExceeded: "Maximum Bencode nesting depth exceeded."
        case .trailingData(let offset): "Unexpected trailing bytes at offset \(offset)."
        case .duplicateDictionaryKey(let offset): "Duplicate Bencode dictionary key at offset \(offset)."
        case .nonCanonicalKeyOrder(let offset): "Unsorted Bencode dictionary key at offset \(offset)."
        }
    }
}
