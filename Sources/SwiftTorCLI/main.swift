import Foundation
import Dispatch
import Darwin
import TorrentCore
import TorrentEngine

@main
struct SwiftTorCLI {
    private static let maxTorrentBytes: Int64 = 64 * 1024 * 1024

    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let command = args.first else {
            printUsage(to: stdout)
            return
        }

        switch command {
        case "-h", "--help", "help":
            printUsage(to: stdout)

        case "inspect":
            if args.count == 2 && isHelpFlag(args[1]) {
                printUsage(to: stdout)
                return
            }
            guard args.count == 2 else {
                fputs("Error: 'inspect' requires exactly one .torrent file path.\n\n", stderr)
                printUsage(to: stderr)
                exit(1)
            }
            runInspect(path: args[1])

        case "magnet":
            if args.count == 2 && isHelpFlag(args[1]) {
                printUsage(to: stdout)
                return
            }
            guard args.count == 2 else {
                fputs("Error: 'magnet' requires exactly one magnet URI argument.\n\n", stderr)
                printUsage(to: stderr)
                exit(1)
            }
            runMagnet(uri: args[1])

        case "daemon":
            if args.count == 2 && isHelpFlag(args[1]) {
                printUsage(to: stdout)
                return
            }
            guard args.count <= 3 else {
                fputs("Error: 'daemon' accepts at most [port] [bearer-token].\n\n", stderr)
                printUsage(to: stderr)
                exit(1)
            }
            let port: UInt16
            if args.count >= 2 {
                guard let parsed = UInt16(args[1]), parsed > 0 else {
                    fputs("Error: Invalid port '\(args[1])'. Expected an integer between 1 and 65535.\n", stderr)
                    exit(1)
                }
                port = parsed
            } else {
                port = 8089
            }

            let cliToken: String?
            if args.count >= 3 {
                fputs("Warning: passing a bearer token via CLI arguments exposes it to local process listings; prefer SWIFTTOR_REST_TOKEN.\n", stderr)
                cliToken = args[2]
            } else if let envToken = ProcessInfo.processInfo.environment["SWIFTTOR_REST_TOKEN"], !envToken.isEmpty {
                cliToken = envToken
            } else {
                cliToken = nil
            }
            await runDaemon(port: port, tokenOverride: cliToken)

        default:
            fputs("Error: Unknown command '\(command)'.\n\n", stderr)
            printUsage(to: stderr)
            exit(1)
        }
    }

    private static func isHelpFlag(_ arg: String) -> Bool {
        arg == "-h" || arg == "--help"
    }

    private static func runInspect(path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        do {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            if values.isDirectory == true {
                fputs("Error: Path is a directory, expected a .torrent file: \(url.path)\n", stderr)
                exit(1)
            }
            if let fileSize = values.fileSize, Int64(fileSize) > maxTorrentBytes {
                fputs("Error: Torrent file exceeds 64 MiB limit (\(ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file))).\n", stderr)
                exit(1)
            }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard Int64(data.count) <= maxTorrentBytes else {
                fputs("Error: Torrent file exceeds 64 MiB limit.\n", stderr)
                exit(1)
            }
            let meta = try TorrentMetadata.decode(from: data)
            print("Name:         \(meta.name)")
            print("Info Hash:    \(meta.infoHash.hexString)")
            print("Total Size:   \(ByteCountFormatter.string(fromByteCount: meta.totalLength, countStyle: .file))")
            print("Piece Length: \(ByteCountFormatter.string(fromByteCount: Int64(meta.pieceLength), countStyle: .binary)) (\(meta.pieceCount) pieces)")
            print("Private:      \(meta.isPrivate ? "Yes (BEP 27)" : "No")")
            if let createdBy = meta.createdBy, !createdBy.isEmpty {
                print("Created By:   \(createdBy)")
            }
            if let comment = meta.comment, !comment.isEmpty {
                print("Comment:      \(comment)")
            }
            print("Trackers:     \(meta.allTrackers.count)")
            for tr in meta.allTrackers {
                print("  - \(tr.absoluteString)")
            }
            if !meta.webSeeds.isEmpty {
                print("Web Seeds:    \(meta.webSeeds.count)")
                for ws in meta.webSeeds {
                    print("  - \(ws.absoluteString)")
                }
            }
            print("Files:        \(meta.files.count)")
            for file in meta.files.prefix(25) {
                print("  - \(file.relativePath) (\(ByteCountFormatter.string(fromByteCount: file.length, countStyle: .file)))")
            }
            if meta.files.count > 25 {
                print("  … and \(meta.files.count - 25) more")
            }
        } catch {
            fputs("Error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func runMagnet(uri: String) {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let mag = MagnetLink(urlString: trimmed) else {
            fputs("Error: Invalid magnet link.\n", stderr)
            exit(1)
        }
        print("Info Hash: \(mag.infoHash.hexString)")
        print("Name:      \(mag.displayName ?? "(unknown)")")
        if let xl = mag.exactLength, xl >= 0 {
            print("Length:    \(ByteCountFormatter.string(fromByteCount: xl, countStyle: .file))")
        }
        if let selected = mag.selectedFileIndices, !selected.isEmpty {
            let list = selected.sorted().map(String.init).joined(separator: ",")
            print("Select:    files [\(list)] (BEP 53)")
        }
        print("Trackers:  \(mag.trackers.count)")
        for tr in mag.trackers {
            print("  - \(tr.absoluteString)")
        }
        if !mag.webSeeds.isEmpty {
            print("Web Seeds: \(mag.webSeeds.count)")
            for ws in mag.webSeeds {
                print("  - \(ws.absoluteString)")
            }
        }
    }

    private static func runDaemon(port: UInt16, tokenOverride: String?) async {
        // Install signal handlers before starting engine so SIGINT/SIGTERM always shut down cleanly.
        let (signalStream, signalContinuation) = AsyncStream<Int32>.makeStream()
        let sigint = makeSignalSource(SIGINT, continuation: signalContinuation)
        let sigterm = makeSignalSource(SIGTERM, continuation: signalContinuation)
        defer {
            sigint.cancel()
            sigterm.cancel()
            signal(SIGINT, SIG_DFL)
            signal(SIGTERM, SIG_DFL)
        }

        let engine = PureSwiftTorrentEngine()
        // Start first so persisted settings and sessions load before applying CLI overrides.
        await engine.start()
        let originalSettings = await engine.currentSettings()
        var settings = originalSettings
        settings.enableRestAPI = true
        settings.restAPIPort = port
        if let tokenOverride {
            settings.restAPIToken = tokenOverride
        }
        if settings != originalSettings {
            await engine.updateSettings(settings)
        }

        let scheme = settings.restUseTLS ? "https" : "http"
        let effectiveToken = settings.restAPIToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let lanActive = settings.allowRESTLANAccess && !effectiveToken.isEmpty
        if settings.allowRESTLANAccess && effectiveToken.isEmpty {
            fputs("Warning: LAN access is enabled without a Bearer token; REST API remains bound to 127.0.0.1.\n", stderr)
            fflush(stderr)
        }
        let bindHost = lanActive ? "0.0.0.0" : "127.0.0.1"
        print("SwiftTor daemon running on \(scheme)://\(bindHost):\(port) (REST v1 + qBittorrent v2 + Transmission RPC). Press Ctrl+C to stop.")
        fflush(stdout)

        var receivedSignal: Int32 = SIGTERM
        for await sig in signalStream {
            receivedSignal = sig
            break
        }

        let sigName = receivedSignal == SIGINT ? "SIGINT" : "SIGTERM"
        print("\nReceived \(sigName); shutting down cleanly...")
        fflush(stdout)
        if settings != originalSettings {
            await engine.updateSettings(originalSettings)
        }
        await engine.stop()
        print("SwiftTor daemon stopped.")
    }

    private static func makeSignalSource(
        _ sig: Int32,
        continuation: AsyncStream<Int32>.Continuation
    ) -> DispatchSourceSignal {
        signal(sig, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: sig, queue: .global(qos: .userInitiated))
        source.setEventHandler {
            continuation.yield(sig)
            continuation.finish()
        }
        source.resume()
        return source
    }

    static func printUsage(to stream: UnsafeMutablePointer<FILE>) {
        let text = """
        swifttor-cli — SwiftTor headless utility & thin-client daemon
        Usage:
          swifttor-cli inspect <file.torrent>
          swifttor-cli magnet  "<magnet:?xt=urn:btih:...>"
          swifttor-cli daemon  [port=8089] [bearer-token]

        Environment:
          SWIFTTOR_REST_TOKEN   Bearer token override for daemon mode (preferred over CLI arg)

        """
        fputs(text, stream)
    }
}
