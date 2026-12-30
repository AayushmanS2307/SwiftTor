import Foundation
import Darwin
import Network

public struct NetworkInterfaceInfo: Sendable, Hashable, Identifiable {
    public var id: String { name }
    public let name: String
    public let ipv4Address: String
    public let isVPNTunnel: Bool

    public var displayLabel: String {
        isVPNTunnel ? "\(name) (VPN • \(ipv4Address))" : "\(name) (\(ipv4Address))"
    }
}

/// Lists active network interfaces (`en0`, `utun*`, etc.) and enforces VPN kill-switch binding.
public enum NetworkInterfaceHelper {
    public static func availableInterfaces() -> [NetworkInterfaceInfo] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var results: [NetworkInterfaceInfo] = []
        var seen = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = first

        while let entry = cursor {
            let addr = entry.pointee
            let flags = Int32(addr.ifa_flags)
            let isUp = (flags & IFF_UP) != 0 && (flags & IFF_RUNNING) != 0 && (flags & IFF_LOOPBACK) == 0
            if isUp, let sa = addr.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), let rawName = addr.ifa_name {
                let name = String(cString: rawName)
                if !seen.contains(name) {
                    var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                        var addrCopy = sin.pointee.sin_addr
                        inet_ntop(AF_INET, &addrCopy, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                    }
                    let ip = String(decoding: ipBuf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
                    seen.insert(name)
                    results.append(NetworkInterfaceInfo(
                        name: name,
                        ipv4Address: ip,
                        isVPNTunnel: name.hasPrefix("utun") || name.hasPrefix("ppp") || name.hasPrefix("ipsec")
                    ))
                }
            }
            cursor = addr.ifa_next
        }
        return results.sorted { $0.name < $1.name }
    }

    public static func primaryIPv4Address() -> String? {
        availableInterfaces().first { !$0.isVPNTunnel }?.ipv4Address ?? availableInterfaces().first?.ipv4Address
    }

    public static func isInterfaceActive(_ name: String) -> Bool {
        availableInterfaces().contains { $0.name == name }
    }

    /// Configures `NWParameters` to bind strictly to `interfaceName` (fail-closed VPN kill switch).
    /// Returns `false` if the requested interface is currently offline/missing.
    public static func applyBinding(to params: NWParameters, interfaceName: String?) -> Bool {
        guard let interfaceName, !interfaceName.isEmpty else { return true }
        guard let iface = availableInterfaces().first(where: { $0.name == interfaceName }) else {
            return false // VPN kill switch: requested interface is down -> refuse connection!
        }
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(iface.ipv4Address),
            port: .any
        )
        return true
    }
}
