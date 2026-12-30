import Foundation
import Darwin

public struct PortMappingResult: Sendable, Equatable {
    public let protocolName: String
    public let externalPort: UInt16
    public let internalPort: UInt16
    public let lifetimeSeconds: UInt32
}

/// Pure-Swift NAT-PMP (RFC 6886) and UPnP SSDP port mapper for automatic router forwarding.
public actor PortMapper {
    public private(set) var activeMapping: PortMappingResult?

    public init() {}

    /// Attempts NAT-PMP first against the provided/guessed gateway, then falls back to UPnP SSDP discovery.
    public func mapTCPPort(internalPort: UInt16, externalPort: UInt16? = nil, lifetime: UInt32 = 3600) async -> PortMappingResult? {
        guard internalPort > 0 else { return nil }
        let extPort = externalPort ?? internalPort

        if let gateway = Self.guessDefaultGatewayIPv4(),
           let natResult = try? mapNATPMP(gateway: gateway, internalPort: internalPort, externalPort: extPort, lifetime: lifetime) {
            activeMapping = natResult
            return natResult
        }

        if let upnpLocation = try? discoverUPnPControlLocation(),
           let upnpResult = try? await mapUPnP(controlURL: upnpLocation, internalPort: internalPort, externalPort: extPort, lifetime: lifetime) {
            activeMapping = upnpResult
            return upnpResult
        }

        return nil
    }

    public func unmap() async {
        guard let existing = activeMapping else { return }
        if existing.protocolName == "NAT-PMP", let gateway = Self.guessDefaultGatewayIPv4() {
            _ = try? mapNATPMP(gateway: gateway, internalPort: existing.internalPort, externalPort: 0, lifetime: 0)
        }
        activeMapping = nil
    }

    // MARK: - NAT-PMP (RFC 6886)

    private func mapNATPMP(gateway: String, internalPort: UInt16, externalPort: UInt16, lifetime: UInt32) throws -> PortMappingResult {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw URLError(.cannotConnectToHost) }
        defer { Darwin.close(fd) }

        var tv = timeval(tv_sec: 1, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(5351).bigEndian
        inet_pton(AF_INET, gateway, &addr.sin_addr)

        // Version 0, Opcode 2 (TCP), Reserved 0, internalPort, externalPort, lifetime
        var req = Data([0, 2, 0, 0])
        req.appendBigEndian(internalPort)
        req.appendBigEndian(externalPort)
        req.appendBigEndian(lifetime)

        let sent = req.withUnsafeBytes { raw in
            withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.sendto(fd, raw.baseAddress, req.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == req.count else { throw URLError(.cannotConnectToHost) }

        var buf = [UInt8](repeating: 0, count: 64)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        guard n >= 16 else { throw URLError(.timedOut) }
        let reply = Data(bytes: buf, count: n)
        guard reply[0] == 0, reply[1] == 130 else { throw URLError(.badServerResponse) }
        let resultCode = reply.readUInt16BigEndian(at: 2) ?? 1
        guard resultCode == 0 else { throw URLError(.cannotConnectToHost) }
        let mappedInternal = reply.readUInt16BigEndian(at: 8) ?? internalPort
        let mappedExternal = reply.readUInt16BigEndian(at: 10) ?? externalPort
        let mappedLife = reply.readUInt32BigEndian(at: 12) ?? lifetime

        return PortMappingResult(
            protocolName: "NAT-PMP",
            externalPort: mappedExternal,
            internalPort: mappedInternal,
            lifetimeSeconds: mappedLife
        )
    }

    // MARK: - UPnP SSDP Discovery + SOAP AddPortMapping

    private func discoverUPnPControlLocation() throws -> URL? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var tv = timeval(tv_sec: 1, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var dest = sockaddr_in()
        dest.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(1900).bigEndian
        inet_pton(AF_INET, "239.255.255.250", &dest.sin_addr)

        let search = [
            "M-SEARCH * HTTP/1.1",
            "HOST: 239.255.255.250:1900",
            "ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1",
            "MAN: \"ssdp:discover\"",
            "MX: 1",
            "", ""
        ].joined(separator: "\r\n")
        let data = Data(search.utf8)
        _ = data.withUnsafeBytes { raw in
            withUnsafePointer(to: &dest) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.sendto(fd, raw.baseAddress, data.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }

        var buf = [UInt8](repeating: 0, count: 4096)
        let n = Darwin.recv(fd, &buf, buf.count, 0)
        guard n > 0, let text = String(bytes: buf.prefix(n), encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix("location:") {
                let rawURL = line.dropFirst(9).trimmingCharacters(in: .whitespaces)
                return URL(string: rawURL)
            }
        }
        return nil
    }

    private func mapUPnP(controlURL: URL, internalPort: UInt16, externalPort: UInt16, lifetime: UInt32) async throws -> PortMappingResult {
        guard Self.isSafeLANControlURL(controlURL) else {
            throw URLError(.unsupportedURL)
        }
        guard let localIP = NetworkInterfaceHelper.primaryIPv4Address() else {
            throw URLError(.notConnectedToInternet)
        }
        let body = """
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
        <s:Body><u:AddPortMapping xmlns:u="urn:schemas-upnp-org:service:WANIPConnection:1">
        <NewRemoteHost></NewRemoteHost>
        <NewExternalPort>\(externalPort)</NewExternalPort>
        <NewProtocol>TCP</NewProtocol>
        <NewInternalPort>\(internalPort)</NewInternalPort>
        <NewInternalClient>\(localIP)</NewInternalClient>
        <NewEnabled>1</NewEnabled>
        <NewPortMappingDescription>SwiftTor</NewPortMappingDescription>
        <NewLeaseDuration>\(lifetime)</NewLeaseDuration>
        </u:AddPortMapping></s:Body></s:Envelope>
        """
        var req = URLRequest(url: controlURL, timeoutInterval: 5)
        req.httpMethod = "POST"
        req.httpBody = Data(body.utf8)
        req.setValue("text/xml; charset=\"utf-8\"", forHTTPHeaderField: "Content-Type")
        req.setValue("\"urn:schemas-upnp-org:service:WANIPConnection:1#AddPortMapping\"", forHTTPHeaderField: "SOAPAction")

        let (_, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) {
            return PortMappingResult(
                protocolName: "UPnP",
                externalPort: externalPort,
                internalPort: internalPort,
                lifetimeSeconds: lifetime
            )
        }
        throw URLError(.badServerResponse)
    }

    private static func guessDefaultGatewayIPv4() -> String? {
        guard let local = NetworkInterfaceHelper.primaryIPv4Address() else { return nil }
        let parts = local.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return "\(parts[0]).\(parts[1]).\(parts[2]).1"
    }

    /// Rejects non-HTTP(S) schemes and loopback/public hosts from unauthenticated SSDP replies (SSRF defense).
    static func isSafeLANControlURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host else { return false }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let o = parts.compactMap { UInt8($0) }
        guard o.count == 4 else { return false }
        if o[0] == 10 { return true }
        if o[0] == 172 && (16...31).contains(o[1]) { return true }
        if o[0] == 192 && o[1] == 168 { return true }
        if o[0] == 169 && o[1] == 254 { return true }
        return false
    }
}
