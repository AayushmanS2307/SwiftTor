import Foundation

public enum ThermalLevel: String, Sendable, Equatable {
    case nominal = "Nominal"
    case fair = "Fair"
    case serious = "Serious"
    case critical = "Critical"

    public var recommendedPeerScale: Double {
        switch self {
        case .nominal: 1.0
        case .fair: 0.85
        case .serious: 0.5
        case .critical: 0.25
        }
    }

    public var shouldThrottle: Bool {
        self == .serious || self == .critical
    }

    public static var current: ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: .nominal
        case .fair: .fair
        case .serious: .serious
        case .critical: .critical
        @unknown default: .nominal
        }
    }
}

/// Monitors Apple Silicon thermal state (`ProcessInfo.thermalStateDidChangeNotification`)
/// so SwiftTor can step down CPU/upload load automatically on passively cooled Macs.
public final class ThermalMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var observer: NSObjectProtocol?

    public init() {}

    deinit {
        stop()
    }

    public func start(onChange: @escaping @Sendable (ThermalLevel) -> Void) {
        stop()
        onChange(ThermalLevel.current)
        let obs = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            onChange(ThermalLevel.current)
        }
        lock.lock()
        observer = obs
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let obs = observer
        observer = nil
        lock.unlock()
        if let obs {
            NotificationCenter.default.removeObserver(obs)
        }
    }
}
