import Foundation
import CryptoKit
import Bencode

public enum TorrentCreatorError: Error, Sendable, LocalizedError {
    case emptyInput
    case unreadableFile(URL)

    public var errorDescription: String? {
        switch self {
        case .emptyInput: "No files found to create torrent."
        case .unreadableFile(let url): "Could not read '\(url.lastPathComponent)'."
        }
    }
}

public struct TorrentCreateOptions: Sendable {
    public var trackers: [URL]
    public var webSeeds: [URL]
    public var comment: String?
    public var isPrivate: Bool
    /// `nil` automatically selects a balanced piece length targeting ~1,000–2,000 pieces.
    public var pieceLength: Int?
    public var createdBy: String

    public init(
        trackers: [URL] = [],
        webSeeds: [URL] = [],
        comment: String? = nil,
        isPrivate: Bool = false,
        pieceLength: Int? = nil,
        createdBy: String = PeerID.clientName
    ) {
        self.trackers = trackers
        self.webSeeds = webSeeds
        self.comment = comment
        self.isPrivate = isPrivate
        self.pieceLength = pieceLength
        self.createdBy = createdBy
    }
}

/// Built-in `.torrent` creator supporting single files, nested directories, auto piece sizing,
/// private flag (BEP 27), multi-tier trackers (BEP 12), and WebSeeds (BEP 19).
public enum TorrentCreator {
    public static func recommendedPieceLength(for totalBytes: Int64) -> Int {
        let kb = 1024
        let mb = 1024 * kb
        switch totalBytes {
        case ..<Int64(16 * mb): return 16 * kb
        case ..<Int64(64 * mb): return 32 * kb
        case ..<Int64(256 * mb): return 128 * kb
        case ..<Int64(1 * 1024 * mb): return 256 * kb
        case ..<Int64(4 * 1024 * mb): return 1 * mb
        case ..<Int64(16 * 1024 * mb): return 2 * mb
        case ..<Int64(64 * 1024 * mb): return 8 * mb
        case ..<Int64(256 * 1024 * mb): return 16 * mb
        case ..<Int64(1024 * 1024 * mb): return 32 * mb
        case ..<Int64(4 * 1024 * 1024 * mb): return 64 * mb
        default: return 128 * mb
        }
    }

    public static func create(
        from sourceURL: URL,
        options: TorrentCreateOptions = TorrentCreateOptions()
    ) throws -> TorrentMetadata {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw TorrentCreatorError.unreadableFile(sourceURL)
        }

        let collected: [(url: URL, components: [String], length: Int64)]
        if isDir.boolValue {
            collected = try collectDirectoryFiles(root: sourceURL)
        } else {
            let attrs = try fm.attributesOfItem(atPath: sourceURL.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            collected = [(sourceURL, [sourceURL.lastPathComponent], size)]
        }

        guard !collected.isEmpty else {
            throw TorrentCreatorError.emptyInput
        }

        let totalBytes = collected.reduce(Int64(0)) { $0 + $1.length }
        let pieceLength = options.pieceLength ?? recommendedPieceLength(for: totalBytes)

        // Stream-hash all files across piece boundaries with constant 256 KiB RAM (no full-piece buffer allocation)
        var piecesData = Data()
        let readChunkSize = min(pieceLength, 262_144)
        var hasher = Insecure.SHA1()
        var bytesInPiece = 0

        for entry in collected {
            let handle = try FileHandle(forReadingFrom: entry.url)
            defer { try? handle.close() }
            while true {
                let remaining = min(readChunkSize, pieceLength - bytesInPiece)
                guard let chunk = try handle.read(upToCount: remaining), !chunk.isEmpty else { break }
                hasher.update(data: chunk)
                bytesInPiece += chunk.count
                if bytesInPiece == pieceLength {
                    piecesData.append(contentsOf: hasher.finalize())
                    hasher = Insecure.SHA1()
                    bytesInPiece = 0
                }
            }
        }
        if bytesInPiece > 0 {
            piecesData.append(contentsOf: hasher.finalize())
        }

        var info: [Data: BencodeValue] = [
            Data("name".utf8): .bytes(Data(sourceURL.lastPathComponent.utf8)),
            Data("piece length".utf8): .integer(Int64(pieceLength)),
            Data("pieces".utf8): .bytes(piecesData)
        ]
        if options.isPrivate {
            info[Data("private".utf8)] = .integer(1)
        }
        if isDir.boolValue {
            let fileDicts: [BencodeValue] = collected.map { entry in
                .dictionary([
                    Data("length".utf8): .integer(entry.length),
                    Data("path".utf8): .list(entry.components.map { .bytes(Data($0.utf8)) })
                ])
            }
            info[Data("files".utf8)] = .list(fileDicts)
        } else {
            info[Data("length".utf8)] = .integer(collected[0].length)
        }

        var root: [Data: BencodeValue] = [
            Data("created by".utf8): .bytes(Data(options.createdBy.utf8)),
            Data("creation date".utf8): .integer(Int64(Date().timeIntervalSince1970)),
            Data("info".utf8): .dictionary(info)
        ]
        if let firstTracker = options.trackers.first {
            root[Data("announce".utf8)] = .bytes(Data(firstTracker.absoluteString.utf8))
        }
        if options.trackers.count > 1 {
            root[Data("announce-list".utf8)] = .list(
                options.trackers.map { .list([.bytes(Data($0.absoluteString.utf8))]) }
            )
        }
        if !options.webSeeds.isEmpty {
            root[Data("url-list".utf8)] = .list(options.webSeeds.map { .bytes(Data($0.absoluteString.utf8)) })
        }
        if let comment = options.comment, !comment.isEmpty {
            root[Data("comment".utf8)] = .bytes(Data(comment.utf8))
        }

        let encoded = BencodeEncoder().encode(.dictionary(root))
        return try TorrentMetadata.decode(from: encoded)
    }

    private static func collectDirectoryFiles(root: URL) throws -> [(url: URL, components: [String], length: Int64)] {
        let fm = FileManager.default
        let stdRoot = root.standardizedFileURL
        guard let enumerator = fm.enumerator(
            at: stdRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw TorrentCreatorError.unreadableFile(root)
        }

        var files: [(url: URL, components: [String], length: Int64)] = []
        let basePrefix = stdRoot.path.hasSuffix("/") ? stdRoot.path : stdRoot.path + "/"

        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { continue }
            let stdPath = fileURL.standardizedFileURL.path
            guard stdPath.hasPrefix(basePrefix) else { continue }
            let relative = String(stdPath.dropFirst(basePrefix.count))
            let comps = relative.split(separator: "/").map(String.init)
            guard !comps.isEmpty else { continue }
            files.append((fileURL, comps, Int64(values.fileSize ?? 0)))
        }
        return files.sorted { $0.components.joined(separator: "/") < $1.components.joined(separator: "/") }
    }
}
