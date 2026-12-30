import Foundation
import Network
import Security
import TorrentCore

public enum RESTServerError: LocalizedError, Sendable {
    case tlsConfigurationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .tlsConfigurationFailed(let reason):
            "TLS configuration failed: \(reason)"
        }
    }
}

public enum RESTLimitPatch: Sendable, Equatable {
    case unchanged
    case unlimited
    case bytes(Int64)
}

public enum RESTAction: Sendable {
    case pauseAll
    case resumeAll
    case toggleTurtle
    case addMagnet(String)
    case addTorrentData(data: Data, filename: String?, category: String?, startPaused: Bool)
    case pause(hashHex: String)
    case resume(hashHex: String)
    case recheck(hashHex: String)
    case remove(hashHex: String, deleteFiles: Bool)
    case setFilePriority(hashHex: String, fileIndex: Int, priority: FilePriority)
    case updateOverride(
        hashHex: String,
        category: String?,
        tags: [String]?,
        downloadLimit: RESTLimitPatch,
        uploadLimit: RESTLimitPatch
    )
    case updateGlobalLimits(downloadLimitBytesPerSec: Int64?, uploadLimitBytesPerSec: Int64?)
    case updateGlass(LiquidGlassConfig)
}

/// Optional authenticated localhost REST API + built-in responsive glass Web UI + SSE stream
/// for monitoring speeds, toggling Turtle Mode, managing torrents, syncing Liquid Glass,
/// and integrating with qBittorrent v2 / Transmission RPC clients.
public actor LocalRESTServer {
    private static let maxRequestBodyBytes = 20 * 1024 * 1024
    private static let maxHeaderBytes = 64 * 1024

    private var listener: NWListener?
    private var bonjourService: NetService?
    private var authToken: String = ""
    public private(set) var boundPort: UInt16 = 0
    public private(set) var isLANEnabled: Bool = false
    public private(set) var isTLSEnabled: Bool = false
    public private(set) var lastStartError: String? = nil

    private var statusProvider: (@Sendable () async -> [TorrentSnapshot])?
    private var settingsProvider: (@Sendable () async -> EngineSettings)?
    private var actionHandler: (@Sendable (String, String?) async -> Bool)?
    private var extendedActionHandler: (@Sendable (RESTAction) async -> Bool)?
    private var sseBroadcastTask: Task<Void, Never>?
    private var sseConnections: [UUID: NWConnection] = [:]
    private var serverGeneration: UInt64 = 0
    private let queue = DispatchQueue(label: "com.swifttor.restapi", qos: .utility)
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init() {}

    public func setExtendedHandlers(
        settingsProvider: (@Sendable () async -> EngineSettings)? = nil,
        extendedActionHandler: (@Sendable (RESTAction) async -> Bool)? = nil
    ) {
        self.settingsProvider = settingsProvider
        self.extendedActionHandler = extendedActionHandler
    }

    public func start(
        port: UInt16,
        token: String,
        allowLAN: Bool = false,
        useTLS: Bool = false,
        tlsCertPath: String = "",
        tlsPassphrase: String = "",
        statusProvider: @escaping @Sendable () async -> [TorrentSnapshot],
        settingsProvider: (@Sendable () async -> EngineSettings)? = nil,
        actionHandler: @escaping @Sendable (String, String?) async -> Bool,
        extendedActionHandler: (@Sendable (RESTAction) async -> Bool)? = nil
    ) async throws -> UInt16 {
        stop()
        self.authToken = token
        self.statusProvider = statusProvider
        self.settingsProvider = settingsProvider
        self.actionHandler = actionHandler
        self.extendedActionHandler = extendedActionHandler
        self.lastStartError = nil

        // Refuse LAN exposure unless a Bearer token is configured for safety.
        let effectiveLAN = allowLAN && !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.isLANEnabled = effectiveLAN

        let params: NWParameters
        if useTLS {
            let identity: sec_identity_t
            do {
                identity = try Self.loadPKCS12Identity(path: tlsCertPath, passphrase: tlsPassphrase)
            } catch {
                self.lastStartError = error.localizedDescription
                self.isTLSEnabled = false
                self.isLANEnabled = false
                throw error
            }
            let tlsOptions = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, identity)
            sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
            params = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
            self.isTLSEnabled = true
        } else {
            params = NWParameters.tcp
            self.isTLSEnabled = false
        }

        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: effectiveLAN ? "0.0.0.0" : "127.0.0.1",
            port: NWEndpoint.Port(rawValue: port) ?? .any
        )
        params.allowLocalEndpointReuse = true

        let listener: NWListener
        do {
            listener = try NWListener(using: params)
        } catch {
            self.lastStartError = error.localizedDescription
            self.isTLSEnabled = false
            self.isLANEnabled = false
            throw error
        }
        self.listener = listener

        listener.newConnectionHandler = { [weak self, queue] conn in
            conn.start(queue: queue)
            Task { await self?.acceptConnection(conn) }
        }

        let actualPort: UInt16
        do {
            actualPort = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
                final class Once: @unchecked Sendable {
                    let lock = NSLock(); var done = false
                    func run(_ b: () -> Void) { lock.lock(); defer { lock.unlock() }; if !done { done = true; b() } }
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
        } catch {
            self.listener?.cancel()
            self.listener = nil
            self.lastStartError = error.localizedDescription
            self.isTLSEnabled = false
            self.isLANEnabled = false
            throw error
        }

        self.boundPort = actualPort
        self.serverGeneration &+= 1
        if effectiveLAN && actualPort > 0 {
            let service = NetService(
                domain: "local.",
                type: "_swifttor._tcp.",
                name: Host.current().localizedName ?? "SwiftTor",
                port: Int32(actualPort)
            )
            service.publish()
            self.bonjourService = service
        }
        return actualPort
    }

    public func stop() {
        serverGeneration &+= 1
        sseBroadcastTask?.cancel()
        sseBroadcastTask = nil
        for conn in sseConnections.values { conn.cancel() }
        sseConnections.removeAll()
        bonjourService?.stop()
        bonjourService = nil
        listener?.cancel()
        listener = nil
        boundPort = 0
        isLANEnabled = false
        isTLSEnabled = false
    }

    // MARK: - Binary-Safe HTTP Request Reader

    private struct ParsedHTTPRequest: Sendable {
        let method: String
        let path: String
        let query: String
        let headers: [String: String]
        let body: Data
    }

    private func acceptConnection(_ conn: NWConnection) {
        readHTTPRequest(from: conn) { [weak self] result in
            Task {
                guard let self else {
                    conn.cancel()
                    return
                }
                switch result {
                case .success(let req):
                    await self.handleRequest(req, on: conn)
                case .failure(let err):
                    if err == .payloadTooLarge {
                        await self.sendJSON(conn, status: "413 Payload Too Large", body: ["error": "Request body exceeds 20 MB limit"])
                    } else if err == .badRequest {
                        await self.sendJSON(conn, status: "400 Bad Request", body: ["error": "Malformed HTTP request"])
                    } else {
                        conn.cancel()
                    }
                }
            }
        }
    }

    private enum HTTPReadError: Error {
        case badRequest
        case payloadTooLarge
        case closed
    }

    private func readHTTPRequest(
        from conn: NWConnection,
        completion: @escaping @Sendable (Result<ParsedHTTPRequest, HTTPReadError>) -> Void
    ) {
        final class BufferBox: @unchecked Sendable {
            var data = Data()
            var headerEndIndex: Int?
            var expectedBodyLength: Int?
            var isChunked = false
            var sentContinue = false
            var method = ""
            var path = ""
            var query = ""
            var headers: [String: String] = [:]
            var finished = false
        }
        let box = BufferBox()
        let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])

        @Sendable func finish(_ res: Result<ParsedHTTPRequest, HTTPReadError>) {
            guard !box.finished else { return }
            box.finished = true
            completion(res)
        }

        @Sendable func readNext() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { chunk, _, isComplete, error in
                if let chunk, !chunk.isEmpty {
                    box.data.append(chunk)
                }

                if box.headerEndIndex == nil {
                    if let range = box.data.range(of: delimiter) {
                        guard let headerStr = String(bytes: box.data[..<range.lowerBound], encoding: .utf8) else {
                            finish(.failure(.badRequest))
                            return
                        }
                        let lines = headerStr.components(separatedBy: "\r\n")
                        guard let reqLine = lines.first else {
                            finish(.failure(.badRequest))
                            return
                        }
                        let parts = reqLine.split(separator: " ")
                        guard parts.count >= 2 else {
                            finish(.failure(.badRequest))
                            return
                        }
                        box.method = String(parts[0])
                        let fullPath = String(parts[1])
                        if let qIdx = fullPath.firstIndex(of: "?") {
                            box.path = String(fullPath[..<qIdx])
                            box.query = String(fullPath[fullPath.index(after: qIdx)...])
                        } else {
                            box.path = fullPath
                            box.query = ""
                        }
                        for line in lines.dropFirst() {
                            if let colon = line.firstIndex(of: ":") {
                                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                                box.headers[k] = v
                            }
                        }
                        box.headerEndIndex = range.upperBound

                        if let te = box.headers["transfer-encoding"]?.lowercased(), te.contains("chunked") {
                            box.isChunked = true
                        } else if let clRaw = box.headers["content-length"] {
                            guard let cl = Int(clRaw), cl >= 0 else {
                                finish(.failure(.badRequest))
                                return
                            }
                            if cl > Self.maxRequestBodyBytes {
                                finish(.failure(.payloadTooLarge))
                                return
                            }
                            box.expectedBodyLength = cl
                        } else {
                            box.expectedBodyLength = 0
                        }

                        if !box.sentContinue, box.headers["expect"]?.lowercased() == "100-continue" {
                            box.sentContinue = true
                            conn.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent)
                        }
                    } else if box.data.count > Self.maxHeaderBytes {
                        finish(.failure(.badRequest))
                        return
                    }
                }

                if let headerEnd = box.headerEndIndex {
                    let bodyBytes = box.data.count - headerEnd
                    if bodyBytes > Self.maxRequestBodyBytes {
                        finish(.failure(.payloadTooLarge))
                        return
                    }
                    if box.isChunked {
                        if let decoded = Self.decodeChunkedBody(box.data[headerEnd...]) {
                            finish(.success(ParsedHTTPRequest(
                                method: box.method,
                                path: box.path,
                                query: box.query,
                                headers: box.headers,
                                body: decoded
                            )))
                            return
                        }
                    } else if let expected = box.expectedBodyLength, bodyBytes >= expected {
                        let body = Data(box.data[headerEnd..<(headerEnd + expected)])
                        finish(.success(ParsedHTTPRequest(
                            method: box.method,
                            path: box.path,
                            query: box.query,
                            headers: box.headers,
                            body: body
                        )))
                        return
                    }
                }

                if error != nil || isComplete {
                    if let headerEnd = box.headerEndIndex {
                        let rawBody = box.data[headerEnd...]
                        if box.isChunked {
                            guard let decoded = Self.decodeChunkedBody(rawBody) else {
                                finish(.failure(.badRequest))
                                return
                            }
                            finish(.success(ParsedHTTPRequest(
                                method: box.method,
                                path: box.path,
                                query: box.query,
                                headers: box.headers,
                                body: decoded
                            )))
                        } else if let expected = box.expectedBodyLength, rawBody.count >= expected {
                            let body = Data(rawBody.prefix(expected))
                            finish(.success(ParsedHTTPRequest(
                                method: box.method,
                                path: box.path,
                                query: box.query,
                                headers: box.headers,
                                body: body
                            )))
                        } else {
                            finish(.failure(.closed))
                        }
                    } else {
                        finish(.failure(.closed))
                    }
                    return
                }
                readNext()
            }
        }

        readNext()
    }

    // MARK: - Router

    private func handleRequest(_ req: ParsedHTTPRequest, on conn: NWConnection) async {
        let method = req.method
        let pathOnly = req.path
        let contentType = req.headers["content-type"] ?? ""

        // DNS-rebinding defense for unauthenticated localhost mode.
        if authToken.isEmpty && !Self.isAllowedLoopbackHost(req.headers["host"]) {
            sendJSON(conn, status: "403 Forbidden", body: ["error": "Forbidden Host header"])
            return
        }

        // Built-in responsive glass Web UI shell (API requests still enforce Bearer token!)
        if method == "GET" && (pathOnly == "/" || pathOnly == "/index.html") {
            sendHTML(conn, html: Self.webUIHTML)
            return
        }

        // Enforce Bearer token in constant time on all /api/* and /transmission/rpc routes when configured.
        if !authToken.isEmpty {
            let authHeader = req.headers["authorization"] ?? ""
            guard Self.isAuthorizedBearerHeader(authHeader, expectedToken: authToken) else {
                sendJSON(conn, status: "401 Unauthorized", body: ["error": "Unauthorized"])
                return
            }
        }

        // MARK: SwiftTor Native REST API v1
        if method == "GET" && pathOnly == "/api/v1/torrents" {
            let data = await buildStatusPayloadData()
            sendRawJSON(conn, status: "200 OK", data: data)
        } else if method == "GET" && pathOnly == "/api/v1/events" {
            startSSEStream(on: conn)
        } else if method == "GET" && pathOnly == "/api/v1/glass" {
            let settings = await (settingsProvider?() ?? EngineSettings())
            let data = (try? encoder.encode(settings.liquidGlass)) ?? Data("{}".utf8)
            sendRawJSON(conn, status: "200 OK", data: data)
        } else if method == "POST" && pathOnly == "/api/v1/glass" {
            guard let cfg = try? decoder.decode(LiquidGlassConfig.self, from: req.body) else {
                sendJSON(conn, status: "400 Bad Request", body: ["ok": false, "error": "Invalid LiquidGlassConfig JSON"])
                return
            }
            let ok = await dispatch(.updateGlass(cfg))
            if ok {
                let data = (try? encoder.encode(cfg)) ?? Data("{}".utf8)
                sendRawJSON(conn, status: "200 OK", data: data)
            } else {
                sendJSON(conn, status: "501 Not Implemented", body: ["ok": false, "error": "Glass sync handler unavailable"])
            }
        } else if method == "POST" && pathOnly == "/api/v1/limits" {
            guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                sendJSON(conn, status: "400 Bad Request", body: ["ok": false, "error": "Invalid JSON body"])
                return
            }
            let dl = Self.parseNonNegativeInt64(obj["downloadLimitBytesPerSec"])
            let ul = Self.parseNonNegativeInt64(obj["uploadLimitBytesPerSec"])
            let ok = await dispatch(.updateGlobalLimits(downloadLimitBytesPerSec: dl, uploadLimitBytesPerSec: ul))
            let settings = await (settingsProvider?() ?? EngineSettings())
            sendJSON(conn, status: ok ? "200 OK" : "500 Internal Server Error", body: [
                "ok": ok,
                "downloadLimitBytesPerSec": dl ?? settings.globalDownloadLimitBytesPerSec,
                "uploadLimitBytesPerSec": ul ?? settings.globalUploadLimitBytesPerSec
            ])
        } else if method == "POST" && pathOnly == "/api/v1/torrents/upload" {
            guard let upload = Self.parseUploadPayload(contentType: contentType, body: req.body) else {
                sendJSON(conn, status: "400 Bad Request", body: ["ok": false, "error": "Expected JSON {\"data\":\"<base64>\"} or raw .torrent bytes"])
                return
            }
            let ok = await dispatch(.addTorrentData(
                data: upload.data,
                filename: upload.filename,
                category: upload.category,
                startPaused: upload.startPaused
            ))
            sendJSON(conn, status: ok ? "200 OK" : "400 Bad Request", body: ["ok": ok])
        } else if method == "GET" && pathOnly.hasPrefix("/api/v1/torrents/") {
            let comps = pathOnly.split(separator: "/").map(String.init)
            guard comps.count == 4 else {
                sendJSON(conn, status: "400 Bad Request", body: ["error": "Invalid torrent path"])
                return
            }
            let hashHex = comps[3].lowercased()
            let snaps = await (statusProvider?() ?? [])
            guard let snap = snaps.first(where: { $0.id.hexString.lowercased() == hashHex }) else {
                sendJSON(conn, status: "404 Not Found", body: ["error": "Torrent not found"])
                return
            }
            let detail = Self.buildTorrentDetailDict(snap)
            let data = (try? JSONSerialization.data(withJSONObject: detail)) ?? Data("{}".utf8)
            sendRawJSON(conn, status: "200 OK", data: data)
        } else if method == "POST" && pathOnly.hasPrefix("/api/v1/torrents/") {
            let comps = pathOnly.split(separator: "/").map(String.init)
            // Expected: ["api", "v1", "torrents", "<hex>", "<action>"]
            guard comps.count == 5 else {
                sendJSON(conn, status: "400 Bad Request", body: ["error": "Invalid torrent action path"])
                return
            }
            let hashHex = comps[3]
            let verb = comps[4]
            switch verb {
            case "pause":
                let ok = await dispatch(.pause(hashHex: hashHex))
                sendJSON(conn, status: ok ? "200 OK" : "404 Not Found", body: ["ok": ok])
            case "resume":
                let ok = await dispatch(.resume(hashHex: hashHex))
                sendJSON(conn, status: ok ? "200 OK" : "404 Not Found", body: ["ok": ok])
            case "recheck":
                let ok = await dispatch(.recheck(hashHex: hashHex))
                sendJSON(conn, status: ok ? "200 OK" : "404 Not Found", body: ["ok": ok])
            case "remove":
                var deleteFiles = false
                if !req.body.isEmpty,
                   let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                   let df = obj["deleteFiles"] as? Bool {
                    deleteFiles = df
                }
                let ok = await dispatch(.remove(hashHex: hashHex, deleteFiles: deleteFiles))
                sendJSON(conn, status: ok ? "200 OK" : "404 Not Found", body: ["ok": ok])
            case "file-priority":
                guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any],
                      let fileIndex = Self.parseInt(obj["fileIndex"]),
                      let priority = Self.parseFilePriority(obj["priority"]) else {
                    sendJSON(conn, status: "400 Bad Request", body: ["ok": false, "error": "Expected {\"fileIndex\": Int, \"priority\": \"skip|low|normal|high\"}"])
                    return
                }
                let ok = await dispatch(.setFilePriority(hashHex: hashHex, fileIndex: fileIndex, priority: priority))
                sendJSON(conn, status: ok ? "200 OK" : "404 Not Found", body: ["ok": ok])
            case "override":
                guard let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                    sendJSON(conn, status: "400 Bad Request", body: ["ok": false, "error": "Invalid JSON body"])
                    return
                }
                let category = (obj["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let tags = obj["tags"] as? [String]
                let dlPatch = Self.parseLimitPatch(in: obj, key: "downloadLimitBytesPerSec")
                let ulPatch = Self.parseLimitPatch(in: obj, key: "uploadLimitBytesPerSec")
                let ok = await dispatch(.updateOverride(
                    hashHex: hashHex,
                    category: (category?.isEmpty == false) ? category : nil,
                    tags: tags,
                    downloadLimit: dlPatch,
                    uploadLimit: ulPatch
                ))
                sendJSON(conn, status: ok ? "200 OK" : "404 Not Found", body: ["ok": ok])
            default:
                sendJSON(conn, status: "400 Bad Request", body: ["error": "Invalid torrent action path"])
            }
        } else if method == "POST" && pathOnly == "/api/v1/pause-all" {
            let ok = await dispatch(.pauseAll)
            sendJSON(conn, status: ok ? "200 OK" : "500 Internal Server Error", body: ["ok": ok])
        } else if method == "POST" && pathOnly == "/api/v1/resume-all" {
            let ok = await dispatch(.resumeAll)
            sendJSON(conn, status: ok ? "200 OK" : "500 Internal Server Error", body: ["ok": ok])
        } else if method == "POST" && pathOnly == "/api/v1/toggle-turtle" {
            let ok = await dispatch(.toggleTurtle)
            sendJSON(conn, status: ok ? "200 OK" : "500 Internal Server Error", body: ["ok": ok])
        } else if method == "POST" && pathOnly == "/api/v1/magnets" {
            let obj = (try? JSONSerialization.jsonObject(with: req.body) as? [String: Any]) ?? [:]
            guard let uri = obj["uri"] as? String, !uri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                sendJSON(conn, status: "400 Bad Request", body: ["ok": false, "error": "Missing magnet uri"])
                return
            }
            let ok = await dispatch(.addMagnet(uri))
            sendJSON(conn, status: ok ? "200 OK" : "400 Bad Request", body: ["ok": ok])
        }
        // MARK: qBittorrent WebAPI v2 Compatibility (Sonarr / Radarr / Prowlarr / Autobrr / cross-seed)
        else if method == "GET" && pathOnly == "/api/v2/app/version" {
            sendPlain(conn, status: "200 OK", body: "v5.0.0-swifttor")
        } else if method == "GET" && pathOnly == "/api/v2/app/webapiVersion" {
            sendPlain(conn, status: "200 OK", body: "2.11.2")
        } else if method == "POST" && pathOnly == "/api/v2/auth/login" {
            sendPlain(conn, status: "200 OK", body: "Ok.")
        } else if method == "GET" && pathOnly == "/api/v2/torrents/info" {
            let snaps = await (statusProvider?() ?? [])
            let list: [[String: Any]] = snaps.map { snap in
                [
                    "hash": snap.id.hexString,
                    "name": snap.name,
                    "size": snap.totalLength,
                    "progress": snap.progress,
                    "dlspeed": snap.downloadRate,
                    "upspeed": snap.uploadRate,
                    "num_seeds": snap.connectedSeeds,
                    "num_leechs": max(0, snap.connectedPeers - snap.connectedSeeds),
                    "ratio": snap.shareRatio,
                    "category": snap.category,
                    "tags": snap.override.tags.joined(separator: ", "),
                    "save_path": snap.destinationURL.path,
                    "state": Self.qbState(for: snap.state),
                    "added_on": Int(snap.addedAt.timeIntervalSince1970)
                ]
            }
            let data = (try? JSONSerialization.data(withJSONObject: list)) ?? Data("[]".utf8)
            sendRawJSON(conn, status: "200 OK", data: data)
        } else if method == "GET" && pathOnly == "/api/v2/transfer/info" {
            let snaps = await (statusProvider?() ?? [])
            let totalDown = snaps.reduce(Int64(0)) { $0 + $1.downloadRate }
            let totalUp = snaps.reduce(Int64(0)) { $0 + $1.uploadRate }
            sendJSON(conn, status: "200 OK", body: [
                "dl_info_speed": totalDown,
                "up_info_speed": totalUp,
                "connection_status": "connected"
            ])
        } else if method == "GET" && pathOnly == "/api/v2/torrents/categories" {
            let snaps = await (statusProvider?() ?? [])
            var cats: [String: [String: String]] = [:]
            for c in Set(snaps.map(\.category) + ["General", "Software", "Media", "Documents"]) {
                cats[c] = ["name": c, "savePath": ""]
            }
            let data = (try? JSONSerialization.data(withJSONObject: cats)) ?? Data("{}".utf8)
            sendRawJSON(conn, status: "200 OK", data: data)
        } else if method == "POST" && pathOnly == "/api/v2/torrents/add" {
            let bodyText = String(data: req.body, encoding: .utf8) ?? ""
            var magnetURI = Self.extractFormValue(named: "urls", from: bodyText)
            var category = Self.extractFormValue(named: "category", from: bodyText)
            var paused = Self.extractFormValue(named: "paused", from: bodyText)?.lowercased() == "true"

            if contentType.lowercased().contains("multipart/form-data") {
                if magnetURI == nil {
                    magnetURI = Self.extractMultipartFormValue(named: "urls", contentType: contentType, body: req.body)
                }
                if category == nil {
                    category = Self.extractMultipartFormValue(named: "category", contentType: contentType, body: req.body)
                }
                if let pStr = Self.extractMultipartFormValue(named: "paused", contentType: contentType, body: req.body) {
                    paused = pStr.lowercased() == "true"
                }
            }

            if let uri = magnetURI?.trimmingCharacters(in: .whitespacesAndNewlines), !uri.isEmpty {
                let firstURI = uri.split(whereSeparator: \.isNewline).first.map(String.init) ?? uri
                let ok = await dispatch(.addMagnet(firstURI))
                sendPlain(conn, status: ok ? "200 OK" : "415 Unsupported Media Type", body: ok ? "Ok." : "Fails.")
            } else if contentType.lowercased().contains("multipart/form-data"),
                      let part = Self.extractMultipartPart(named: ["torrents", "file", "torrent"], contentType: contentType, body: req.body),
                      !part.data.isEmpty {
                let ok = await dispatch(.addTorrentData(
                    data: part.data,
                    filename: part.filename,
                    category: (category?.isEmpty == false) ? category : nil,
                    startPaused: paused
                ))
                sendPlain(conn, status: ok ? "200 OK" : "415 Unsupported Media Type", body: ok ? "Ok." : "Fails.")
            } else {
                sendPlain(conn, status: "415 Unsupported Media Type", body: "Fails.")
            }
        } else if method == "POST" && pathOnly == "/api/v2/torrents/pause" {
            let bodyText = String(data: req.body, encoding: .utf8) ?? ""
            let hashes = Self.parseQBTorrentHashes(from: bodyText, query: req.query)
            let ok: Bool
            if let hashes {
                var anyOK = false
                for h in hashes {
                    if await dispatch(.pause(hashHex: h)) { anyOK = true }
                }
                ok = anyOK
            } else {
                ok = await dispatch(.pauseAll)
            }
            sendPlain(conn, status: ok ? "200 OK" : "404 Not Found", body: ok ? "Ok." : "Fails.")
        } else if method == "POST" && pathOnly == "/api/v2/torrents/resume" {
            let bodyText = String(data: req.body, encoding: .utf8) ?? ""
            let hashes = Self.parseQBTorrentHashes(from: bodyText, query: req.query)
            let ok: Bool
            if let hashes {
                var anyOK = false
                for h in hashes {
                    if await dispatch(.resume(hashHex: h)) { anyOK = true }
                }
                ok = anyOK
            } else {
                ok = await dispatch(.resumeAll)
            }
            sendPlain(conn, status: ok ? "200 OK" : "404 Not Found", body: ok ? "Ok." : "Fails.")
        }
        // MARK: Transmission RPC Compatibility (`POST /transmission/rpc`)
        else if method == "POST" && pathOnly == "/transmission/rpc" {
            let obj = (try? JSONSerialization.jsonObject(with: req.body) as? [String: Any]) ?? [:]
            let rpcMethod = obj["method"] as? String ?? ""
            let rpcArgs = obj["arguments"] as? [String: Any] ?? [:]
            switch rpcMethod {
            case "session-get":
                let payload: [String: Any] = [
                    "result": "success",
                    "arguments": [
                        "version": "4.0.0-swifttor",
                        "rpc-version": 17,
                        "download-dir": FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? ""
                    ]
                ]
                let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
                sendRawJSON(conn, status: "200 OK", data: data)
            case "torrent-get":
                let snaps = await (statusProvider?() ?? [])
                let items: [[String: Any]] = snaps.enumerated().map { idx, snap in
                    [
                        "id": idx + 1,
                        "hashString": snap.id.hexString,
                        "name": snap.name,
                        "totalSize": snap.totalLength,
                        "percentDone": snap.progress,
                        "rateDownload": snap.downloadRate,
                        "rateUpload": snap.uploadRate,
                        "status": snap.state == .paused ? 0 : (snap.progress >= 1.0 ? 6 : 4)
                    ]
                }
                let payload: [String: Any] = ["result": "success", "arguments": ["torrents": items]]
                let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
                sendRawJSON(conn, status: "200 OK", data: data)
            case "torrent-add":
                if let metainfoB64 = rpcArgs["metainfo"] as? String,
                   let data = Data(base64Encoded: metainfoB64) {
                    let ok = await dispatch(.addTorrentData(data: data, filename: nil, category: nil, startPaused: false))
                    sendJSON(conn, status: "200 OK", body: ["result": ok ? "success" : "invalid torrent"])
                } else if let uri = rpcArgs["filename"] as? String {
                    let ok = await dispatch(.addMagnet(uri))
                    sendJSON(conn, status: "200 OK", body: ["result": ok ? "success" : "invalid torrent"])
                } else {
                    sendJSON(conn, status: "200 OK", body: ["result": "invalid torrent"])
                }
            case "torrent-start", "torrent-start-now":
                let ok = await dispatch(.resumeAll)
                sendJSON(conn, status: "200 OK", body: ["result": ok ? "success" : "error"])
            case "torrent-stop":
                let ok = await dispatch(.pauseAll)
                sendJSON(conn, status: "200 OK", body: ["result": ok ? "success" : "error"])
            default:
                sendJSON(conn, status: "200 OK", body: ["result": "unknown method"])
            }
        } else {
            sendJSON(conn, status: "404 Not Found", body: ["error": "Not found"])
        }
    }

    private func dispatch(_ action: RESTAction) async -> Bool {
        if let extended = extendedActionHandler {
            return await extended(action)
        }
        guard let legacy = actionHandler else { return false }
        switch action {
        case .pauseAll: return await legacy("pause-all", nil)
        case .resumeAll: return await legacy("resume-all", nil)
        case .toggleTurtle: return await legacy("toggle-turtle", nil)
        case .addMagnet(let uri): return await legacy("add-magnet", uri)
        case .addTorrentData(let data, _, _, _):
            return await legacy("add-torrent-base64", data.base64EncodedString())
        case .pause(let hashHex): return await legacy("torrent-pause", hashHex)
        case .resume(let hashHex): return await legacy("torrent-resume", hashHex)
        case .recheck(let hashHex): return await legacy("torrent-recheck", hashHex)
        case .remove(let hashHex, let deleteFiles):
            return await legacy(deleteFiles ? "torrent-remove-delete" : "torrent-remove", hashHex)
        case .setFilePriority, .updateOverride, .updateGlobalLimits, .updateGlass:
            return false
        }
    }

    // MARK: - SSE Streaming

    private static let sseHeaderData = Data([
        "HTTP/1.1 200 OK",
        "Content-Type: text/event-stream; charset=utf-8",
        "Cache-Control: no-cache",
        "Connection: keep-alive",
        "X-Accel-Buffering: no",
        "",
        ""
    ].joined(separator: "\r\n").utf8)

    private static let sseEventPrefix = Data("event: status\ndata: ".utf8)
    private static let sseEventSuffix = Data("\n\n".utf8)

    private func startSSEStream(on conn: NWConnection) {
        let id = UUID()
        let gen = serverGeneration
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                Task { await self?.closeSSE(id: id) }
            default:
                break
            }
        }
        Task { [weak self] in
            let headerOK = await Self.sendChunk(Self.sseHeaderData, on: conn)
            guard headerOK, let self else {
                conn.cancel()
                return
            }
            await self.registerSSEClient(id: id, conn: conn, generation: gen)
        }
    }

    private func registerSSEClient(id: UUID, conn: NWConnection, generation: UInt64) {
        guard serverGeneration == generation, listener != nil else {
            conn.cancel()
            return
        }
        sseConnections[id] = conn
        ensureSSEBroadcasterRunning()
    }

    private func ensureSSEBroadcasterRunning() {
        guard sseBroadcastTask == nil, !sseConnections.isEmpty else { return }
        sseBroadcastTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let targets = await self.currentSSETargets()
                if targets.isEmpty { break }
                let payload = await self.buildStatusPayloadData()
                var frame = Data(capacity: Self.sseEventPrefix.count + payload.count + Self.sseEventSuffix.count)
                frame.append(Self.sseEventPrefix)
                frame.append(payload)
                frame.append(Self.sseEventSuffix)
                // Send concurrently so one stalled SSE client cannot head-of-line block others.
                let failedIDs = await withTaskGroup(of: UUID?.self) { group in
                    for (id, conn) in targets {
                        let out = frame
                        group.addTask {
                            let ok = await Self.sendChunk(out, on: conn)
                            return ok ? nil : id
                        }
                    }
                    var failed: [UUID] = []
                    for await maybeID in group {
                        if let id = maybeID { failed.append(id) }
                    }
                    return failed
                }
                for id in failedIDs {
                    await self.closeSSE(id: id)
                }
                try? await Task.sleep(for: .seconds(1))
            }
            await self?.clearSSEBroadcaster()
        }
    }

    private func currentSSETargets() -> [(UUID, NWConnection)] {
        Array(sseConnections)
    }

    private func clearSSEBroadcaster() {
        sseBroadcastTask = nil
    }

    private func closeSSE(id: UUID) {
        sseConnections.removeValue(forKey: id)?.cancel()
        if sseConnections.isEmpty {
            sseBroadcastTask?.cancel()
            sseBroadcastTask = nil
        }
    }

    private static func sendChunk(_ data: Data, on conn: NWConnection) async -> Bool {
        await withCheckedContinuation { cont in
            conn.send(content: data, completion: .contentProcessed { error in
                cont.resume(returning: error == nil)
            })
        }
    }

    private func buildStatusPayloadData() async -> Data {
        let snaps = await (statusProvider?() ?? [])
        let settings = await settingsProvider?()
        let list = snaps.map(Self.buildTorrentSummaryDict)
        let totalDown = snaps.reduce(Int64(0)) { $0 + $1.downloadRate }
        let totalUp = snaps.reduce(Int64(0)) { $0 + $1.uploadRate }
        var payload: [String: Any] = [
            "torrents": list,
            "globalDownloadRate": totalDown,
            "globalUploadRate": totalUp
        ]
        if let settings {
            payload["globalDownloadLimitBytesPerSec"] = settings.globalDownloadLimitBytesPerSec
            payload["globalUploadLimitBytesPerSec"] = settings.globalUploadLimitBytesPerSec
            payload["turtleModeEnabled"] = settings.turtleModeEnabled
        } else {
            payload["globalDownloadLimitBytesPerSec"] = Int64(0)
            payload["globalUploadLimitBytesPerSec"] = Int64(0)
            payload["turtleModeEnabled"] = false
        }
        return (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
    }

    // MARK: - Serialization Helpers

    public static func buildTorrentSummaryDict(_ snap: TorrentSnapshot) -> [String: Any] {
        var item: [String: Any] = [
            "id": snap.id.hexString,
            "name": snap.name,
            "state": snap.state.rawValue,
            "progress": snap.progress,
            "downloadRate": snap.downloadRate,
            "uploadRate": snap.uploadRate,
            "peers": snap.connectedPeers,
            "seeds": snap.connectedSeeds,
            "category": snap.category,
            "tags": snap.override.tags,
            "totalLength": snap.totalLength,
            "verifiedBytes": snap.verifiedBytes,
            "shareRatio": snap.shareRatio,
            "isPrivate": snap.isPrivate
        ]
        if let eta = snap.etaSeconds, eta.isFinite {
            item["etaSeconds"] = eta
        }
        return item
    }

    public static func buildTorrentDetailDict(_ snap: TorrentSnapshot) -> [String: Any] {
        let files: [[String: Any]] = snap.files.map { f in
            [
                "index": f.id,
                "name": f.displayName,
                "relativePath": f.relativePath,
                "length": f.length,
                "bytesCompleted": f.bytesCompleted,
                "progress": f.progress,
                "priority": f.priority.label.lowercased()
            ]
        }
        let peers: [[String: Any]] = snap.peers.map { p in
            var dict: [String: Any] = [
                "id": p.id,
                "ip": p.endpoint.host,
                "port": Int(p.endpoint.port),
                "clientName": p.clientName,
                "progress": p.progress,
                "downloadRate": p.downloadRate,
                "uploadRate": p.uploadRate,
                "flags": p.flags,
                "source": p.source
            ]
            if let country = p.countryCode, !country.isEmpty {
                dict["country"] = country
            }
            if let rtt = p.rttMilliseconds {
                dict["rtt"] = rtt
            }
            return dict
        }
        let trackers: [[String: Any]] = snap.trackers.map { tr in
            [
                "url": tr.url.absoluteString,
                "tier": tr.tier,
                "status": tr.status,
                "seeders": tr.seeders,
                "leechers": tr.leechers,
                "hasError": tr.hasError
            ]
        }
        var detail: [String: Any] = [
            "id": snap.id.hexString,
            "name": snap.name,
            "state": snap.state.rawValue,
            "progress": snap.progress,
            "downloadRate": snap.downloadRate,
            "uploadRate": snap.uploadRate,
            "totalLength": snap.totalLength,
            "wantedLength": snap.wantedLength,
            "verifiedBytes": snap.verifiedBytes,
            "sessionDownloaded": snap.sessionDownloaded,
            "sessionUploaded": snap.sessionUploaded,
            "totalDownloaded": snap.totalDownloaded,
            "totalUploaded": snap.totalUploaded,
            "shareRatio": snap.shareRatio,
            "peersCount": snap.connectedPeers,
            "seedsCount": snap.connectedSeeds,
            "totalKnownPeers": snap.totalKnownPeers,
            "availability": snap.availability,
            "category": snap.category,
            "tags": snap.override.tags,
            "isPrivate": snap.isPrivate,
            "destinationPath": snap.destinationURL.path,
            "magnetURI": snap.magnetURI,
            "downloadLimitBytesPerSec": snap.override.downloadLimitBytesPerSec ?? Int64(0),
            "uploadLimitBytesPerSec": snap.override.uploadLimitBytesPerSec ?? Int64(0),
            "files": files,
            "peers": peers,
            "trackers": trackers
        ]
        if let err = snap.errorMessage, !err.isEmpty {
            detail["errorMessage"] = err
        }
        if let comment = snap.comment, !comment.isEmpty {
            detail["comment"] = comment
        }
        if let eta = snap.etaSeconds, eta.isFinite {
            detail["etaSeconds"] = eta
        }
        return detail
    }

    // MARK: - Parsing & TLS Helpers

    public static func loadPKCS12Identity(path: String, passphrase: String) throws -> sec_identity_t {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RESTServerError.tlsConfigurationFailed("TLS is enabled, but no PKCS#12 (.p12) certificate path was configured.")
        }
        let url = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw RESTServerError.tlsConfigurationFailed("PKCS#12 file not found or unreadable at '\(url.path)'.")
        }
        let p12Data: Data
        do {
            p12Data = try Data(contentsOf: url)
        } catch {
            throw RESTServerError.tlsConfigurationFailed("Could not read PKCS#12 file: \(error.localizedDescription)")
        }
        let options: [String: Any] = [kSecImportExportPassphrase as String: passphrase]
        var rawItems: CFArray?
        let status = SecPKCS12Import(p12Data as CFData, options as CFDictionary, &rawItems)
        guard status == errSecSuccess else {
            if status == errSecAuthFailed {
                throw RESTServerError.tlsConfigurationFailed("Incorrect PKCS#12 passphrase.")
            }
            throw RESTServerError.tlsConfigurationFailed("SecPKCS12Import failed with OSStatus \(status).")
        }
        guard let items = rawItems as? [[String: Any]],
              let first = items.first,
              let identityRef = first[kSecImportItemIdentity as String],
              CFGetTypeID(identityRef as CFTypeRef) == SecIdentityGetTypeID() else {
            throw RESTServerError.tlsConfigurationFailed("PKCS#12 archive did not contain a valid certificate + private key identity.")
        }
        let secIdentity = identityRef as! SecIdentity
        guard let nwIdentity = sec_identity_create(secIdentity) else {
            throw RESTServerError.tlsConfigurationFailed("Could not create Network.framework TLS identity.")
        }
        return nwIdentity
    }

    /// Parses qBittorrent v2 `hashes=` parameter (from form body or query fallback).
    /// Returns `nil` when empty or `"all"` (meaning pause-all / resume-all), otherwise individual hashes.
    public static func parseQBTorrentHashes(from body: String, query: String = "") -> [String]? {
        let raw = extractFormValue(named: "hashes", from: body) ?? extractFormValue(named: "hashes", from: query)
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed
            .split(separator: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        if parts.contains(where: { $0.caseInsensitiveCompare("all") == .orderedSame }) {
            return nil
        }
        return parts
    }

    public static func extractBoundary(from contentType: String) -> String? {
        for rawParam in contentType.split(separator: ";").dropFirst() {
            let param = rawParam.trimmingCharacters(in: .whitespacesAndNewlines)
            if param.lowercased().hasPrefix("boundary=") {
                var val = String(param.dropFirst("boundary=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                return val.isEmpty ? nil : val
            }
        }
        return nil
    }

    public static func extractMultipartPart(
        named fieldNames: Set<String>,
        contentType: String,
        body: Data,
        allowFilenameFallback: Bool = true
    ) -> (filename: String?, data: Data)? {
        guard let boundary = extractBoundary(from: contentType) else { return nil }
        let marker = Data("--\(boundary)".utf8)
        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let crlf = Data([0x0D, 0x0A])

        var searchStart = body.startIndex
        var ranges: [Range<Data.Index>] = []
        while let found = body.range(of: marker, in: searchStart..<body.endIndex) {
            ranges.append(found)
            searchStart = found.upperBound
        }
        guard ranges.count >= 2 else { return nil }

        for i in 0..<(ranges.count - 1) {
            var partStart = ranges[i].upperBound
            // Closing boundary `--`
            if body.distance(from: partStart, to: body.endIndex) >= 2,
               body[partStart] == UInt8(ascii: "-"),
               body[body.index(after: partStart)] == UInt8(ascii: "-") {
                break
            }
            if body.range(of: crlf, options: .anchored, in: partStart..<body.endIndex) != nil {
                partStart += 2
            }
            var partEnd = ranges[i + 1].lowerBound
            if partEnd >= partStart + 2,
               body[partEnd - 2] == 0x0D,
               body[partEnd - 1] == 0x0A {
                partEnd -= 2
            }
            guard partStart < partEnd else { continue }
            guard let sepRange = body.range(of: headerSep, in: partStart..<partEnd) else { continue }
            let headerData = body.subdata(in: partStart..<sepRange.lowerBound)
            guard let headerStr = String(data: headerData, encoding: .utf8) else { continue }
            let disposition = headerStr
                .components(separatedBy: "\r\n")
                .first { $0.lowercased().hasPrefix("content-disposition:") } ?? ""

            let name = extractQuotedOrBareAttribute("name", from: disposition)
            let filename = extractQuotedOrBareAttribute("filename", from: disposition)
            let matchesName = name.map { fieldNames.contains($0.lowercased()) } ?? false
            let hasFile = (filename?.isEmpty == false)
            if matchesName {
                let payload = body.subdata(in: sepRange.upperBound..<partEnd)
                return (filename, payload)
            }
            if allowFilenameFallback && hasFile {
                let payload = body.subdata(in: sepRange.upperBound..<partEnd)
                if !payload.isEmpty {
                    return (filename, payload)
                }
            }
        }
        return nil
    }

    public static func extractMultipartFormValue(named key: String, contentType: String, body: Data) -> String? {
        guard let part = extractMultipartPart(
            named: [key.lowercased()],
            contentType: contentType,
            body: body,
            allowFilenameFallback: false
        ) else {
            return nil
        }
        return String(data: part.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parseUploadPayload(
        contentType: String,
        body: Data
    ) -> (data: Data, filename: String?, category: String?, startPaused: Bool)? {
        guard !body.isEmpty else { return nil }
        let lowerCT = contentType.lowercased()
        if lowerCT.contains("application/json") || body.first == UInt8(ascii: "{") {
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let b64 = obj["data"] as? String else {
                return nil
            }
            let cleaned = b64
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let decoded = Data(base64Encoded: cleaned), !decoded.isEmpty else {
                return nil
            }
            let filename = (obj["filename"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let category = (obj["category"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let startPaused = (obj["startPaused"] as? Bool) ?? false
            return (decoded, (filename?.isEmpty == false) ? filename : nil, (category?.isEmpty == false) ? category : nil, startPaused)
        }
        // Raw `.torrent` binary payload (bencoded dictionary starts with 'd')
        if lowerCT.contains("x-bittorrent") || lowerCT.contains("octet-stream") || body.first == UInt8(ascii: "d") {
            return (body, nil, nil, false)
        }
        return nil
    }

    public static func parseFilePriority(_ raw: Any?) -> FilePriority? {
        if let s = raw as? String {
            switch s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "skip", "0": return .skip
            case "low", "1": return .low
            case "normal", "2": return .normal
            case "high", "3": return .high
            default: return nil
            }
        }
        if let n = parseInt(raw) {
            return FilePriority(rawValue: n)
        }
        return nil
    }

    private static func parseInt(_ raw: Any?) -> Int? {
        if raw is Bool { return nil }
        if let i = raw as? Int { return i }
        if let n = raw as? NSNumber { return n.intValue }
        return nil
    }

    private static func parseNonNegativeInt64(_ raw: Any?) -> Int64? {
        if raw is Bool { return nil }
        if let i = raw as? Int64 { return max(0, i) }
        if let i = raw as? Int { return max(0, Int64(i)) }
        if let u = raw as? UInt64 { return u <= UInt64(Int64.max) ? Int64(u) : Int64.max }
        if let d = raw as? Double, d.isFinite {
            guard d >= 0 else { return 0 }
            return d < Double(Int64.max) ? Int64(d) : Int64.max
        }
        if let n = raw as? NSNumber {
            let d = n.doubleValue
            guard d.isFinite else { return nil }
            if d <= 0 { return 0 }
            return d < Double(Int64.max) ? n.int64Value : Int64.max
        }
        return nil
    }

    private static func parseLimitPatch(in dict: [String: Any], key: String) -> RESTLimitPatch {
        guard let raw = dict[key] else { return .unchanged }
        if raw is NSNull { return .unlimited }
        if let val = parseNonNegativeInt64(raw) {
            return val == 0 ? .unlimited : .bytes(val)
        }
        return .unchanged
    }

    private static func extractQuotedOrBareAttribute(_ attr: String, from header: String) -> String? {
        for rawPart in header.split(separator: ";") {
            let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
            if part.lowercased().hasPrefix("\(attr.lowercased())=") {
                var val = String(part.dropFirst(attr.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                    val = String(val.dropFirst().dropLast())
                }
                return val
            }
        }
        return nil
    }

    static func decodeChunkedBody(_ data: Data.SubSequence) -> Data? {
        let crlf = Data([0x0D, 0x0A])
        var idx = data.startIndex
        var out = Data()
        while true {
            guard let lineEnd = data.range(of: crlf, in: idx..<data.endIndex) else { return nil }
            let sizeLine = String(bytes: data[idx..<lineEnd.lowerBound], encoding: .ascii)?
                .split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard let chunkSize = Int(sizeLine, radix: 16), chunkSize >= 0 else { return nil }
            idx = lineEnd.upperBound
            let remaining = data.distance(from: idx, to: data.endIndex)
            guard remaining >= 2 else { return nil }
            if chunkSize == 0 {
                return out
            }
            // Overflow-safe bounds check and trailing CRLF verification.
            guard chunkSize <= remaining - 2,
                  out.count <= maxRequestBodyBytes - chunkSize else { return nil }
            let chunkEnd = data.index(idx, offsetBy: chunkSize)
            let crlfEnd = data.index(chunkEnd, offsetBy: 2)
            guard data[chunkEnd] == 0x0D, data[data.index(after: chunkEnd)] == 0x0A else { return nil }
            out.append(data[idx..<chunkEnd])
            idx = crlfEnd
        }
    }

    private func sendJSON(_ conn: NWConnection, status: String, body: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        sendRawJSON(conn, status: status, data: data)
    }

    /// Constant-time UTF-8 byte equality check to avoid timing side-channels on Bearer tokens.
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        var diff = a.count ^ b.count
        let maxLen = max(a.count, b.count)
        for i in 0..<maxLen {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            diff |= Int(x ^ y)
        }
        return diff == 0
    }

    public static func isAuthorizedBearerHeader(_ header: String, expectedToken: String) -> Bool {
        let prefix = "bearer "
        guard header.count >= prefix.count,
              header.prefix(prefix.count).lowercased() == prefix else {
            return false
        }
        let presented = String(header.dropFirst(prefix.count))
        return constantTimeEquals(presented, expectedToken)
    }

    public static func isAllowedLoopbackHost(_ hostHeader: String?) -> Bool {
        guard let raw = hostHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return true
        }
        let hostOnly: String
        if raw.hasPrefix("["), let close = raw.firstIndex(of: "]") {
            hostOnly = String(raw[raw.index(after: raw.startIndex)..<close]).lowercased()
        } else if let colon = raw.lastIndex(of: ":"), raw.firstIndex(of: ":") == colon {
            hostOnly = String(raw[..<colon]).lowercased()
        } else {
            hostOnly = raw.lowercased()
        }
        return hostOnly == "127.0.0.1" || hostOnly == "localhost" || hostOnly == "::1"
    }

    private func sendRawJSON(_ conn: NWConnection, status: String, data: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nX-Content-Type-Options: nosniff\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(data)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    private func sendPlain(_ conn: NWConnection, status: String, body: String) {
        let data = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nX-Content-Type-Options: nosniff\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n"
        var out = Data(header.utf8)
        out.append(data)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    private static func qbState(for state: TorrentState) -> String {
        switch state {
        case .downloading: "downloading"
        case .seeding: "uploading"
        case .completed: "pausedUP"
        case .paused: "pausedDL"
        case .checking: "checkingDL"
        case .fetchingMetadata: "metaDL"
        case .error: "error"
        }
    }

    public static func extractFormValue(named key: String, from body: String) -> String? {
        for pair in body.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 && String(kv[0]) == key {
                let plusFixed = String(kv[1]).replacingOccurrences(of: "+", with: " ")
                return plusFixed.removingPercentEncoding ?? plusFixed
            }
        }
        return nil
    }

    private func sendHTML(_ conn: NWConnection, html: String) {
        let data = Data(html.utf8)
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/html; charset=utf-8",
            "X-Content-Type-Options: nosniff",
            "X-Frame-Options: DENY",
            "Referrer-Policy: no-referrer",
            "Content-Security-Policy: default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'",
            "Content-Length: \(data.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var out = Data(header.utf8)
        out.append(data)
        conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
    }

    public static let webUIHTML: String = """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width,initial-scale=1" />
      <title>SwiftTor Remote</title>
      <style>
        :root {
          color-scheme: light dark;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
          --bg: #eef2f7;
          --bg-grad-a: rgba(59, 130, 246, 0.16);
          --bg-grad-b: rgba(16, 185, 129, 0.12);
          --glass: rgba(255, 255, 255, 0.62);
          --border: rgba(15, 23, 42, 0.12);
          --rim: rgba(255, 255, 255, 0.72);
          --fg: #0f172a;
          --muted: rgba(15, 23, 42, 0.62);
          --accent: #007aff;
          --danger: #dc2626;
          --ok: #059669;
        }
        @media (prefers-color-scheme: dark) {
          :root {
            --bg: #0b1020;
            --bg-grad-a: rgba(59, 130, 246, 0.24);
            --bg-grad-b: rgba(99, 102, 241, 0.20);
            --glass: rgba(24, 30, 48, 0.56);
            --border: rgba(255, 255, 255, 0.14);
            --rim: rgba(255, 255, 255, 0.18);
            --fg: #f1f5f9;
            --muted: rgba(241, 245, 249, 0.62);
            --accent: #409cff;
            --danger: #f87171;
            --ok: #34d399;
          }
        }
        * { box-sizing: border-box; }
        body {
          margin: 0;
          min-height: 100vh;
          color: var(--fg);
          background:
            radial-gradient(900px 500px at 10% -10%, var(--bg-grad-a), transparent 60%),
            radial-gradient(800px 500px at 95% 0%, var(--bg-grad-b), transparent 55%),
            var(--bg);
        }
        main { max-width: 960px; margin: 0 auto; padding: 18px 14px 48px; }
        .glass {
          background: var(--glass);
          backdrop-filter: blur(22px) saturate(145%);
          -webkit-backdrop-filter: blur(22px) saturate(145%);
          border: 1px solid var(--border);
          box-shadow: inset 0 1px 0 var(--rim), 0 10px 30px rgba(0, 0, 0, 0.08);
          border-radius: 16px;
        }
        header {
          padding: 14px 18px;
          display: flex;
          justify-content: space-between;
          align-items: center;
          gap: 12px;
          flex-wrap: wrap;
          margin-bottom: 12px;
        }
        h1 { font-size: 20px; margin: 0; letter-spacing: -0.02em; }
        .status-line { display: flex; align-items: center; gap: 10px; flex-wrap: wrap; font-size: 13px; }
        .badge {
          display: inline-flex; align-items: center; gap: 6px;
          padding: 3px 9px; border-radius: 999px; font-size: 11px; font-weight: 600;
          border: 1px solid var(--border); background: rgba(128, 128, 128, 0.12);
        }
        .badge.live { color: var(--ok); border-color: color-mix(in srgb, var(--ok) 45%, transparent); }
        .badge.err { color: var(--danger); border-color: color-mix(in srgb, var(--danger) 45%, transparent); }
        .panel { padding: 12px 14px; margin-bottom: 10px; }
        .row { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
        .grow { flex: 1; min-width: 170px; }
        input, button {
          font: inherit; font-size: 13px;
          padding: 8px 11px; border-radius: 10px;
          border: 1px solid var(--border);
          background: color-mix(in srgb, var(--glass) 80%, transparent);
          color: var(--fg);
        }
        input:focus { outline: 2px solid color-mix(in srgb, var(--accent) 45%, transparent); border-color: var(--accent); }
        button { cursor: pointer; font-weight: 600; transition: transform 0.08s ease, opacity 0.15s ease; }
        button:hover { opacity: 0.88; }
        button:active { transform: scale(0.97); }
        button.primary { background: var(--accent); color: #fff; border-color: transparent; }
        button.active { background: color-mix(in srgb, var(--accent) 22%, transparent); border-color: var(--accent); color: var(--accent); }
        button.danger { color: var(--danger); }
        button.sm { padding: 5px 9px; font-size: 12px; border-radius: 8px; }
        .tabs { display: flex; gap: 6px; flex-wrap: wrap; margin-bottom: 10px; }
        .tab {
          padding: 6px 12px; border-radius: 999px; font-size: 12px;
          background: var(--glass); border: 1px solid var(--border);
        }
        .tab.selected { background: var(--accent); color: #fff; border-color: transparent; }
        .card { padding: 13px 15px; margin-bottom: 10px; }
        .card-head { display: flex; justify-content: space-between; gap: 10px; align-items: flex-start; flex-wrap: wrap; }
        .title { font-weight: 650; word-break: break-word; }
        .muted { color: var(--muted); font-size: 12px; }
        .pill {
          display: inline-block; padding: 2px 7px; border-radius: 999px;
          font-size: 11px; border: 1px solid var(--border); margin-right: 4px;
        }
        .bar { width: 100%; height: 7px; border-radius: 999px; overflow: hidden; background: rgba(128,128,128,0.22); margin: 9px 0; }
        .bar > span { display: block; height: 100%; background: var(--accent); transition: width 0.25s ease; }
        .bar.done > span { background: var(--ok); }
        .bar.err > span { background: var(--danger); }
        .limits-grid { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; margin-top: 8px; }
        .limits-grid input { width: 130px; }
        .toast { position: fixed; right: 16px; bottom: 16px; padding: 10px 14px; font-size: 13px; display: none; }
      </style>
    </head>
    <body>
      <main>
        <header class="glass">
          <div>
            <h1>SwiftTor Remote</h1>
            <div id="speeds" class="muted">↓ 0 B/s • ↑ 0 B/s</div>
          </div>
          <div class="status-line">
            <span id="connBadge" class="badge">Connecting…</span>
            <button id="turtleBtn" type="button" onclick="post('/api/v1/toggle-turtle')">Turtle Off</button>
          </div>
        </header>

        <section class="glass panel">
          <div class="row">
            <input id="token" type="password" class="grow" placeholder="Bearer token (stored locally, header-only)" />
            <button type="button" onclick="saveToken()">Save Token</button>
            <button type="button" onclick="post('/api/v1/pause-all')">Pause All</button>
            <button type="button" onclick="post('/api/v1/resume-all')">Resume All</button>
          </div>
          <div class="limits-grid">
            <span class="muted">Global Limits (KB/s, 0 = ∞):</span>
            <input id="dlLimit" type="number" min="0" placeholder="Down KB/s" />
            <input id="ulLimit" type="number" min="0" placeholder="Up KB/s" />
            <button type="button" class="sm" onclick="saveLimits()">Apply Limits</button>
          </div>
        </section>

        <section class="glass panel">
          <div class="row">
            <input id="magnet" class="grow" placeholder="magnet:?xt=urn:btih:..." />
            <button type="button" class="primary" onclick="addMagnet()">Add Magnet</button>
            <label class="badge" style="cursor:pointer;padding:8px 11px;font-size:13px;">
              Upload .torrent
              <input id="torrentFile" type="file" accept=".torrent,application/x-bittorrent" hidden onchange="uploadTorrent(this)" />
            </label>
          </div>
        </section>

        <div class="row" style="margin-bottom:10px;justify-content:space-between;">
          <div id="tabs" class="tabs"></div>
          <input id="search" type="search" placeholder="Filter by name, category, tag…" oninput="render()" style="min-width:210px;" />
        </div>

        <section id="list"></section>
      </main>
      <div id="toast" class="glass toast"></div>

      <script>
        const FILTERS = ['all', 'downloading', 'seeding', 'completed', 'paused', 'error'];
        let currentFilter = 'all';
        let lastData = { torrents: [], globalDownloadRate: 0, globalUploadRate: 0, globalDownloadLimitBytesPerSec: 0, globalUploadLimitBytesPerSec: 0, turtleModeEnabled: false };
        let sseController = null;
        let pollTimer = null;
        let toastTimer = null;

        const fmtRate = b => b < 1024 ? b + ' B/s' : b < 1048576 ? (b / 1024).toFixed(0) + ' KB/s' : (b / 1048576).toFixed(2) + ' MB/s';
        const fmtSize = b => b < 1024 ? b + ' B' : b < 1048576 ? (b / 1024).toFixed(1) + ' KB' : b < 1073741824 ? (b / 1048576).toFixed(1) + ' MB' : (b / 1073741824).toFixed(2) + ' GB';
        const fmtETA = s => {
          if (s == null || !isFinite(s) || s < 0) return '';
          if (s < 60) return Math.round(s) + 's';
          if (s < 3600) return Math.floor(s / 60) + 'm ' + Math.round(s % 60) + 's';
          return Math.floor(s / 3600) + 'h ' + Math.floor((s % 3600) / 60) + 'm';
        };
        const esc = v => String(v ?? '').replace(/[&<>"']/g, ch => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[ch]));
        const hdrs = (json = true) => {
          const t = localStorage.getItem('st_tok') || '';
          const h = {};
          if (t) h['Authorization'] = 'Bearer ' + t;
          if (json) h['Content-Type'] = 'application/json';
          return h;
        };

        document.getElementById('token').value = localStorage.getItem('st_tok') || '';

        function notify(msg) {
          const el = document.getElementById('toast');
          el.textContent = msg;
          el.style.display = 'block';
          clearTimeout(toastTimer);
          toastTimer = setTimeout(() => { el.style.display = 'none'; }, 2600);
        }

        function setConn(text, cls = '') {
          const b = document.getElementById('connBadge');
          b.textContent = text;
          b.className = 'badge ' + cls;
        }

        function saveToken() {
          localStorage.setItem('st_tok', document.getElementById('token').value.trim());
          restartLiveUpdates();
        }

        async function post(path, body) {
          try {
            const r = await fetch(path, { method: 'POST', headers: hdrs(), body: body !== undefined ? JSON.stringify(body) : undefined });
            if (r.status === 401) { setConn('Auth Required', 'err'); notify('Unauthorized — check Bearer token.'); return; }
            if (!r.ok) { notify('Action failed (' + r.status + ')'); return; }
            refreshOnce();
          } catch (e) { notify('Network error'); }
        }

        async function addMagnet() {
          const el = document.getElementById('magnet');
          const m = el.value.trim();
          if (!m) return;
          await post('/api/v1/magnets', { uri: m });
          el.value = '';
          notify('Magnet added');
        }

        async function uploadTorrent(input) {
          const file = input.files && input.files[0];
          if (!file) return;
          const buf = await file.arrayBuffer();
          const bytes = new Uint8Array(buf);
          let binary = '';
          for (let i = 0; i < bytes.length; i += 0x8000) {
            binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
          }
          await post('/api/v1/torrents/upload', { data: btoa(binary), filename: file.name });
          input.value = '';
          notify('Uploaded ' + file.name);
        }

        async function saveLimits() {
          const dl = Math.max(0, Math.round((Number(document.getElementById('dlLimit').value) || 0) * 1024));
          const ul = Math.max(0, Math.round((Number(document.getElementById('ulLimit').value) || 0) * 1024));
          await post('/api/v1/limits', { downloadLimitBytesPerSec: dl, uploadLimitBytesPerSec: ul });
          notify('Speed limits updated');
        }

        function applyPayload(d) {
          lastData = d;
          document.getElementById('speeds').textContent = '↓ ' + fmtRate(d.globalDownloadRate || 0) + ' • ↑ ' + fmtRate(d.globalUploadRate || 0);
          const tb = document.getElementById('turtleBtn');
          const turtle = !!d.turtleModeEnabled;
          tb.textContent = turtle ? 'Turtle On' : 'Turtle Off';
          tb.className = turtle ? 'active' : '';
          if (document.activeElement !== document.getElementById('dlLimit')) {
            document.getElementById('dlLimit').value = Math.round((d.globalDownloadLimitBytesPerSec || 0) / 1024);
          }
          if (document.activeElement !== document.getElementById('ulLimit')) {
            document.getElementById('ulLimit').value = Math.round((d.globalUploadLimitBytesPerSec || 0) / 1024);
          }
          render();
        }

        function matchesFilter(t, f) {
          if (f === 'all') return true;
          if (f === 'downloading') return t.state === 'downloading' || t.state === 'fetchingMetadata' || t.state === 'checking';
          if (f === 'completed') return t.state === 'completed' || (t.progress || 0) >= 1;
          return t.state === f;
        }

        function renderTabs() {
          const all = lastData.torrents || [];
          document.getElementById('tabs').innerHTML = FILTERS.map(f => {
            const count = all.filter(t => matchesFilter(t, f)).length;
            const label = f.charAt(0).toUpperCase() + f.slice(1);
            return `<button type="button" class="tab ${currentFilter === f ? 'selected' : ''}" data-filter="${f}">${label} (${count})</button>`;
          }).join('');
        }

        function render() {
          renderTabs();
          const q = document.getElementById('search').value.trim().toLowerCase();
          const items = (lastData.torrents || []).filter(t => {
            if (!matchesFilter(t, currentFilter)) return false;
            if (!q) return true;
            return (t.name || '').toLowerCase().includes(q)
              || (t.category || '').toLowerCase().includes(q)
              || (t.tags || []).some(tag => String(tag).toLowerCase().includes(q));
          });
          document.getElementById('list').innerHTML = items.map(t => {
            const pct = Math.min(100, Math.max(0, (Number(t.progress) || 0) * 100));
            const isPaused = t.state === 'paused';
            const barCls = t.state === 'error' ? 'bar err' : (pct >= 100 ? 'bar done' : 'bar');
            const eta = fmtETA(Number(t.etaSeconds));
            const tags = (Array.isArray(t.tags) ? t.tags : []).map(tag => `<span class="pill">${esc(tag)}</span>`).join('');
            return `<article class="glass card">
              <div class="card-head">
                <div style="min-width:200px;flex:1">
                  <div class="title">${esc(t.name)}</div>
                  <div class="muted" style="margin-top:4px">
                    <span class="pill">${esc(t.state)}</span>
                    <span class="pill">${esc(t.category || 'General')}</span>
                    ${tags}
                  </div>
                </div>
                <div class="row">
                  <button type="button" class="sm" data-act="${isPaused ? 'resume' : 'pause'}" data-id="${esc(t.id)}">${isPaused ? 'Resume' : 'Pause'}</button>
                  <button type="button" class="sm" data-act="recheck" data-id="${esc(t.id)}">Recheck</button>
                  <button type="button" class="sm" data-act="remove-keep" data-id="${esc(t.id)}">Remove</button>
                  <button type="button" class="sm danger" data-act="remove-del" data-id="${esc(t.id)}">Delete Files</button>
                </div>
              </div>
              <div class="${barCls}"><span style="width:${pct.toFixed(1)}%"></span></div>
              <div class="muted">
                ${pct.toFixed(1)}% • ${fmtSize(Number(t.verifiedBytes) || 0)} / ${fmtSize(Number(t.totalLength) || 0)}
                • ↓ ${fmtRate(Number(t.downloadRate) || 0)} • ↑ ${fmtRate(Number(t.uploadRate) || 0)}
                • ${Number(t.seeds) || 0} seeds / ${Number(t.peers) || 0} peers
                • ratio ${(Number(t.shareRatio) || 0).toFixed(2)}${eta ? ' • ETA ' + eta : ''}
              </div>
            </article>`;
          }).join('') || '<div class="glass card muted">No matching torrents.</div>';
        }

        document.getElementById('tabs').addEventListener('click', e => {
          const btn = e.target.closest('button[data-filter]');
          if (!btn) return;
          currentFilter = btn.dataset.filter;
          render();
        });

        document.getElementById('list').addEventListener('click', e => {
          const btn = e.target.closest('button[data-act]');
          if (!btn) return;
          const id = btn.dataset.id;
          const act = btn.dataset.act;
          if (act === 'pause' || act === 'resume' || act === 'recheck') {
            post('/api/v1/torrents/' + encodeURIComponent(id) + '/' + act);
          } else if (act === 'remove-keep') {
            post('/api/v1/torrents/' + encodeURIComponent(id) + '/remove', { deleteFiles: false });
          } else if (act === 'remove-del') {
            if (confirm('Delete torrent AND downloaded files from disk?')) {
              post('/api/v1/torrents/' + encodeURIComponent(id) + '/remove', { deleteFiles: true });
            }
          }
        });

        async function refreshOnce() {
          try {
            const r = await fetch('/api/v1/torrents', { headers: hdrs(false) });
            if (r.status === 401) {
              setConn('Auth Required', 'err');
              document.getElementById('list').innerHTML = '<div class="glass card muted">Enter your Bearer token above to view torrents.</div>';
              return false;
            }
            if (!r.ok) { setConn('Error ' + r.status, 'err'); return false; }
            applyPayload(await r.json());
            return true;
          } catch {
            setConn('Offline', 'err');
            return false;
          }
        }

        function startPollingFallback() {
          if (pollTimer) return;
          setConn('Polling 2s', '');
          refreshOnce();
          pollTimer = setInterval(refreshOnce, 2000);
        }

        function stopPolling() {
          if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
        }

        async function startSSE() {
          if (sseController) sseController.abort();
          sseController = new AbortController();
          try {
            const resp = await fetch('/api/v1/events', { headers: hdrs(false), signal: sseController.signal });
            if (resp.status === 401) {
              setConn('Auth Required', 'err');
              document.getElementById('list').innerHTML = '<div class="glass card muted">Enter your Bearer token above to view torrents.</div>';
              return;
            }
            if (!resp.ok || !resp.body) { startPollingFallback(); return; }
            stopPolling();
            setConn('SSE Live', 'live');
            const reader = resp.body.getReader();
            const decoder = new TextDecoder();
            let buf = '';
            while (true) {
              const { value, done } = await reader.read();
              if (done) break;
              buf += decoder.decode(value, { stream: true });
              const frames = buf.split('\\n\\n');
              buf = frames.pop() || '';
              for (const frame of frames) {
                const line = frame.split('\\n').find(l => l.startsWith('data:'));
                if (!line) continue;
                try { applyPayload(JSON.parse(line.slice(5).trim())); } catch {}
              }
            }
            startPollingFallback();
          } catch (e) {
            if (e && e.name === 'AbortError') return;
            startPollingFallback();
          }
        }

        function restartLiveUpdates() {
          stopPolling();
          if (sseController) sseController.abort();
          startSSE();
        }

        restartLiveUpdates();
      </script>
    </body>
    </html>
    """
}
