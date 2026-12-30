import Foundation
import Testing
@testable import Bencode

@Suite("Bencode Codec Tests")
struct BencodeTests {
    @Test("Decode and encode integers including zero and negatives")
    func integers() throws {
        let decoder = BencodeDecoder()
        let encoder = BencodeEncoder()
        for value: Int64 in [0, 42, -99, 1_234_567_890] {
            let encoded = encoder.encode(.integer(value))
            let decoded = try decoder.decode(encoded)
            #expect(decoded == .integer(value))
        }
    }

    @Test("Reject leading zeros and negative zero integers")
    func invalidIntegers() {
        let decoder = BencodeDecoder()
        #expect(throws: BencodeError.self) { try decoder.decode(Data("i03e".utf8)) }
        #expect(throws: BencodeError.self) { try decoder.decode(Data("i-0e".utf8)) }
        #expect(throws: BencodeError.self) { try decoder.decode(Data("ie".utf8)) }
        #expect(throws: BencodeError.self) { try decoder.decode(Data("i-e".utf8)) }
    }

    @Test("Preserves exact raw info dictionary bytes even with non-canonical key order")
    func rawInfoSlicePreservation() throws {
        // Deliberately unsorted inside `info` (`z` before `a`)
        let rawInfo = Data("d1:z1:91:a1:1e".utf8)
        var full = Data("d4:info".utf8)
        full.append(rawInfo)
        full.append(UInt8(ascii: "e"))

        let result = try BencodeDecoder().decodeWithMetadata(full)
        let range = try #require(result.rawInfoRange)
        #expect(Data(full[range]) == rawInfo)
    }

    @Test("Round-trip nested dictionary with canonical key ordering")
    func canonicalEncoding() throws {
        let input: BencodeValue = .dictionary([
            Data("zeta".utf8): .integer(2),
            Data("alpha".utf8): .list([.bytes(Data("hi".utf8)), .integer(1)])
        ])
        let encoded = BencodeEncoder().encode(input)
        #expect(String(data: encoded, encoding: .utf8) == "d5:alphal2:hii1ee4:zetai2ee")
        let decoded = try BencodeDecoder(requireSortedKeys: true).decode(encoded)
        #expect(decoded == input)
    }

    @Test("Guards against excessive nesting depth")
    func maxDepthGuard() {
        let nested = String(repeating: "l", count: 80) + String(repeating: "e", count: 80)
        #expect(throws: BencodeError.maxDepthExceeded) {
            try BencodeDecoder(maxDepth: 32).decode(Data(nested.utf8))
        }
    }

    @Test("Allow trailing bytes for ut_metadata payload parsing")
    func allowTrailing() throws {
        let payload = Data("d8:msg_typei1e5:piecei0eeRAWBYTES".utf8)
        let res = try BencodeDecoder(allowTrailingData: true).decodeWithMetadata(payload)
        #expect(res.value["msg_type"]?.integerValue == 1)
        let trailing = Data(payload.suffix(from: payload.index(payload.startIndex, offsetBy: res.bytesConsumed)))
        #expect(String(data: trailing, encoding: .utf8) == "RAWBYTES")
    }
}
