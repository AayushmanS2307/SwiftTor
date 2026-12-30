import Foundation
import Network
import TorrentCore

public struct SOCKS5Config: Sendable, Equatable {
    public let host: String
    public let port: UInt16
    public let username: String?
    public let password: String?

    public init(host: String, port: UInt16 = 1080, username: String? = nil, password: String? = nil) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }
}

/// RFC 1928 / RFC 1929 SOCKS5 client handshake with optional username/password auth and remote DNS.
public enum SOCKS5Handshake {
    public static func buildGreeting(supportsAuth: Bool) -> Data {
        if supportsAuth {
            return Data([0x05, 0x02, 0x00, 0x02]) // VER=5, NO AUTH (0x00) + USER/PASS (0x02)
        }
        return Data([0x05, 0x01, 0x00])
    }

    public static func buildAuthPacket(username: String, password: String) -> Data {
        let u = Array(username.utf8.prefix(255))
        let p = Array(password.utf8.prefix(255))
        var out = Data([0x01, UInt8(u.count)])
        out.append(contentsOf: u)
        out.append(UInt8(p.count))
        out.append(contentsOf: p)
        return out
    }

    /// Builds a CONNECT request using remote hostname resolution (`ATYP = 0x03`) to prevent DNS leaks.
    public static func buildConnectRequest(target: PeerEndpoint) -> Data {
        let hostBytes = Array(target.host.utf8.prefix(255))
        var out = Data([0x05, 0x01, 0x00, 0x03, UInt8(hostBytes.count)])
        out.append(contentsOf: hostBytes)
        out.appendBigEndian(target.port)
        return out
    }

    public static func isConnectReplySuccess(_ reply: Data) -> Bool {
        reply.count >= 2 && reply[0] == 0x05 && reply[1] == 0x00
    }
}
