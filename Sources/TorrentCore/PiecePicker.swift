import Foundation

public enum PieceSelectionStrategy: String, Sendable, Codable, CaseIterable {
    case rarestFirst
    case sequential
}

/// Chooses the next piece to request from a peer using rarest-first (with random-first bootstrap),
/// sequential mode, file priorities (respecting shared boundary pieces), and endgame tracking.
public struct PiecePicker: Sendable {
    public let pieceCount: Int
    public private(set) var piecePriorities: [FilePriority]
    public private(set) var availability: [Int]
    public var strategy: PieceSelectionStrategy
    public var prioritizeFirstAndLastPieces: Bool

    public init(
        pieceCount: Int,
        strategy: PieceSelectionStrategy = .rarestFirst,
        prioritizeFirstAndLastPieces: Bool = false
    ) {
        self.pieceCount = max(0, pieceCount)
        self.piecePriorities = [FilePriority](repeating: .normal, count: self.pieceCount)
        self.availability = [Int](repeating: 0, count: self.pieceCount)
        self.strategy = strategy
        self.prioritizeFirstAndLastPieces = prioritizeFirstAndLastPieces
    }

    /// Recomputes per-piece effective priority from per-file priorities.
    /// Any piece shared by a `.skip` file and a wanted file gets the highest wanted priority.
    /// When `prioritizeFirstAndLastPieces` is enabled (e.g. sequential streaming), the first and last
    /// pieces of each wanted file are promoted to `.high` for rapid container header inspection.
    public mutating func updatePriorities(metadata: TorrentMetadata, filePriorities: [FilePriority]) {
        var next = [FilePriority](repeating: .skip, count: pieceCount)
        for (fileIndex, file) in metadata.files.enumerated() {
            let prio = fileIndex < filePriorities.count ? filePriorities[fileIndex] : .normal
            guard prio > .skip, file.length > 0 else { continue }
            let range = metadata.pieceRange(forFileAt: fileIndex)
            for piece in range {
                if prio > next[piece] {
                    next[piece] = prio
                }
            }
            if prioritizeFirstAndLastPieces && strategy == .sequential && !range.isEmpty {
                let edgeCount = min(2, range.count)
                for offset in 0..<edgeCount {
                    let first = range.lowerBound + offset
                    let last = range.upperBound - 1 - offset
                    if first < pieceCount, next[first] > .skip { next[first] = .high }
                    if last >= 0 && last < pieceCount, next[last] > .skip { next[last] = .high }
                }
            }
        }
        self.piecePriorities = next
    }

    public mutating func addPeerBitfield(_ bitfield: Bitfield) {
        let limit = min(pieceCount, bitfield.count)
        for i in 0..<limit where bitfield.contains(i) {
            availability[i] += 1
        }
    }

    public mutating func removePeerBitfield(_ bitfield: Bitfield) {
        let limit = min(pieceCount, bitfield.count)
        for i in 0..<limit where bitfield.contains(i) {
            availability[i] = max(0, availability[i] - 1)
        }
    }

    public mutating func peerGainedPiece(_ index: Int) {
        guard index >= 0 && index < pieceCount else { return }
        availability[index] += 1
    }

    /// Picks the best piece available from `peerBitfield` that we still need and isn't already assigned.
    /// Single-pass zero-allocation selection using reservoir sampling for ties.
    public func nextPiece(
        have: Bitfield,
        peerBitfield: Bitfield,
        inProgress: Set<Int>
    ) -> Int? {
        if strategy == .sequential {
            var bestIndex: Int?
            var bestPriority: FilePriority = .skip
            for i in 0..<pieceCount {
                let prio = piecePriorities[i]
                guard prio > .skip, prio > bestPriority else { continue }
                if have.contains(i) || !peerBitfield.contains(i) || inProgress.contains(i) { continue }
                bestPriority = prio
                bestIndex = i
                if prio == .high { return i }
            }
            return bestIndex
        }

        // Random-first bootstrap: reservoir sample uniformly among highest priority candidates
        if have.setCount == 0 {
            var bestPriority: FilePriority = .skip
            var chosen: Int?
            var tieCount = 0
            for i in 0..<pieceCount {
                let prio = piecePriorities[i]
                guard prio > .skip, prio >= bestPriority else { continue }
                if have.contains(i) || !peerBitfield.contains(i) || inProgress.contains(i) { continue }
                if prio > bestPriority {
                    bestPriority = prio
                    chosen = i
                    tieCount = 1
                } else {
                    tieCount += 1
                    if Int.random(in: 0..<tieCount) == 0 {
                        chosen = i
                    }
                }
            }
            return chosen
        }

        // Rarest-first weighted by priority (high > normal > low) with zero-allocation tie reservoir
        var bestPriority: FilePriority = .skip
        var bestAvailability = Int.max
        var chosen: Int?
        var tieCount = 0

        for i in 0..<pieceCount {
            let prio = piecePriorities[i]
            guard prio > .skip, prio >= bestPriority else { continue }
            let avail = availability[i]
            if prio == bestPriority && avail > bestAvailability { continue }
            if have.contains(i) || !peerBitfield.contains(i) || inProgress.contains(i) { continue }

            if prio > bestPriority || avail < bestAvailability {
                bestPriority = prio
                bestAvailability = avail
                chosen = i
                tieCount = 1
            } else {
                tieCount += 1
                if Int.random(in: 0..<tieCount) == 0 {
                    chosen = i
                }
            }
        }
        return chosen
    }

    /// Count of wanted (non-skipped) pieces.
    public var wantedPieceCount: Int {
        piecePriorities.reduce(0) { $0 + ($1 > .skip ? 1 : 0) }
    }

    /// True if all wanted pieces are already completed or currently being downloaded.
    public func shouldEnterEndgame(have: Bitfield, inProgress: Set<Int>) -> Bool {
        var missingCount = 0
        for i in 0..<pieceCount where piecePriorities[i] > .skip && !have.contains(i) {
            missingCount += 1
            if !inProgress.contains(i) {
                return false
            }
        }
        return missingCount > 0
    }
}
