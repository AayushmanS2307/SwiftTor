import Foundation
import Security

/// Secure macOS Keychain storage for SwiftTor secrets so API keys, tokens,
/// and proxy passwords never sit in plaintext inside `settings.json`.
public enum MacKeychain {
    private static let service = "com.swifttor.app.secrets"

    public static let restAPITokenKey = "restAPIToken"
    public static let restTLSPassphraseKey = "restTLSPassphrase"
    public static let prowlarrAPIKeyKey = "prowlarrAPIKey"
    public static let debridAPIKeyKey = "debridAPIKey"
    public static let socks5PasswordKey = "socks5Password"
    public static let remoteDaemonTokenKey = "remoteDaemonToken"

    @discardableResult
    public static func set(_ value: String, for account: String) -> Bool {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if value.isEmpty {
            let status = SecItemDelete(baseQuery as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let encoded = Data(value.utf8)
        let updateAttrs: [String: Any] = [
            kSecValueData as String: encoded,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        // Prefer in-place update so a failed write never deletes the previously stored secret.
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        guard updateStatus == errSecItemNotFound else {
            return false
        }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = encoded
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    public static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }

    public static func saveSecrets(from settings: EngineSettings) {
        saveSecrets(from: settings, previous: nil)
    }

    /// Writes only secret fields that differ from `previous` (avoids Keychain IPC on unrelated setting edits).
    public static func saveSecrets(from settings: EngineSettings, previous: EngineSettings?) {
        if previous == nil || settings.restAPIToken != previous?.restAPIToken {
            set(settings.restAPIToken, for: restAPITokenKey)
        }
        if previous == nil || settings.restTLSPassphrase != previous?.restTLSPassphrase {
            set(settings.restTLSPassphrase, for: restTLSPassphraseKey)
        }
        if previous == nil || settings.prowlarrAPIKey != previous?.prowlarrAPIKey {
            set(settings.prowlarrAPIKey, for: prowlarrAPIKeyKey)
        }
        if previous == nil || settings.debridAPIKey != previous?.debridAPIKey {
            set(settings.debridAPIKey, for: debridAPIKeyKey)
        }
        let nextSock = settings.socks5Password ?? ""
        let prevSock = previous?.socks5Password ?? ""
        if previous == nil || nextSock != prevSock {
            set(nextSock, for: socks5PasswordKey)
        }
        if previous == nil || settings.remoteDaemonToken != previous?.remoteDaemonToken {
            set(settings.remoteDaemonToken, for: remoteDaemonTokenKey)
        }
    }

    public static func hydrateSecrets(into settings: inout EngineSettings) {
        if let v = get(restAPITokenKey), !v.isEmpty { settings.restAPIToken = v }
        if let v = get(restTLSPassphraseKey), !v.isEmpty { settings.restTLSPassphrase = v }
        if let v = get(prowlarrAPIKeyKey), !v.isEmpty { settings.prowlarrAPIKey = v }
        if let v = get(debridAPIKeyKey), !v.isEmpty { settings.debridAPIKey = v }
        if let v = get(socks5PasswordKey), !v.isEmpty { settings.socks5Password = v }
        if let v = get(remoteDaemonTokenKey), !v.isEmpty { settings.remoteDaemonToken = v }
    }

    public static func redactedCopy(of settings: EngineSettings) -> EngineSettings {
        var copy = settings
        copy.restAPIToken = ""
        copy.restTLSPassphrase = ""
        copy.prowlarrAPIKey = ""
        copy.debridAPIKey = ""
        copy.socks5Password = nil
        copy.remoteDaemonToken = ""
        return copy
    }
}
