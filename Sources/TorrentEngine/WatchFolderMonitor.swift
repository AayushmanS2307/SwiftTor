import Foundation
import Darwin

/// Monitors a watch folder and emits newly discovered `.torrent` file URLs automatically.
public actor WatchFolderMonitor {
    private var source: DispatchSourceFileSystemObject?
    private var dirFD: Int32 = -1
    private var seenFiles: Set<String> = []
    private var folderURL: URL?
    private var onTorrentFound: (@Sendable (URL) -> Void)?

    public init() {}

    public func start(folder: URL, onTorrentFound: @escaping @Sendable (URL) -> Void) {
        stop()
        self.folderURL = folder
        self.onTorrentFound = onTorrentFound
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        self.dirFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .attrib],
            queue: DispatchQueue.global(qos: .utility)
        )
        src.setEventHandler { [weak self] in
            Task { await self?.scan() }
        }
        src.setCancelHandler {
            Darwin.close(fd)
        }
        self.source = src
        src.resume()
        scan()
    }

    public func stop() {
        source?.cancel()
        source = nil
        dirFD = -1
        folderURL = nil
        onTorrentFound = nil
        seenFiles.removeAll()
    }

    private func scan() {
        guard let folderURL, let onTorrentFound else { return }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return
        }
        var present = Set<String>()
        for url in items where url.pathExtension.lowercased() == "torrent" {
            let key = url.lastPathComponent
            present.insert(key)
            guard !seenFiles.contains(key) else { continue }
            seenFiles.insert(key)
            onTorrentFound(url)
        }
        seenFiles.formIntersection(present)
    }
}
