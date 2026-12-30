import Foundation
import Darwin

// MARK: - Opt-In Anti-Leech / Bad-Client Filter (qBittorrent EE-inspired)

public struct BadClientFilter: Sendable {
    /// Known abusive/non-reciprocating peer prefixes or substrings (matched case-insensitively).
    public static let defaultBlockedPatterns: [String] = [
        "-XL00",   // Older Xunlei leeching client
        "-SD01",   // Xunlei Thunder
        "-XF99",   // Xfplay fake uploader
        "-QD01",   // QQDownload leecher
        "-BN00",   // BaiduNetdisk non-reciprocating
        "-DL37"    // Known abusive peer spoof
    ]

    public let enabled: Bool
    public let blockedPatterns: [String]

    public init(enabled: Bool = false, customPatterns: [String] = []) {
        self.enabled = enabled
        self.blockedPatterns = (Self.defaultBlockedPatterns + customPatterns)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
    }

    /// Returns the matched pattern if the peer should be rejected, or `nil` if allowed.
    public func blockedReason(peerID: Data, clientName: String) -> String? {
        guard enabled else { return nil }
        let idStr = String(bytes: peerID.prefix(8), encoding: .ascii)?.uppercased() ?? ""
        let nameStr = clientName.uppercased()
        for pat in blockedPatterns {
            if idStr.hasPrefix(pat) || idStr.contains(pat) || nameStr.contains(pat) {
                return pat
            }
        }
        return nil
    }
}

// MARK: - Auto-Fetch Public Tracker List Parser

public enum TrackerListParser {
    /// Parses newline-separated public tracker lists (e.g., ngosang/trackerslist),
    /// ignoring comments (`#`), blanks, and invalid URLs.
    public static func parse(text: String) -> [URL] {
        var seen = Set<String>()
        var out: [URL] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            guard let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(),
                  ["http", "https", "udp", "wss"].contains(scheme) else { continue }
            if seen.insert(url.absoluteString).inserted {
                out.append(url)
            }
        }
        return out
    }
}

// MARK: - macOS Gatekeeper Quarantine Attribute

public enum QuarantineHelper {
    /// Applies `com.apple.quarantine` extended attribute so macOS Gatekeeper inspects
    /// downloaded executables/DMGs/archives like Safari/Chrome downloads do.
    @discardableResult
    public static func apply(to fileURL: URL, agentName: String = "SwiftTor") -> Bool {
        let timestamp = String(Int(Date().timeIntervalSince1970), radix: 16)
        let uuid = UUID().uuidString
        let value = "0081;\(timestamp);\(agentName);\(uuid)"
        let bytes = Array(value.utf8)
        let result = bytes.withUnsafeBytes { raw in
            setxattr(fileURL.path, "com.apple.quarantine", raw.baseAddress, bytes.count, 0, 0)
        }
        return result == 0
    }
}

// MARK: - Declarative Config Export / Import (JSON + YAML)

public enum ConfigSerializer {
    public static func exportJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    public static func importJSON<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    /// Exports a human-readable YAML representation suitable for git/homelab backup.
    public static func exportYAML<T: Encodable>(_ value: T) throws -> String {
        let data = try exportJSON(value)
        let obj = try JSONSerialization.jsonObject(with: data)
        var lines = ["# SwiftTor Declarative Configuration"]
        emitYAML(obj, indent: 0, into: &lines)
        return lines.joined(separator: "\n") + "\n"
    }

    private static func emitYAML(_ obj: Any, indent: Int, into lines: inout [String]) {
        let pad = String(repeating: " ", count: indent)
        if let dict = obj as? [String: Any] {
            for key in dict.keys.sorted() {
                let val = dict[key]!
                if let sub = val as? [String: Any], !sub.isEmpty {
                    lines.append("\(pad)\(key):")
                    emitYAML(sub, indent: indent + 2, into: &lines)
                } else if let arr = val as? [Any], !arr.isEmpty {
                    lines.append("\(pad)\(key):")
                    emitYAML(arr, indent: indent + 2, into: &lines)
                } else {
                    lines.append("\(pad)\(key): \(scalarYAML(val))")
                }
            }
        } else if let arr = obj as? [Any] {
            for item in arr {
                if let sub = item as? [String: Any] {
                    let keys = sub.keys.sorted()
                    if let first = keys.first {
                        lines.append("\(pad)- \(first): \(scalarYAML(sub[first]!))")
                        for k in keys.dropFirst() {
                            lines.append("\(pad)  \(k): \(scalarYAML(sub[k]!))")
                        }
                    } else {
                        lines.append("\(pad)- {}")
                    }
                } else {
                    lines.append("\(pad)- \(scalarYAML(item))")
                }
            }
        } else {
            lines.append("\(pad)\(scalarYAML(obj))")
        }
    }

    private static func scalarYAML(_ val: Any) -> String {
        if val is NSNull { return "null" }
        if let num = val as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() {
                return num.boolValue ? "true" : "false"
            }
            return "\(num)"
        }
        if let str = val as? String {
            let escaped = str.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }
        if let arr = val as? [Any], arr.isEmpty { return "[]" }
        if let dict = val as? [String: Any], dict.isEmpty { return "{}" }
        return "\"\(val)\""
    }
}
