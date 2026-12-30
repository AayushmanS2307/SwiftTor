import Foundation
import Network
import TorrentCore

/// Embedded localhost HTTP server supporting RFC 7233 `Range` requests so media players
/// (IINA, VLC, QuickTime, AVPlayer) can play/scrub downloading files sequentially.
public actor LocalStreamingServer {
    private var listener: NWListener?
    public private(set) var port: UInt16 = 0
    private var fileResolver: (@Sendable (InfoHash, Int) async -> URL?)?
    private let queue = DispatchQueue(label: "com.swifttor.streaming", qos: .userInitiated)

    public init() {}

    public func start(fileResolver: @escaping @Sendable (InfoHash, Int) async -> URL?) async throws -> UInt16 {
        stop()
        self.fileResolver = fileResolver
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        params.allowLocalEndpointReuse = true

        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] conn in
            conn.start(queue: DispatchQueue.global(qos: .userInitiated))
            Task { await self?.handleClient(conn) }
        }

        let bound = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            final class Once: @unchecked Sendable {
                let lock = NSLock(); var fired = false
                func run(_ b: () -> Void) { lock.lock(); defer { lock.unlock() }; if !fired { fired = true; b() } }
            }
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { cont.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let e): once.run { cont.resume(throwing: e) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        self.port = bound
        return bound
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        port = 0
    }

    public func streamURL(infoHash: InfoHash, fileIndex: Int) -> URL? {
        guard port > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/stream/\(infoHash.hexString)/\(fileIndex)")
    }

    public func subtitleURL(infoHash: InfoHash, fileIndex: Int) -> URL? {
        guard port > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/subtitle/\(infoHash.hexString)/\(fileIndex).vtt")
    }

    public func playlistURL(infoHash: InfoHash, fileCount: Int) -> URL? {
        guard port > 0, fileCount > 0 else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/playlist/\(infoHash.hexString).m3u?count=\(fileCount)")
    }

    /// Converts simple SubRip (`.srt`) timestamps (`00:01:02,345`) into valid WebVTT output.
    public static func convertSRTToVTT(_ srt: String) -> String {
        var normalized = srt.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if normalized.hasPrefix("\u{FEFF}") {
            normalized.removeFirst()
        }
        if normalized.hasPrefix("WEBVTT") { return normalized }
        let lines = normalized.components(separatedBy: "\n").map { line -> String in
            if line.contains("-->") {
                return line.replacingOccurrences(of: ",", with: ".")
            }
            return line
        }
        return "WEBVTT\n\n" + lines.joined(separator: "\n")
    }

    /// Decodes `.srt` subtitle data trying UTF-8 first, then Windows-1252 and ISO Latin-1.
    public static func decodeSubtitleText(_ data: Data) -> String? {
        String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1)
    }

    /// Generates an `#EXTM3U` playlist pointing VLC / IINA at each localhost stream URL.
    public static func buildM3UPlaylist(port: UInt16, infoHashHex: String, fileCount: Int) -> String {
        var out = "#EXTM3U\n"
        for idx in 0..<max(0, fileCount) {
            out += "#EXTINF:-1,Track \(idx + 1)\n"
            out += "http://127.0.0.1:\(port)/stream/\(infoHashHex)/\(idx)\n"
        }
        return out
    }

    private func handleClient(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let data, let requestText = String(data: data, encoding: .utf8) else {
                conn.cancel()
                return
            }
            Task { await self?.respond(to: requestText, on: conn) }
        }
    }

    private func respond(to requestText: String, on conn: NWConnection) async {
        let lines = requestText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { conn.cancel(); return }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else {
            sendSimple(conn, status: "405 Method Not Allowed", body: "")
            return
        }
        let rawTarget = String(parts[1])
        let targetParts = rawTarget.split(separator: "?", maxSplits: 1)
        let pathOnly = targetParts.first.map(String.init) ?? rawTarget
        let query = targetParts.count > 1 ? String(targetParts[1]) : ""
        let pathParts = pathOnly.split(separator: "/")

        // M3U playlist export for VLC / IINA
        if pathParts.count == 2, pathParts[0] == "playlist", pathParts[1].hasSuffix(".m3u") {
            let hex = String(pathParts[1].dropLast(4))
            guard InfoHash(string: hex) != nil else {
                sendSimple(conn, status: "400 Bad Request", body: "Invalid hash")
                return
            }
            var count = 1
            for pair in query.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2, kv[0] == "count", let n = Int(kv[1]), n > 0 {
                    count = min(n, 500)
                }
            }
            let body = Data(Self.buildM3UPlaylist(port: port, infoHashHex: hex, fileCount: count).utf8)
            sendTyped(conn, status: "200 OK", contentType: "audio/x-mpegurl; charset=utf-8", body: body)
            return
        }

        // Auto-served sibling `.vtt` / `.srt` subtitle sidecar
        if pathParts.count == 3, pathParts[0] == "subtitle", pathParts[2].hasSuffix(".vtt"),
           let hash = InfoHash(string: String(pathParts[1])),
           let fileIndex = Int(pathParts[2].dropLast(4)), fileIndex >= 0,
           let videoURL = await fileResolver?(hash, fileIndex) {
            let base = videoURL.deletingPathExtension()
            let vttURL = base.appendingPathExtension("vtt")
            let srtURL = base.appendingPathExtension("srt")
            if let vttData = try? Data(contentsOf: vttURL) {
                sendTyped(conn, status: "200 OK", contentType: "text/vtt; charset=utf-8", body: vttData)
                return
            }
            if let srtData = try? Data(contentsOf: srtURL),
               let srtText = Self.decodeSubtitleText(srtData) {
                let vttData = Data(Self.convertSRTToVTT(srtText).utf8)
                sendTyped(conn, status: "200 OK", contentType: "text/vtt; charset=utf-8", body: vttData)
                return
            }
            sendSimple(conn, status: "404 Not Found", body: "No sibling .vtt or .srt subtitle found")
            return
        }

        guard pathParts.count == 3,
              pathParts[0] == "stream",
              let hash = InfoHash(string: String(pathParts[1])),
              let fileIndex = Int(pathParts[2]), fileIndex >= 0,
              let url = await fileResolver?(hash, fileIndex),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              fileSize >= 0 else {
            sendSimple(conn, status: "404 Not Found", body: "File not available")
            return
        }

        // Parse optional Range: bytes=start-end (or suffix bytes=-N) header per RFC 7233
        var start: Int64 = 0
        var end: Int64 = max(0, fileSize - 1)
        var isPartial = false
        for line in lines where line.lowercased().hasPrefix("range:") {
            let val = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
            if val.lowercased().hasPrefix("bytes=") {
                guard fileSize > 0 else {
                    sendSimple(conn, status: "416 Range Not Satisfiable", body: "")
                    return
                }
                let bounds = val.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                let startText = bounds[0].trimmingCharacters(in: .whitespaces)
                let endText = bounds.count > 1 ? bounds[1].trimmingCharacters(in: .whitespaces) : ""
                if startText.isEmpty, let suffixLen = Int64(endText), suffixLen > 0 {
                    start = max(0, fileSize - suffixLen)
                    end = fileSize - 1
                    isPartial = true
                } else if let s = Int64(startText), s >= 0 {
                    guard s < fileSize else {
                        sendSimple(conn, status: "416 Range Not Satisfiable", body: "")
                        return
                    }
                    start = s
                    isPartial = true
                    if !endText.isEmpty, let e = Int64(endText) {
                        guard e >= start else {
                            sendSimple(conn, status: "416 Range Not Satisfiable", body: "")
                            return
                        }
                        end = min(e, fileSize - 1)
                    }
                }
            }
        }

        // Cap each HTTP Range response chunk to 4 MiB for responsive scrubbing.
        // Read bytes BEFORE writing Content-Length so short reads on growing/sparse files never hang players.
        let requestedEnd = min(end, start + 4 * 1024 * 1024 - 1)
        let requestedLength = fileSize == 0 ? 0 : (requestedEnd - start + 1)

        var payload = Data()
        if parts[0] == "GET", requestedLength > 0, let handle = try? FileHandle(forReadingFrom: url) {
            try? handle.seek(toOffset: UInt64(start))
            if let chunk = try? handle.read(upToCount: Int(requestedLength)) {
                payload = chunk
            }
            try? handle.close()
        }
        let actualLength: Int64 = parts[0] == "GET" ? Int64(payload.count) : requestedLength
        let actualEnd: Int64 = actualLength > 0 ? (start + actualLength - 1) : start

        var header = isPartial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        header += "Accept-Ranges: bytes\r\n"
        header += "Content-Type: application/octet-stream\r\n"
        header += "X-Content-Type-Options: nosniff\r\n"
        header += "Content-Length: \(actualLength)\r\n"
        if isPartial {
            header += "Content-Range: bytes \(start)-\(actualEnd)/\(fileSize)\r\n"
        }
        header += "Connection: close\r\n\r\n"

        var response = Data(header.utf8)
        response.append(payload)

        conn.send(content: response, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func sendSimple(_ conn: NWConnection, status: String, body: String) {
        sendTyped(conn, status: status, contentType: "text/plain; charset=utf-8", body: Data(body.utf8))
    }

    private func sendTyped(_ conn: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nX-Content-Type-Options: nosniff\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(body)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }
}
