import Foundation

/// Smooth async token-bucket bandwidth limiter. A limit of `0` means unlimited.
public actor TokenBucketLimiter {
    private final class LimitBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64

        init(_ initial: Int64) { self.value = initial }

        var current: Int64 {
            lock.lock(); defer { lock.unlock() }; return value
        }

        func set(_ newValue: Int64) {
            lock.lock(); value = newValue; lock.unlock()
        }
    }

    private let limitBox: LimitBox
    public private(set) var bytesPerSecond: Int64
    private var tokens: Double
    private var lastRefill: ContinuousClock.Instant
    private let clock = ContinuousClock()

    public init(bytesPerSecond: Int64 = 0) {
        let clamped = max(0, bytesPerSecond)
        self.limitBox = LimitBox(clamped)
        self.bytesPerSecond = clamped
        self.tokens = Double(clamped)
        self.lastRefill = ContinuousClock.now
    }

    public func setLimit(_ bytesPerSecond: Int64) {
        let clamped = max(0, bytesPerSecond)
        self.bytesPerSecond = clamped
        self.limitBox.set(clamped)
        if clamped > 0 {
            self.tokens = min(self.tokens, Double(clamped))
        }
        self.lastRefill = clock.now
    }

    /// Consumes `bytes` tokens, suspending only as long as needed to honor the rate cap.
    /// Fast-paths without an actor hop when unlimited (`bytesPerSecond == 0`).
    nonisolated public func consume(_ bytes: Int) async {
        guard bytes > 0, limitBox.current > 0 else { return }
        await consumeLimited(bytes)
    }

    private func consumeLimited(_ bytes: Int) async {
        guard bytes > 0, bytesPerSecond > 0 else { return }

        var remaining = Double(bytes)
        while remaining > 0 {
            refill()
            if bytesPerSecond == 0 { return } // Unlimited switched on while waiting

            if tokens >= remaining {
                tokens -= remaining
                return
            }

            let deficit = remaining - max(0, tokens)
            if tokens > 0 {
                remaining -= tokens
                tokens = 0
            }
            let waitSeconds = min(0.5, max(0.01, deficit / Double(bytesPerSecond)))
            try? await Task.sleep(for: .seconds(waitSeconds))
            if Task.isCancelled { return }
        }
    }

    private func refill() {
        guard bytesPerSecond > 0 else { return }
        let now = clock.now
        let elapsed = lastRefill.duration(to: now)
        lastRefill = now
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard seconds > 0 else { return }
        // Burst capacity capped at 1 second of bandwidth for smooth shaping
        tokens = min(Double(bytesPerSecond), tokens + seconds * Double(bytesPerSecond))
    }
}
