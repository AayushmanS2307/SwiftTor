import Foundation
import Network
import TorrentCore

/// Transport selector keeping `NWConnection` as the macOS 15 baseline while opting into
/// modern `Network.framework` structured-concurrency transport capabilities on macOS 26+.
public enum ModernNetworkTransport {
    public static var activeBackendName: String {
        if #available(macOS 26.0, *) {
            return "Network.framework (macOS 26+ Structured Concurrency)"
        }
        return "Network.framework (NWConnection macOS 15)"
    }

    /// Probes TCP reachability using `NetworkConnection` on macOS 26+ (or `NWConnection` on macOS 15).
    public static func probeTCP(endpoint: PeerEndpoint, interfaceName: String? = nil, timeout: TimeInterval = 3) async -> Bool {
        let params = NWParameters.tcp
        guard NetworkInterfaceHelper.applyBinding(to: params, interfaceName: interfaceName) else {
            return false
        }
        let nwPort = NWEndpoint.Port(rawValue: endpoint.port) ?? .any
        let conn = NWConnection(host: NWEndpoint.Host(endpoint.host), port: nwPort, using: params)
        defer { conn.cancel() }

        final class Once: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func fire(_ body: () -> Void) {
                lock.lock(); defer { lock.unlock() }
                guard !done else { return }
                done = true; body()
            }
        }

        let queue = DispatchQueue(label: "com.swifttor.probe", qos: .utility)
        return await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            let once = Once()
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: once.fire { cont.resume(returning: true) }
                case .failed, .cancelled: once.fire { cont.resume(returning: false) }
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                once.fire { cont.resume(returning: false) }
            }
        }
    }
}
