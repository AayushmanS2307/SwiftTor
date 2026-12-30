import Foundation

/// Optional iCloud Key-Value sync (`NSUbiquitousKeyValueStore`) for syncing settings,
/// RSS rules, and default trackers across multiple Macs. Gracefully no-ops / uses local
/// fallback when running without an iCloud entitlement container.
public enum CloudSyncManager {
    private static let settingsKey = "com.swifttor.synced.settings"

    public static var isICloudAvailable: Bool {
        FileManager.default.ubiquityIdentityToken != nil
    }

    @discardableResult
    public static func pushSettings(_ settings: EngineSettings) -> Bool {
        // Never sync API keys, Bearer tokens, TLS passphrases, or proxy passwords to iCloud KVS.
        let redacted = MacKeychain.redactedCopy(of: settings)
        guard isICloudAvailable, let data = try? JSONEncoder().encode(redacted) else {
            return false
        }
        let store = NSUbiquitousKeyValueStore.default
        store.set(data, forKey: settingsKey)
        return store.synchronize()
    }

    public static func pullSettings() -> EngineSettings? {
        guard isICloudAvailable else { return nil }
        let store = NSUbiquitousKeyValueStore.default
        store.synchronize()
        guard let data = store.data(forKey: settingsKey),
              var decoded = try? JSONDecoder().decode(EngineSettings.self, from: data) else {
            return nil
        }
        MacKeychain.hydrateSecrets(into: &decoded)
        return decoded
    }
}
