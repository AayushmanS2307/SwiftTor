import Foundation
import TorrentCore

/// BEP 29 uTP (Micro Transport Protocol) header codec & LEDBAT congestion controller.
public struct UTPHeader: Sendable, Equatable {
    public enum PacketType: UInt8, Sendable {
        case data = 0
        case fin = 1
        case state = 2
        case reset = 3
        case syn = 4
    }

    public static let byteLength = 20

    public let type: PacketType
    public let version: UInt8
    public let firstExtension: UInt8
    public let connectionID: UInt16
    public let timestampMicroseconds: UInt32
    public let timestampDiffMicroseconds: UInt32
    public let windowSize: UInt32
    public let sequenceNumber: UInt16
    public let ackNumber: UInt16

    public init(
        type: PacketType,
        version: UInt8 = 1,
        firstExtension: UInt8 = 0,
        connectionID: UInt16,
        timestampMicroseconds: UInt32,
        timestampDiffMicroseconds: UInt32,
        windowSize: UInt32,
        sequenceNumber: UInt16,
        ackNumber: UInt16
    ) {
        self.type = type
        self.version = version
        self.firstExtension = firstExtension
        self.connectionID = connectionID
        self.timestampMicroseconds = timestampMicroseconds
        self.timestampDiffMicroseconds = timestampDiffMicroseconds
        self.windowSize = windowSize
        self.sequenceNumber = sequenceNumber
        self.ackNumber = ackNumber
    }

    public func encode() -> Data {
        var out = Data(capacity: Self.byteLength)
        out.append((type.rawValue << 4) | (version & 0x0F))
        out.append(firstExtension)
        out.appendBigEndian(connectionID)
        out.appendBigEndian(timestampMicroseconds)
        out.appendBigEndian(timestampDiffMicroseconds)
        out.appendBigEndian(windowSize)
        out.appendBigEndian(sequenceNumber)
        out.appendBigEndian(ackNumber)
        return out
    }

    public static func decode(from data: Data) -> UTPHeader? {
        guard data.count >= byteLength else { return nil }
        let tv = data[data.startIndex]
        guard let pktType = PacketType(rawValue: tv >> 4) else { return nil }
        let version = tv & 0x0F
        guard version == 1 else { return nil }
        let ext = data[data.index(after: data.startIndex)]
        guard let connID = data.readUInt16BigEndian(at: 2),
              let ts = data.readUInt32BigEndian(at: 4),
              let tsDiff = data.readUInt32BigEndian(at: 8),
              let win = data.readUInt32BigEndian(at: 12),
              let seq = data.readUInt16BigEndian(at: 16),
              let ack = data.readUInt16BigEndian(at: 18) else { return nil }
        return UTPHeader(
            type: pktType,
            version: version,
            firstExtension: ext,
            connectionID: connID,
            timestampMicroseconds: ts,
            timestampDiffMicroseconds: tsDiff,
            windowSize: win,
            sequenceNumber: seq,
            ackNumber: ack
        )
    }
}

/// LEDBAT delay-based congestion controller (BEP 29 target queuing delay = 100 ms).
public struct LEDBATController: Sendable {
    public static let targetDelayMicroseconds: Double = 100_000
    public static let maxCWNDIncreaseBytes: Double = 3_000
    public static let minWindowBytes: Double = 1_500

    public private(set) var windowBytes: Double = 16_384
    private var baseDelaySamples: [UInt32] = []

    public init() {}

    public mutating func onAck(oneWayDelayMicroseconds: UInt32, bytesAcked: Int) {
        if baseDelaySamples.count >= 64 { baseDelaySamples.removeFirst() }
        baseDelaySamples.append(oneWayDelayMicroseconds)
        let baseDelay = Double(baseDelaySamples.min() ?? oneWayDelayMicroseconds)
        let queuingDelay = max(0, Double(oneWayDelayMicroseconds) - baseDelay)

        let offTarget = (Self.targetDelayMicroseconds - queuingDelay) / Self.targetDelayMicroseconds
        let scaledGain = Self.maxCWNDIncreaseBytes * offTarget * (Double(bytesAcked) / max(windowBytes, Self.minWindowBytes))
        windowBytes = max(Self.minWindowBytes, min(2_097_152, windowBytes + scaledGain))
    }

    public mutating func onPacketLoss() {
        windowBytes = max(Self.minWindowBytes, windowBytes * 0.5)
    }
}
