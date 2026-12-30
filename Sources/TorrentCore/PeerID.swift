import Foundation

/// Generates Azureus-style 20-byte peer IDs (`-ST0100-<12 random bytes>`).
public enum PeerID {
    public static let clientName = "SwiftTor 1.0"
    public static let prefix = "-ST0100-"

    public static func generate() -> Data {
        var bytes = Data(prefix.utf8)
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)
        while bytes.count < 20 {
            bytes.append(alphabet.randomElement()!)
        }
        return bytes
    }

    /// Best-effort client name decoded from a peer's 20-byte peer_id.
    public static func decodeClientName(from peerID: Data) -> String {
        guard peerID.count >= 8,
              let ascii = String(bytes: peerID.prefix(8), encoding: .ascii),
              ascii.hasPrefix("-") else {
            return "Unknown"
        }
        let code = String(ascii.dropFirst().prefix(2))
        let ver = String(ascii.dropFirst(3).prefix(4))
        let formattedVer = ver.map(String.init).joined(separator: ".")
        switch code {
        case "ST": return "SwiftTor \(formattedVer)"
        case "TR": return "Transmission \(formattedVer)"
        case "qB": return "qBittorrent \(formattedVer)"
        case "UT": return "µTorrent \(formattedVer)"
        case "DE": return "Deluge \(formattedVer)"
        case "LT": return "libtorrent \(formattedVer)"
        case "lt": return "libTorrent \(formattedVer)"
        case "AZ": return "Azureus \(formattedVer)"
        case "WW": return "WebTorrent \(formattedVer)"
        case "FD": return "FDM \(formattedVer)"
        default: return "\(code) \(formattedVer)"
        }
    }
}
