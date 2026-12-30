import Cocoa
import Quartz
import TorrentCore

/// Quick Look Preview Extension controller for `.torrent` files in Finder.
/// To activate in Finder, add a Quick Look Preview App Extension target in Xcode
/// sharing your signing team and App Group entitlement.
final class TorrentQuickLookController: NSViewController, QLPreviewingController {
    private let textView = NSTextView()

    override func loadView() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 360))
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = true
        scroll.backgroundColor = .textBackgroundColor

        textView.frame = NSRect(origin: .zero, size: scroll.contentSize)
        textView.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: scroll.contentSize.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .labelColor
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        scroll.documentView = textView
        self.view = scroll
    }

    private static let maxTorrentBytes: Int64 = 16 * 1024 * 1024

    func preparePreviewOfFile(at url: URL) async throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard let fileType = attrs[.type] as? FileAttributeType, fileType == .typeRegular else {
            await MainActor.run {
                textView.string = "Cannot preview torrent: selected item is not a regular file."
            }
            return
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
        guard size >= 0 && size <= Self.maxTorrentBytes else {
            await MainActor.run {
                let shown = size >= 0 ? ByteCountFormatter.string(fromByteCount: size, countStyle: .file) : "unknown size"
                textView.string = "Cannot preview torrent: file exceeds 16 MiB limit (\(shown))."
            }
            return
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard Int64(data.count) <= Self.maxTorrentBytes else {
            await MainActor.run {
                textView.string = "Cannot preview torrent: file exceeds 16 MiB limit."
            }
            return
        }
        let meta = try TorrentMetadata.decode(from: data)
        var lines: [String] = [
            "Name:         \(meta.name)",
            "Info Hash:    \(meta.infoHash.hexString)",
            "Total Size:   \(ByteCountFormatter.string(fromByteCount: meta.totalLength, countStyle: .file))",
            "Pieces:       \(meta.pieceCount) × \(ByteCountFormatter.string(fromByteCount: Int64(meta.pieceLength), countStyle: .binary))",
            "Private:      \(meta.isPrivate ? "Yes (BEP 27)" : "No")",
            "Trackers:     \(meta.allTrackers.count)"
        ]
        for tracker in meta.allTrackers.prefix(10) {
            lines.append("  • \(tracker.absoluteString)")
        }
        if meta.allTrackers.count > 10 {
            lines.append("  … and \(meta.allTrackers.count - 10) more")
        }
        lines.append("")
        lines.append("Files (\(meta.files.count)):")
        for file in meta.files.prefix(100) {
            lines.append("  • \(file.relativePath) (\(ByteCountFormatter.string(fromByteCount: file.length, countStyle: .file)))")
        }
        if meta.files.count > 100 {
            lines.append("  … and \(meta.files.count - 100) more")
        }
        await MainActor.run {
            textView.string = lines.joined(separator: "\n")
        }
    }
}
