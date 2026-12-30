import Foundation

/// Canonical BEP 3 Bencode encoder (dictionary keys sorted by raw byte order).
public struct BencodeEncoder: Sendable {
    public init() {}

    public func encode(_ value: BencodeValue) -> Data {
        var out = Data()
        encode(value, into: &out)
        return out
    }

    private func encode(_ value: BencodeValue, into out: inout Data) {
        switch value {
        case .integer(let intVal):
            out.append(UInt8(ascii: "i"))
            out.append(contentsOf: String(intVal).utf8)
            out.append(UInt8(ascii: "e"))

        case .bytes(let data):
            out.append(contentsOf: String(data.count).utf8)
            out.append(UInt8(ascii: ":"))
            out.append(data)

        case .list(let items):
            out.append(UInt8(ascii: "l"))
            for item in items {
                encode(item, into: &out)
            }
            out.append(UInt8(ascii: "e"))

        case .dictionary(let dict):
            out.append(UInt8(ascii: "d"))
            let sortedKeys = dict.keys.sorted { $0.lexicographicallyPrecedes($1) }
            for key in sortedKeys {
                out.append(contentsOf: String(key.count).utf8)
                out.append(UInt8(ascii: ":"))
                out.append(key)
                if let val = dict[key] {
                    encode(val, into: &out)
                }
            }
            out.append(UInt8(ascii: "e"))
        }
    }
}
