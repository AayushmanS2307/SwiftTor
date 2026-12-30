import Foundation

/// Strict BEP 3 Bencode decoder with raw `info` dictionary slice preservation.
public struct BencodeDecoder: Sendable {
    public var maxDepth: Int
    public var allowTrailingData: Bool
    public var requireSortedKeys: Bool

    public init(
        maxDepth: Int = 64,
        allowTrailingData: Bool = false,
        requireSortedKeys: Bool = false
    ) {
        self.maxDepth = maxDepth
        self.allowTrailingData = allowTrailingData
        self.requireSortedKeys = requireSortedKeys
    }

    public func decode(_ data: Data) throws -> BencodeValue {
        try decodeWithMetadata(data).value
    }

    public func decodeWithMetadata(_ data: Data) throws -> BencodeDecodeResult {
        var cursor = Cursor(bytes: data)
        let value = try parseValue(cursor: &cursor, depth: 0, captureTopLevelInfo: true)
        if !allowTrailingData && cursor.index < cursor.end {
            throw BencodeError.trailingData(offset: cursor.offset)
        }
        return BencodeDecodeResult(
            value: value,
            rawInfoRange: cursor.rawInfoRange,
            bytesConsumed: cursor.offset
        )
    }

    private struct Cursor {
        let data: Data
        let start: Data.Index
        let end: Data.Index
        var index: Data.Index
        var rawInfoRange: Range<Data.Index>?

        init(bytes: Data) {
            self.data = bytes
            self.start = bytes.startIndex
            self.end = bytes.endIndex
            self.index = bytes.startIndex
        }

        var offset: Int {
            data.distance(from: start, to: index)
        }

        var isAtEnd: Bool {
            index >= end
        }

        func peek() throws -> UInt8 {
            guard index < end else { throw BencodeError.unexpectedEndOfData }
            return data[index]
        }

        mutating func readByte() throws -> UInt8 {
            guard index < end else { throw BencodeError.unexpectedEndOfData }
            let byte = data[index]
            index = data.index(after: index)
            return byte
        }
    }

    private static let infoKey = Data("info".utf8)

    private func parseValue(
        cursor: inout Cursor,
        depth: Int,
        captureTopLevelInfo: Bool
    ) throws -> BencodeValue {
        guard depth <= maxDepth else { throw BencodeError.maxDepthExceeded }
        let token = try cursor.peek()
        switch token {
        case UInt8(ascii: "i"):
            return .integer(try parseInteger(cursor: &cursor))
        case UInt8(ascii: "l"):
            return .list(try parseList(cursor: &cursor, depth: depth + 1))
        case UInt8(ascii: "d"):
            return .dictionary(
                try parseDictionary(
                    cursor: &cursor,
                    depth: depth + 1,
                    isTopLevel: captureTopLevelInfo
                )
            )
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            return .bytes(try parseBytes(cursor: &cursor))
        default:
            throw BencodeError.invalidToken(token, offset: cursor.offset)
        }
    }

    private func parseInteger(cursor: inout Cursor) throws -> Int64 {
        let startOffset = cursor.offset
        _ = try cursor.readByte() // 'i'
        var isNegative = false
        var sawDigit = false
        var sawLeadingZero = false
        var acc: Int64 = 0
        while true {
            let byte = try cursor.readByte()
            if byte == UInt8(ascii: "e") {
                guard sawDigit else {
                    throw BencodeError.invalidInteger(offset: startOffset)
                }
                if isNegative && sawLeadingZero {
                    throw BencodeError.invalidInteger(offset: startOffset)
                }
                return acc
            }
            if byte == UInt8(ascii: "-") {
                guard !sawDigit && !isNegative else {
                    throw BencodeError.invalidInteger(offset: startOffset)
                }
                isNegative = true
                continue
            }
            guard byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") else {
                throw BencodeError.invalidInteger(offset: startOffset)
            }
            let digit = Int64(byte - UInt8(ascii: "0"))
            if !sawDigit {
                if digit == 0 {
                    if isNegative {
                        throw BencodeError.invalidInteger(offset: startOffset)
                    }
                    sawLeadingZero = true
                }
                sawDigit = true
                acc = isNegative ? -digit : digit
            } else {
                if sawLeadingZero {
                    throw BencodeError.invalidInteger(offset: startOffset)
                }
                let (mul, mulOverflow) = acc.multipliedReportingOverflow(by: 10)
                guard !mulOverflow else {
                    throw BencodeError.invalidInteger(offset: startOffset)
                }
                let (next, addOverflow) = isNegative
                    ? mul.subtractingReportingOverflow(digit)
                    : mul.addingReportingOverflow(digit)
                guard !addOverflow else {
                    throw BencodeError.invalidInteger(offset: startOffset)
                }
                acc = next
            }
        }
    }

    private func parseBytes(cursor: inout Cursor) throws -> Data {
        let startOffset = cursor.offset
        var sawDigit = false
        var sawLeadingZero = false
        var length = 0
        while true {
            let byte = try cursor.readByte()
            if byte == UInt8(ascii: ":") {
                guard sawDigit else {
                    throw BencodeError.invalidStringLength(offset: startOffset)
                }
                let remaining = cursor.data.distance(from: cursor.index, to: cursor.end)
                guard length <= remaining else {
                    throw BencodeError.unexpectedEndOfData
                }
                let valueEnd = cursor.data.index(cursor.index, offsetBy: length)
                let bytes = cursor.data[cursor.index..<valueEnd]
                cursor.index = valueEnd
                return Data(bytes)
            }
            guard byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") else {
                throw BencodeError.invalidStringLength(offset: startOffset)
            }
            let digit = Int(byte - UInt8(ascii: "0"))
            if !sawDigit {
                if digit == 0 { sawLeadingZero = true }
                sawDigit = true
                length = digit
            } else {
                if sawLeadingZero {
                    throw BencodeError.invalidStringLength(offset: startOffset)
                }
                let (mul, mulOverflow) = length.multipliedReportingOverflow(by: 10)
                guard !mulOverflow else {
                    throw BencodeError.invalidStringLength(offset: startOffset)
                }
                let (next, addOverflow) = mul.addingReportingOverflow(digit)
                guard !addOverflow else {
                    throw BencodeError.invalidStringLength(offset: startOffset)
                }
                length = next
            }
        }
    }

    private func parseList(cursor: inout Cursor, depth: Int) throws -> [BencodeValue] {
        _ = try cursor.readByte() // 'l'
        var items: [BencodeValue] = []
        while try cursor.peek() != UInt8(ascii: "e") {
            items.append(try parseValue(cursor: &cursor, depth: depth, captureTopLevelInfo: false))
        }
        _ = try cursor.readByte() // 'e'
        return items
    }

    private func parseDictionary(
        cursor: inout Cursor,
        depth: Int,
        isTopLevel: Bool
    ) throws -> [Data: BencodeValue] {
        _ = try cursor.readByte() // 'd'
        var dict: [Data: BencodeValue] = [:]
        var previousKey: Data?

        while try cursor.peek() != UInt8(ascii: "e") {
            let keyOffset = cursor.offset
            let key = try parseBytes(cursor: &cursor)
            if dict[key] != nil {
                throw BencodeError.duplicateDictionaryKey(offset: keyOffset)
            }
            if requireSortedKeys, let prev = previousKey, !prev.lexicographicallyPrecedes(key) {
                throw BencodeError.nonCanonicalKeyOrder(offset: keyOffset)
            }
            previousKey = key

            let valueStart = cursor.index
            let value = try parseValue(cursor: &cursor, depth: depth, captureTopLevelInfo: false)
            let valueEnd = cursor.index

            if isTopLevel && key == Self.infoKey {
                cursor.rawInfoRange = valueStart..<valueEnd
            }

            dict[key] = value
        }
        _ = try cursor.readByte() // 'e'
        return dict
    }
}
