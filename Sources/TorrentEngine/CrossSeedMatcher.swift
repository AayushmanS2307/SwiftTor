import Foundation
import TorrentCore

public struct CrossSeedMatch: Sendable, Equatable, Identifiable {
    public var id: String { "\(sourceTorrentID.hexString)->\(targetInfoHash.hexString)" }
    public let sourceTorrentID: InfoHash
    public let sourceName: String
    public let targetInfoHash: InfoHash
    public let matchedFiles: [(sourceURL: URL, targetRelativePath: [String], length: Int64)]
    public let totalBytesSaved: Int64

    public static func == (lhs: CrossSeedMatch, rhs: CrossSeedMatch) -> Bool {
        lhs.id == rhs.id && lhs.totalBytesSaved == rhs.totalBytesSaved
    }
}

/// Zero-space `cross-seed` matcher: finds existing completed files across your library whose
/// filename + exact byte length match a target torrent, and attaches them via APFS `clonefile`
/// (copy-on-write, zero additional disk blocks on the same APFS volume).
public enum CrossSeedMatcher {
    public static func findMatch(
        for target: TorrentMetadata,
        in existingTorrents: [TorrentSnapshot]
    ) -> CrossSeedMatch? {
        let fm = FileManager.default

        for candidate in existingTorrents where candidate.progress >= 0.999 && candidate.id != target.infoHash {
            // Index candidate files by (lowercase basename, exact byte length)
            var index: [String: URL] = [:]
            let baseDir: URL
            if candidate.isMultiFile {
                guard let safeCandidate = try? PathSanitizer.sanitizeSingleName(candidate.name) else { continue }
                baseDir = candidate.destinationURL.appendingPathComponent(safeCandidate, isDirectory: true)
            } else {
                baseDir = candidate.destinationURL
            }
            for file in candidate.files where file.progress >= 0.999 {
                guard let url = try? PathSanitizer.safeURL(for: file.pathComponents, under: baseDir) else { continue }
                if fm.fileExists(atPath: url.path) {
                    let key = "\(file.displayName.lowercased())|\(file.length)"
                    index[key] = url
                }
            }

            var matched: [(sourceURL: URL, targetRelativePath: [String], length: Int64)] = []
            var savedBytes: Int64 = 0
            for file in target.files {
                let key = "\(file.displayName.lowercased())|\(file.length)"
                if let src = index[key] {
                    matched.append((src, file.pathComponents, file.length))
                    savedBytes += file.length
                }
            }

            if !matched.isEmpty && matched.count == target.files.count {
                return CrossSeedMatch(
                    sourceTorrentID: candidate.id,
                    sourceName: candidate.name,
                    targetInfoHash: target.infoHash,
                    matchedFiles: matched,
                    totalBytesSaved: savedBytes
                )
            }
        }
        return nil
    }

    /// Clones matched files into `destinationDirectory` using APFS copy-on-write (`clonefile`).
    /// Returns the number of files cloned with zero extra disk usage.
    @discardableResult
    public static func materializeClones(
        match: CrossSeedMatch,
        metadata: TorrentMetadata,
        destinationDirectory: URL
    ) -> Int {
        let targetRoot: URL
        if metadata.isMultiFile {
            guard let safeName = try? PathSanitizer.sanitizeSingleName(metadata.name) else { return 0 }
            targetRoot = destinationDirectory.appendingPathComponent(safeName, isDirectory: true)
        } else {
            targetRoot = destinationDirectory
        }
        var cloned = 0
        for item in match.matchedFiles {
            guard let dst = try? PathSanitizer.safeURL(for: item.targetRelativePath, under: targetRoot) else {
                continue
            }
            if APFSClone.cloneItem(from: item.sourceURL, to: dst) {
                cloned += 1
            } else if (try? FileManager.default.linkItem(at: item.sourceURL, to: dst)) != nil {
                cloned += 1
            }
        }
        return cloned
    }
}
