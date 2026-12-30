import Foundation
import Bencode

public enum FilePriority: Int, Sendable, Codable, Comparable, CaseIterable {
    case skip = 0
    case low = 1
    case normal = 2
    case high = 3

    public static func < (lhs: FilePriority, rhs: FilePriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .skip: "Skip"
        case .low: "Low"
        case .normal: "Normal"
        case .high: "High"
        }
    }
}

public struct TorrentFileInfo: Sendable, Equatable, Identifiable, Codable {
    public let id: Int
    /// Relative sanitized path components (for single-file torrents, `[name]`).
    public let pathComponents: [String]
    public let length: Int64
    /// Inclusive starting byte offset inside the logical contiguous torrent stream.
    public let offset: Int64

    public init(id: Int, pathComponents: [String], length: Int64, offset: Int64) {
        self.id = id
        self.pathComponents = pathComponents
        self.length = length
        self.offset = offset
    }

    public var relativePath: String {
        pathComponents.joined(separator: "/")
    }

    public var displayName: String {
        pathComponents.last ?? ""
    }

    public var endOffset: Int64 {
        offset + length
    }
}

public struct FileSlice: Sendable, Equatable {
    public let fileIndex: Int
    public let fileOffset: Int64
    public let length: Int
}

public enum TorrentMetadataError: Error, Sendable, Equatable, LocalizedError {
    case missingInfoDictionary
    case invalidField(String)
    case invalidPiecesLength
    case invalidFileLength
    case infoHashMismatch

    public var errorDescription: String? {
        switch self {
        case .missingInfoDictionary: "Torrent file is missing required 'info' dictionary."
        case .invalidField(let name): "Invalid or missing torrent field '\(name)'."
        case .invalidPiecesLength: "Torrent 'pieces' byte length must be a non-empty multiple of 20."
        case .invalidFileLength: "Torrent file length must be non-negative."
        case .infoHashMismatch: "Received metadata does not match expected info hash."
        }
    }
}

/// Immutable parsed BitTorrent v1 metainfo (`.torrent` file or resolved magnet metadata).
public struct TorrentMetadata: Sendable, Equatable {
    public let infoHash: InfoHash
    public let name: String
    public let pieceLength: Int
    public let pieceHashes: [Data]
    public let files: [TorrentFileInfo]
    public let totalLength: Int64
    public let isMultiFile: Bool
    public let isPrivate: Bool
    public let announce: URL?
    public let announceList: [[URL]]
    public let webSeeds: [URL]
    public let comment: String?
    public let createdBy: String?
    public let creationDate: Date?
    /// Exact raw bencoded `info` dictionary bytes (used for seeding `ut_metadata` and persistence).
    public let rawInfoBytes: Data

    public var pieceCount: Int {
        pieceHashes.count
    }

    public func lengthOfPiece(at index: Int) -> Int {
        precondition(index >= 0 && index < pieceCount)
        if index < pieceCount - 1 {
            return pieceLength
        }
        let remainder = totalLength - Int64(pieceCount - 1) * Int64(pieceLength)
        return Int(remainder)
    }

    public func byteOffsetOfPiece(at index: Int) -> Int64 {
        Int64(index) * Int64(pieceLength)
    }

    /// Returns the piece indices overlapping a given file.
    public func pieceRange(forFileAt index: Int) -> Range<Int> {
        let file = files[index]
        guard file.length > 0, pieceLength > 0 else { return 0..<0 }
        let start = Int(file.offset / Int64(pieceLength))
        let end = Int((file.endOffset - 1) / Int64(pieceLength)) + 1
        return start..<min(end, pieceCount)
    }

    /// Maps a byte range in the logical torrent stream to concrete file slices.
    public func fileSlices(offset: Int64, length: Int) -> [FileSlice] {
        guard length > 0 else { return [] }
        var slices: [FileSlice] = []
        var cursor = offset
        var remaining = Int64(length)

        for file in files {
            guard file.length > 0 else { continue }
            if file.endOffset <= cursor { continue }
            if file.offset >= cursor + remaining { break }

            let fileStart = max(0, cursor - file.offset)
            let available = file.length - fileStart
            let chunk = min(available, remaining)
            slices.append(FileSlice(fileIndex: file.id, fileOffset: fileStart, length: Int(chunk)))
            cursor += chunk
            remaining -= chunk
            if remaining == 0 { break }
        }
        return slices
    }

    /// Flattened unique list of all tracker URLs preserving tier order.
    public var allTrackers: [URL] {
        var result: [URL] = []
        for tier in announceList {
            for url in tier where !result.contains(url) {
                result.append(url)
            }
        }
        if let announce, !result.contains(announce) {
            result.insert(announce, at: 0)
        }
        return result
    }

    /// Decodes a full `.torrent` file while hashing the exact raw `info` slice.
    public static func decode(from data: Data) throws -> TorrentMetadata {
        let result = try BencodeDecoder().decodeWithMetadata(data)
        guard let infoRange = result.rawInfoRange,
              let infoDict = result.value["info"] else {
            throw TorrentMetadataError.missingInfoDictionary
        }

        let rawInfo = Data(data[infoRange])
        let infoHash = InfoHash.sha1(of: rawInfo)

        let announce = result.value["announce"]?.stringValue.flatMap(URL.init(string:))
        var announceList: [[URL]] = []
        if let tiers = result.value["announce-list"]?.listValue {
            for tierValue in tiers {
                guard let urls = tierValue.listValue else { continue }
                let parsed = urls.compactMap { $0.stringValue.flatMap(URL.init(string:)) }
                if !parsed.isEmpty { announceList.append(parsed) }
            }
        }
        if announceList.isEmpty, let announce {
            announceList = [[announce]]
        }

        var webSeeds: [URL] = []
        if let single = result.value["url-list"]?.stringValue, let url = URL(string: single) {
            webSeeds.append(url)
        } else if let list = result.value["url-list"]?.listValue {
            webSeeds = list.compactMap { $0.stringValue.flatMap(URL.init(string:)) }
        }

        let comment = result.value["comment"]?.stringValue
        let createdBy = result.value["created by"]?.stringValue
        let creationDate = result.value["creation date"]?.integerValue.map { Date(timeIntervalSince1970: TimeInterval($0)) }

        return try build(
            infoHash: infoHash,
            infoDict: infoDict,
            rawInfoBytes: rawInfo,
            announce: announce,
            announceList: announceList,
            webSeeds: webSeeds,
            comment: comment,
            createdBy: createdBy,
            creationDate: creationDate
        )
    }

    /// Builds metadata from raw `ut_metadata` `info` dictionary bytes (BEP 9) and verifies `expectedHash`.
    public static func decodeFromInfoBytes(
        _ rawInfo: Data,
        expectedHash: InfoHash,
        trackers: [URL] = [],
        webSeeds: [URL] = []
    ) throws -> TorrentMetadata {
        let computed = InfoHash.sha1(of: rawInfo)
        guard computed == expectedHash else {
            throw TorrentMetadataError.infoHashMismatch
        }
        let infoDict = try BencodeDecoder().decode(rawInfo)
        let tiers = trackers.isEmpty ? [] : [trackers]
        return try build(
            infoHash: computed,
            infoDict: infoDict,
            rawInfoBytes: rawInfo,
            announce: trackers.first,
            announceList: tiers,
            webSeeds: webSeeds,
            comment: nil,
            createdBy: nil,
            creationDate: nil
        )
    }

    /// Encodes a full `.torrent` file (for Fast-Resume storage and local test fixtures).
    public func encodeTorrentFile() -> Data {
        var root: [Data: BencodeValue] = [:]
        if let announce {
            root[Data("announce".utf8)] = .bytes(Data(announce.absoluteString.utf8))
        }
        if !announceList.isEmpty {
            let tiers = announceList.map { tier in
                BencodeValue.list(tier.map { .bytes(Data($0.absoluteString.utf8)) })
            }
            root[Data("announce-list".utf8)] = .list(tiers)
        }
        if let comment {
            root[Data("comment".utf8)] = .bytes(Data(comment.utf8))
        }
        if let createdBy {
            root[Data("created by".utf8)] = .bytes(Data(createdBy.utf8))
        }
        if let creationDate {
            root[Data("creation date".utf8)] = .integer(Int64(creationDate.timeIntervalSince1970))
        }
        if !webSeeds.isEmpty {
            root[Data("url-list".utf8)] = .list(webSeeds.map { .bytes(Data($0.absoluteString.utf8)) })
        }

        // Preserve exact rawInfoBytes verbatim by splicing sorted keys manually
        let encoder = BencodeEncoder()
        var out = Data()
        out.append(UInt8(ascii: "d"))
        let infoKey = Data("info".utf8)
        var allKeys = Array(root.keys)
        allKeys.append(infoKey)
        allKeys.sort { $0.lexicographicallyPrecedes($1) }

        for key in allKeys {
            out.append(contentsOf: String(key.count).utf8)
            out.append(UInt8(ascii: ":"))
            out.append(key)
            if key == infoKey {
                out.append(rawInfoBytes)
            } else if let value = root[key] {
                out.append(encoder.encode(value))
            }
        }
        out.append(UInt8(ascii: "e"))
        return out
    }

    private static func build(
        infoHash: InfoHash,
        infoDict: BencodeValue,
        rawInfoBytes: Data,
        announce: URL?,
        announceList: [[URL]],
        webSeeds: [URL],
        comment: String?,
        createdBy: String?,
        creationDate: Date?
    ) throws -> TorrentMetadata {
        guard let rawName = infoDict["name"]?.stringValue else {
            throw TorrentMetadataError.invalidField("info.name")
        }
        let safeName = try PathSanitizer.sanitizeSingleName(rawName)

        guard let pieceLength64 = infoDict["piece length"]?.integerValue,
              pieceLength64 > 0,
              pieceLength64 <= Int64(Int32.max) else {
            throw TorrentMetadataError.invalidField("info.piece length")
        }
        let pieceLength = Int(pieceLength64)

        guard let piecesData = infoDict["pieces"]?.dataValue,
              !piecesData.isEmpty,
              piecesData.count.isMultiple(of: 20) else {
            throw TorrentMetadataError.invalidPiecesLength
        }

        var hashes: [Data] = []
        hashes.reserveCapacity(piecesData.count / 20)
        var cursor = piecesData.startIndex
        while cursor < piecesData.endIndex {
            let end = piecesData.index(cursor, offsetBy: 20)
            hashes.append(Data(piecesData[cursor..<end]))
            cursor = end
        }

        let isPrivate = (infoDict["private"]?.integerValue ?? 0) == 1

        var files: [TorrentFileInfo] = []
        var totalLength: Int64 = 0
        let isMultiFile: Bool

        if let fileList = infoDict["files"]?.listValue {
            isMultiFile = true
            var seenPaths = Set<String>()
            for (idx, entry) in fileList.enumerated() {
                guard let len = entry["length"]?.integerValue, len >= 0 else {
                    throw TorrentMetadataError.invalidFileLength
                }
                guard let pathValues = entry["path"]?.listValue else {
                    throw TorrentMetadataError.invalidField("info.files[\(idx)].path")
                }
                let rawComponents = try pathValues.map { value -> String in
                    guard let s = value.stringValue else {
                        throw TorrentMetadataError.invalidField("info.files[\(idx)].path")
                    }
                    return s
                }
                let safeComponents = try PathSanitizer.sanitizeComponents(rawComponents)
                let relKey = safeComponents.joined(separator: "/")
                guard seenPaths.insert(relKey).inserted else {
                    throw TorrentMetadataError.invalidField("info.files[\(idx)].path (duplicate)")
                }
                let (nextTotal, overflow) = totalLength.addingReportingOverflow(len)
                guard !overflow else {
                    throw TorrentMetadataError.invalidFileLength
                }
                files.append(TorrentFileInfo(id: idx, pathComponents: safeComponents, length: len, offset: totalLength))
                totalLength = nextTotal
            }
        } else {
            isMultiFile = false
            guard let len = infoDict["length"]?.integerValue, len >= 0 else {
                throw TorrentMetadataError.invalidField("info.length")
            }
            files.append(TorrentFileInfo(id: 0, pathComponents: [safeName], length: len, offset: 0))
            totalLength = len
        }

        // Validate piece count matches totalLength without Int64 addition overflow
        let expectedPieces = totalLength == 0 ? 0 : Int((totalLength - 1) / Int64(pieceLength) + 1)
        if hashes.count != expectedPieces {
            throw TorrentMetadataError.invalidPiecesLength
        }

        return TorrentMetadata(
            infoHash: infoHash,
            name: safeName,
            pieceLength: pieceLength,
            pieceHashes: hashes,
            files: files,
            totalLength: totalLength,
            isMultiFile: isMultiFile,
            isPrivate: isPrivate,
            announce: announce,
            announceList: announceList,
            webSeeds: webSeeds,
            comment: comment,
            createdBy: createdBy,
            creationDate: creationDate,
            rawInfoBytes: rawInfoBytes
        )
    }
}
