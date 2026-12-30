import Foundation
import Darwin
import TorrentCore

// MARK: - Metalink v3 / v4 Parser

public struct MetalinkFile: Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let size: Int64?
    public let mirrors: [URL]
}

public final class MetalinkParser: NSObject, XMLParserDelegate, @unchecked Sendable {
    private var files: [MetalinkFile] = []
    private var currentName = ""
    private var currentSize: Int64?
    private var currentMirrors: [URL] = []
    private var currentElement = ""
    private var textBuffer = ""

    public func parse(data: Data) -> [MetalinkFile] {
        files.removeAll()
        currentName = ""
        currentSize = nil
        currentMirrors = []
        currentElement = ""
        textBuffer = ""
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = self
        parser.parse()
        return files
    }

    public func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName.lowercased()
        textBuffer = ""
        if currentElement == "file" {
            currentName = attributeDict["name"] ?? ""
            currentSize = nil
            currentMirrors = []
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer.append(string)
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let lower = elementName.lowercased()
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if lower == "size", let sz = Int64(trimmed) {
            currentSize = sz
        } else if lower == "url", let url = URL(string: trimmed),
                  let scheme = url.scheme?.lowercased(), ["http", "https", "ftp"].contains(scheme) {
            currentMirrors.append(url)
        } else if lower == "file", !currentName.isEmpty, !currentMirrors.isEmpty {
            files.append(MetalinkFile(name: currentName, size: currentSize, mirrors: currentMirrors))
        }
    }
}

// MARK: - Segmented Multi-Protocol Direct Download Task

public struct DirectDownloadItem: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let url: URL
    public let fileName: String
    public let destinationURL: URL
    public var totalBytes: Int64
    public var downloadedBytes: Int64
    public var status: String
    public var isComplete: Bool

    public var progress: Double {
        guard totalBytes > 0 else { return isComplete ? 1.0 : 0.0 }
        return min(1.0, Double(downloadedBytes) / Double(totalBytes))
    }
}

/// Multi-segment HTTP/HTTPS downloader supporting parallel `Range: bytes=...` pulls
/// and Metalink mirrors (aria2 / Motrix / FDM-inspired).
public actor DirectDownloadManager {
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var items: [UUID: DirectDownloadItem] = [:]
    private let segmentsPerDownload = 4

    public init() {}

    public func snapshot() -> [DirectDownloadItem] {
        items.values.sorted { $0.fileName < $1.fileName }
    }

    @discardableResult
    public func enqueue(
        url: URL,
        destinationDirectory: URL,
        suggestedName: String? = nil,
        onUpdate: @escaping @Sendable ([DirectDownloadItem]) -> Void
    ) -> UUID {
        let id = UUID()
        let rawName = suggestedName ?? (url.lastPathComponent.isEmpty ? "download" : url.lastPathComponent)
        let fileName = (try? PathSanitizer.sanitizeSingleName(rawName)) ?? "download"
        let targetURL = destinationDirectory.appendingPathComponent(fileName)
        items[id] = DirectDownloadItem(
            id: id,
            url: url,
            fileName: fileName,
            destinationURL: targetURL,
            totalBytes: 0,
            downloadedBytes: 0,
            status: "Starting…",
            isComplete: false
        )
        onUpdate(snapshot())

        let task = Task<Void, Never> { [weak self] in
            await self?.runDownload(id: id, url: url, targetURL: targetURL, onUpdate: onUpdate)
        }
        tasks[id] = task
        return id
    }

    public func cancel(id: UUID) {
        tasks[id]?.cancel()
        tasks.removeValue(forKey: id)
        items[id]?.status = "Cancelled"
    }

    private func runDownload(
        id: UUID,
        url: URL,
        targetURL: URL,
        onUpdate: @escaping @Sendable ([DirectDownloadItem]) -> Void
    ) async {
        do {
            guard let scheme = url.scheme?.lowercased(), ["http", "https", "ftp"].contains(scheme) else {
                throw URLError(.unsupportedURL)
            }
            try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            // Probe Content-Length & Range support
            var headReq = URLRequest(url: url)
            headReq.httpMethod = "HEAD"
            let (_, headResp) = try await URLSession.shared.data(for: headReq)
            try Task.checkCancellation()
            let httpHead = headResp as? HTTPURLResponse
            let length = httpHead?.expectedContentLength ?? -1
            let acceptsRanges = (httpHead?.value(forHTTPHeaderField: "Accept-Ranges") ?? "").lowercased().contains("bytes")

            if length > 262_144 && acceptsRanges {
                items[id]?.totalBytes = length
                items[id]?.status = "Downloading (\(segmentsPerDownload) segments)"
                onUpdate(snapshot())

                let fd = Darwin.open(targetURL.path, O_RDWR | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
                guard fd >= 0 else { throw URLError(.cannotCreateFile) }
                _ = Darwin.ftruncate(fd, length)
                Darwin.close(fd)

                let segCount = segmentsPerDownload
                let chunkSize = length / Int64(segCount)
                try await withThrowingTaskGroup(of: Int64.self) { group in
                    for s in 0..<segCount {
                        let start = Int64(s) * chunkSize
                        let end = (s == segCount - 1) ? (length - 1) : (start + chunkSize - 1)
                        let expectedBytes = Int(end - start + 1)
                        group.addTask {
                            var req = URLRequest(url: url)
                            req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
                            let (data, resp) = try await URLSession.shared.data(for: req)
                            try Task.checkCancellation()
                            guard let r = resp as? HTTPURLResponse, r.statusCode == 206, data.count == expectedBytes else {
                                throw URLError(.badServerResponse)
                            }
                            let handle = Darwin.open(targetURL.path, O_RDWR)
                            guard handle >= 0 else { throw URLError(.cannotWriteToFile) }
                            defer { Darwin.close(handle) }
                            var writeError: Error?
                            data.withUnsafeBytes { raw in
                                guard let base = raw.baseAddress else { return }
                                var written = 0
                                while written < data.count {
                                    let n = Darwin.pwrite(handle, base.advanced(by: written), data.count - written, start + Int64(written))
                                    if n <= 0 {
                                        writeError = URLError(.cannotWriteToFile)
                                        break
                                    }
                                    written += n
                                }
                            }
                            if let writeError { throw writeError }
                            return Int64(data.count)
                        }
                    }
                    var total: Int64 = 0
                    for try await bytes in group {
                        total += bytes
                        items[id]?.downloadedBytes = total
                        onUpdate(snapshot())
                    }
                }
            } else {
                items[id]?.status = "Downloading…"
                onUpdate(snapshot())
                let (tempURL, resp) = try await URLSession.shared.download(from: url)
                let expected = resp.expectedContentLength > 0 ? resp.expectedContentLength : 0
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    try FileManager.default.removeItem(at: targetURL)
                }
                try FileManager.default.moveItem(at: tempURL, to: targetURL)
                let finalSize = (try? FileManager.default.attributesOfItem(atPath: targetURL.path)[.size] as? NSNumber)?.int64Value ?? expected
                items[id]?.totalBytes = max(finalSize, expected)
                items[id]?.downloadedBytes = finalSize
            }

            items[id]?.status = "Completed"
            items[id]?.isComplete = true
            onUpdate(snapshot())
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: targetURL)
            items[id]?.status = "Cancelled"
            onUpdate(snapshot())
        } catch {
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: targetURL)
                items[id]?.status = "Cancelled"
            } else {
                items[id]?.status = "Error: \(error.localizedDescription)"
            }
            onUpdate(snapshot())
        }
        tasks.removeValue(forKey: id)
    }
}
