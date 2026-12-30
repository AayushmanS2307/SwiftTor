import Foundation
import CoreSpotlight
import UniformTypeIdentifiers
import LocalAuthentication

// MARK: - CoreSpotlight Indexing (`⌘Space` search for torrents & files)

public enum SpotlightIndexer {
    private static let domain = "com.swifttor.torrents"

    public static func indexTorrents(_ snapshots: [TorrentSnapshot]) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let items: [CSSearchableItem] = snapshots.map { snap in
            let attrs = CSSearchableItemAttributeSet(contentType: .item)
            attrs.title = snap.name
            attrs.contentDescription = "\(snap.category) • \(snap.state.displayName) • \(ByteCountFormatter.string(fromByteCount: snap.totalLength, countStyle: .file))"
            attrs.keywords = [snap.category, snap.id.hexString] + snap.override.tags
            attrs.path = snap.rootItemURL.path
            return CSSearchableItem(uniqueIdentifier: snap.id.hexString, domainIdentifier: domain, attributeSet: attrs)
        }
        CSSearchableIndex.default().indexSearchableItems(items, completionHandler: nil)
    }

    public static func removeTorrent(infoHashHex: String) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [infoHashHex], completionHandler: nil)
    }
}

// MARK: - Touch ID / Device Authentication Lock (`LocalAuthentication`)

public enum DeviceAuthLock {
    public static func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return true // Fallback cleanly on systems without biometrics/password prompt support
        }
        return await withCheckedContinuation { cont in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, _ in
                cont.resume(returning: success)
            }
        }
    }
}
