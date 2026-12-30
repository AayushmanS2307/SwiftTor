import Foundation
import UniformTypeIdentifiers
import AppKit

/// Share Extension forwarding `.torrent` files and `magnet:` URLs to SwiftTor.
final class TorrentShareViewController: NSViewController {
    private nonisolated static let maxSharedTorrentBytes: Int64 = 16 * 1024 * 1024
    private var didHandleShare = false

    override func loadView() {
        // Explicit view avoids AppKit trying to load a missing storyboard/nib.
        self.view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard !didHandleShare else { return }
        didHandleShare = true
        cleanupStaleTempFiles()
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let providers = item.attachments, !providers.isEmpty else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }

        let group = DispatchGroup()
        let torrentType = UTType("org.bittorrent.torrent") ?? .data

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { raw, _ in
                    let url: URL? = if let u = raw as? URL { u } else if let d = raw as? Data { URL(dataRepresentation: d, relativeTo: nil) } else { nil }
                    guard let url, Self.isSupportedIncomingURL(url) else {
                        group.leave()
                        return
                    }
                    Self.forwardOnMain(url: url, group: group)
                }
            } else if provider.hasItemConformingToTypeIdentifier(torrentType.identifier) {
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: torrentType.identifier) { tempURL, _ in
                    guard let tempURL,
                          let copyURL = Self.copySharedTorrentToTemp(from: tempURL) else {
                        group.leave()
                        return
                    }
                    Self.forwardOnMain(url: copyURL, group: group)
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { raw, _ in
                    let url: URL? = if let u = raw as? URL { u } else if let d = raw as? Data { URL(dataRepresentation: d, relativeTo: nil) } else { nil }
                    guard let url, Self.isSupportedIncomingURL(url) else {
                        group.leave()
                        return
                    }
                    Self.forwardOnMain(url: url, group: group)
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.enter()
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { raw, _ in
                    let text: String? = if let s = raw as? String { s } else if let d = raw as? Data { String(data: d, encoding: .utf8) } else { nil }
                    guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
                          trimmed.lowercased().hasPrefix("magnet:"),
                          let url = URL(string: trimmed) else {
                        group.leave()
                        return
                    }
                    Self.forwardOnMain(url: url, group: group)
                }
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
    }

    private nonisolated static func isSupportedIncomingURL(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "magnet" { return true }
        return url.isFileURL && url.pathExtension.lowercased() == "torrent"
    }

    private nonisolated static func copySharedTorrentToTemp(from tempURL: URL) -> URL? {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: tempURL.path),
              let fileType = attrs[.type] as? FileAttributeType, fileType == .typeRegular,
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              size >= 0 && size <= maxSharedTorrentBytes else {
            return nil
        }
        let rawName = URL(fileURLWithPath: tempURL.lastPathComponent).lastPathComponent
        let baseName = rawName.isEmpty ? "shared.torrent" : rawName
        let safeName = baseName.lowercased().hasSuffix(".torrent") ? baseName : "\(baseName).torrent"
        let copyURL = fm.temporaryDirectory
            .appendingPathComponent("SwiftTor-Share-\(UUID().uuidString)-\(safeName)")
        guard (try? fm.copyItem(at: tempURL, to: copyURL)) != nil else { return nil }
        return copyURL
    }

    /// Remove shared `.torrent` temp copies older than 1 hour so `temporaryDirectory` doesn't grow unbounded.
    private func cleanupStaleTempFiles() {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
        let cutoff = Date().addingTimeInterval(-3600)
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else { return }
        for url in items where url.lastPathComponent.hasPrefix("SwiftTor-Share-") {
            if let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               mtime < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    private nonisolated static func forwardOnMain(url: URL, group: DispatchGroup) {
        DispatchQueue.main.async {
            forwardToHostApp(url: url) {
                group.leave()
            }
        }
    }

    private nonisolated static func forwardToHostApp(url: URL, completion: @escaping @Sendable () -> Void) {
        // Prefer the enclosing host SwiftTor.app bundle (`PlugIns/*.appex` -> 3 levels up).
        let appURL = Bundle.main.bundleURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        if appURL.pathExtension == "app" {
            let config = NSWorkspace.OpenConfiguration()
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config) { _, _ in
                completion()
            }
        } else {
            NSWorkspace.shared.open(url)
            completion()
        }
    }
}
