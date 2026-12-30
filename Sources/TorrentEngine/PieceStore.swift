import Foundation
import CryptoKit
import Darwin
import TorrentCore

// MARK: - APFS Copy-on-Write (`clonefile`) Utility

public enum APFSClone {
    /// Clones a file or directory using APFS copy-on-write (`clonefile`), occupying zero
    /// additional disk blocks on the same APFS volume. Returns `false` if unsupported or cross-volume.
    @discardableResult
    public static func cloneItem(from source: URL, to destination: URL) -> Bool {
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            return false
        }
        return source.path.withCString { src in
            destination.path.withCString { dst in
                clonefile(src, dst, 0) == 0
            }
        }
    }
}

public enum PieceStoreError: Error, Sendable, LocalizedError {
    case fileOpenFailed(String, Int32)
    case ioFailed(String, Int32)
    case diskFull(String)
    case invalidPieceIndex(Int)

    public var errorDescription: String? {
        switch self {
        case .fileOpenFailed(let path, let code): "Failed to open '\(path)' (errno \(code))."
        case .ioFailed(let path, let code): "Disk I/O error on '\(path)' (errno \(code))."
        case .diskFull(let path): "Disk full while writing '\(path)'. Free up space and resume."
        case .invalidPieceIndex(let idx): "Piece index out of range: \(idx)."
        }
    }
}

/// Actor managing positional disk I/O (`pread`/`pwrite`), sparse allocation,
/// path-sanitized multi-file mapping, and hardware-accelerated SHA-1 verification.
public actor PieceStore {
    public let metadata: TorrentMetadata
    public let destinationDirectory: URL
    private let baseDirectory: URL
    private var fileDescriptors: [Int: Int32] = [:]
    private var fileURLs: [Int: URL] = [:]
    private struct PendingPiece {
        var data: Data
        var receivedOffsets: Set<Int>
        var lastTouched: UInt64
    }

    private struct CacheEntry {
        var data: Data
        var prev: Int?
        var next: Int?
    }

    private var pendingPieces: [Int: PendingPiece] = [:]
    private var pendingSeq: UInt64 = 0
    private let maxBufferedPieces = 32

    // Intelligent RAM disk write-coalescing cache (BitComet-inspired) with O(1) LRU eviction
    private var diskCache: [Int: CacheEntry] = [:]
    private var lruHead: Int?
    private var lruTail: Int?
    private var diskCacheBytes: Int = 0
    public var diskCacheLimitBytes: Int = 0 // 0 = direct flush
    public var useMemoryMappedReads: Bool = false
    public var keepUnwantedInFolder: String? = nil
    public var applyQuarantine: Bool = false

    public struct CacheStats: Sendable, Equatable {
        public let cachedPieces: Int
        public let cachedBytes: Int
        public let limitBytes: Int
    }

    public init(
        metadata: TorrentMetadata,
        destinationDirectory: URL,
        keepUnwantedInFolder: String? = nil,
        filePriorities: [FilePriority]? = nil
    ) throws {
        self.metadata = metadata
        self.destinationDirectory = destinationDirectory
        self.keepUnwantedInFolder = keepUnwantedInFolder
        if metadata.isMultiFile {
            let safeFolder = try PathSanitizer.sanitizeSingleName(metadata.name)
            self.baseDirectory = destinationDirectory.appendingPathComponent(safeFolder, isDirectory: true)
        } else {
            self.baseDirectory = destinationDirectory
        }

        // Pre-validate every file URL against destination root before touching disk
        var resolved: [Int: URL] = [:]
        for file in metadata.files {
            if let unwanted = keepUnwantedInFolder,
               !unwanted.isEmpty,
               let priorities = filePriorities,
               file.id < priorities.count,
               priorities[file.id] == .skip {
                let unwantedRoot = baseDirectory.appendingPathComponent(unwanted, isDirectory: true)
                resolved[file.id] = try PathSanitizer.safeURL(for: file.pathComponents, under: unwantedRoot)
            } else {
                resolved[file.id] = try PathSanitizer.safeURL(for: file.pathComponents, under: self.baseDirectory)
            }
        }
        self.fileURLs = resolved
    }

    public func configureCache(limitBytes: Int, useMemoryMappedReads: Bool, applyQuarantine: Bool) {
        self.diskCacheLimitBytes = max(0, limitBytes)
        self.useMemoryMappedReads = useMemoryMappedReads
        self.applyQuarantine = applyQuarantine
    }

    public func cacheStats() -> CacheStats {
        CacheStats(cachedPieces: diskCache.count, cachedBytes: diskCacheBytes, limitBytes: diskCacheLimitBytes)
    }

    /// Flushes all coalesced dirty pieces in RAM to disk in piece-index order.
    public func flushCache() throws {
        let sortedKeys = diskCache.keys.sorted()
        for key in sortedKeys {
            guard let entry = diskCache[key] else { continue }
            try writePieceDataDirect(pieceIndex: key, data: entry.data)
            lruUnlink(key)
            diskCache.removeValue(forKey: key)
            diskCacheBytes = max(0, diskCacheBytes - entry.data.count)
        }
        if diskCache.isEmpty {
            lruHead = nil
            lruTail = nil
            diskCacheBytes = 0
        }
    }

    deinit {
        for fd in fileDescriptors.values where fd >= 0 {
            Darwin.close(fd)
        }
    }

    public static func availableDiskSpace(at directory: URL) -> Int64? {
        let fm = FileManager.default
        let target = fm.fileExists(atPath: directory.path) ? directory : directory.deletingLastPathComponent()
        guard let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else {
            return nil
        }
        if let important = values.volumeAvailableCapacityForImportantUsage {
            return important
        }
        return values.volumeAvailableCapacity.map(Int64.init)
    }

    /// Creates destination directories and sparse file descriptors without blocking on
    /// reported free space (supports selective downloads and APFS purgeable/sparse volumes).
    /// Genuine out-of-space conditions are handled gracefully on write (`ENOSPC`).
    public func prepareFiles(checkDiskSpace: Bool = false) throws {
        _ = checkDiskSpace
        let fm = FileManager.default
        try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)

        for file in metadata.files {
            guard let url = fileURLs[file.id] else { continue }
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = try openOrCreateFile(url: url, expectedLength: file.length)
            fileDescriptors[file.id] = fd
        }
    }

    /// Writes a 16 KiB block into the in-memory piece assembly buffer.
    /// Returns `true` when verified & flushed to disk, `false` if incomplete, throws on hash mismatch?
    /// Actually returns `.incomplete`, `.verified`, or `.corrupt`.
    public enum BlockWriteResult: Sendable, Equatable {
        case incomplete
        case verified
        case corrupt
    }

    public func writeBlock(pieceIndex: Int, offset: Int, data: Data) throws -> BlockWriteResult {
        guard pieceIndex >= 0 && pieceIndex < metadata.pieceCount else {
            throw PieceStoreError.invalidPieceIndex(pieceIndex)
        }
        let expectedLen = metadata.lengthOfPiece(at: pieceIndex)
        guard offset >= 0, offset <= expectedLen, data.count <= expectedLen - offset else {
            return .corrupt
        }

        // Remove from dictionary before mutating so CoW refcount stays 1 (no full-piece copy per 16 KiB block).
        pendingSeq &+= 1
        var pending: PendingPiece
        if let existing = pendingPieces.removeValue(forKey: pieceIndex) {
            pending = existing
        } else {
            if pendingPieces.count >= maxBufferedPieces,
               let victim = pendingPieces.min(by: { lhs, rhs in
                   if lhs.value.receivedOffsets.count != rhs.value.receivedOffsets.count {
                       return lhs.value.receivedOffsets.count < rhs.value.receivedOffsets.count
                   }
                   return lhs.value.lastTouched < rhs.value.lastTouched
               })?.key {
                pendingPieces.removeValue(forKey: victim)
            }
            pending = PendingPiece(data: Data(count: expectedLen), receivedOffsets: [], lastTouched: pendingSeq)
        }

        pending.data.replaceSubrange(offset..<(offset + data.count), with: data)
        pending.receivedOffsets.insert(offset)
        pending.lastTouched = pendingSeq

        // Check if every 16 KiB block of the piece has been received
        let blockSize = PeerProtocolConstants.standardBlockSize
        let expectedBlocks = (expectedLen + blockSize - 1) / blockSize
        if pending.receivedOffsets.count < expectedBlocks {
            pendingPieces[pieceIndex] = pending
            return .incomplete
        }

        // Verify exact SHA-1 digest via CryptoKit
        let digest = Data(Insecure.SHA1.hash(data: pending.data))
        guard digest == metadata.pieceHashes[pieceIndex] else {
            return .corrupt
        }

        // Flush verified piece to disk
        try writePieceData(pieceIndex: pieceIndex, data: pending.data)
        return .verified
    }

    /// Computes BEP 52 SHA-256 Merkle root for a specific file on disk by streaming 16 KiB blocks.
    public func verifyFileMerkleRoot(fileIndex: Int, expectedRoot: Data) throws -> Bool {
        guard let url = fileURLs[fileIndex] else { return false }
        return try MerkleTreeV2.fileRoot(fileURL: url) == expectedRoot
    }

    /// Moves all underlying files/folder to a new destination directory, preferring
    /// zero-extra-space APFS `clonefile` + unlink when requested.
    public func moveStorage(to newDestinationDirectory: URL, preferAPFSClone: Bool = true) throws -> URL {
        try? flushCache()
        closeAll()
        let fm = FileManager.default
        try fm.createDirectory(at: newDestinationDirectory, withIntermediateDirectories: true)
        if metadata.isMultiFile {
            let safeName = try PathSanitizer.sanitizeSingleName(metadata.name)
            let newBase = newDestinationDirectory.appendingPathComponent(safeName, isDirectory: true)
            if fm.fileExists(atPath: baseDirectory.path), baseDirectory.standardizedFileURL != newBase.standardizedFileURL {
                if fm.fileExists(atPath: newBase.path) {
                    try fm.removeItem(at: newBase)
                }
                if preferAPFSClone && APFSClone.cloneItem(from: baseDirectory, to: newBase) {
                    try? fm.removeItem(at: baseDirectory)
                } else {
                    try fm.moveItem(at: baseDirectory, to: newBase)
                }
            }
            return newBase
        } else {
            let safeName = try PathSanitizer.sanitizeSingleName(metadata.name)
            let newFile = newDestinationDirectory.appendingPathComponent(safeName, isDirectory: false)
            if let oldFile = fileURLs[0], fm.fileExists(atPath: oldFile.path), oldFile.standardizedFileURL != newFile.standardizedFileURL {
                if fm.fileExists(atPath: newFile.path) {
                    try fm.removeItem(at: newFile)
                }
                if preferAPFSClone && APFSClone.cloneItem(from: oldFile, to: newFile) {
                    try? fm.removeItem(at: oldFile)
                } else {
                    try fm.moveItem(at: oldFile, to: newFile)
                }
            }
            return newFile
        }
    }

    public func discardPending(pieceIndex: Int) {
        pendingPieces.removeValue(forKey: pieceIndex)
    }

    public func readBlock(pieceIndex: Int, offset: Int, length: Int) throws -> Data {
        guard pieceIndex >= 0 && pieceIndex < metadata.pieceCount else {
            throw PieceStoreError.invalidPieceIndex(pieceIndex)
        }
        let pieceLen = metadata.lengthOfPiece(at: pieceIndex)
        guard offset >= 0, length > 0, offset <= pieceLen, length <= pieceLen - offset else {
            return Data()
        }

        let logicalOffset = metadata.byteOffsetOfPiece(at: pieceIndex) + Int64(offset)
        let slices = metadata.fileSlices(offset: logicalOffset, length: length)
        if let entry = diskCache[pieceIndex], offset + length <= entry.data.count {
            return entry.data.subdata(in: offset..<(offset + length))
        }
        var out = Data(count: length)
        var cursor = 0

        for slice in slices {
            let fd = try ensureOpen(fileIndex: slice.fileIndex)
            // Use mmap only for larger reads (>= 256 KiB); pread avoids page-table/TLB churn on 16 KiB blocks.
            if useMemoryMappedReads, slice.length >= 262_144,
               let mapped = Self.readWithMmap(fd: fd, offset: slice.fileOffset, length: slice.length) {
                out.replaceSubrange(cursor..<(cursor + slice.length), with: mapped)
                cursor += slice.length
                continue
            }
            var totalRead = 0
            while totalRead < slice.length {
                let n = out.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.pread(
                        fd,
                        base.advanced(by: cursor + totalRead),
                        slice.length - totalRead,
                        slice.fileOffset + Int64(totalRead)
                    )
                }
                if n <= 0 {
                    throw PieceStoreError.ioFailed(fileURLs[slice.fileIndex]?.path ?? "", errno)
                }
                totalRead += n
            }
            cursor += slice.length
        }
        return out
    }

    private static func readWithMmap(fd: Int32, offset: Int64, length: Int) -> Data? {
        guard offset >= 0, length > 0 else { return Data() }
        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, offset <= st.st_size, Int64(length) <= st.st_size - offset else { return nil }
        let pageSize = Int64(getpagesize())
        let alignedOffset = (offset / pageSize) * pageSize
        let delta = Int(offset - alignedOffset)
        let mapLen = delta + length
        guard let ptr = Darwin.mmap(nil, mapLen, PROT_READ, MAP_PRIVATE, fd, alignedOffset),
              ptr != MAP_FAILED else { return nil }
        defer { _ = Darwin.munmap(ptr, mapLen) }
        return Data(bytes: ptr.advanced(by: delta), count: length)
    }

    public func verifyAllPieces(onProgress: (@Sendable (Int, Int) -> Void)? = nil) -> Bitfield {
        var bitfield = Bitfield(count: metadata.pieceCount)
        let fm = FileManager.default
        var openFDs: [Int: Int32] = [:]
        openFDs.reserveCapacity(fileURLs.count)
        for (idx, url) in fileURLs where fm.fileExists(atPath: url.path) {
            if let fd = try? ensureOpen(fileIndex: idx) {
                openFDs[idx] = fd
            }
        }

        struct VerifyJob: Sendable {
            let pieceIndex: Int
            let length: Int
            let slices: [(fd: Int32, fileOffset: Int64, length: Int)]
            let expected: Data
        }

        var jobs: [VerifyJob] = []
        jobs.reserveCapacity(metadata.pieceCount)
        var maxLen = 0
        for i in 0..<metadata.pieceCount {
            let len = metadata.lengthOfPiece(at: i)
            let logicalOffset = metadata.byteOffsetOfPiece(at: i)
            let rawSlices = metadata.fileSlices(offset: logicalOffset, length: len)
            var resolved: [(fd: Int32, fileOffset: Int64, length: Int)] = []
            resolved.reserveCapacity(rawSlices.count)
            var allExist = true
            for slice in rawSlices {
                guard let fd = openFDs[slice.fileIndex] else {
                    allExist = false
                    break
                }
                resolved.append((fd, slice.fileOffset, slice.length))
            }
            if allExist {
                jobs.append(VerifyJob(pieceIndex: i, length: len, slices: resolved, expected: metadata.pieceHashes[i]))
                if len > maxLen { maxLen = len }
            }
        }

        if jobs.count >= 8 {
            final class ResultFlags: @unchecked Sendable {
                var flags: [UInt8]
                init(count: Int) { self.flags = [UInt8](repeating: 0, count: count) }
            }
            let results = ResultFlags(count: jobs.count)
            let workers = max(1, min(ProcessInfo.processInfo.activeProcessorCount, jobs.count))
            let jobsSnapshot = jobs
            let bufSize = maxLen
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                var scratch = [UInt8](repeating: 0, count: bufSize)
                var jobIdx = worker
                while jobIdx < jobsSnapshot.count {
                    let job = jobsSnapshot[jobIdx]
                    var cursor = 0
                    var readOK = true
                    for slice in job.slices {
                        var totalRead = 0
                        while totalRead < slice.length {
                            let n = scratch.withUnsafeMutableBytes { raw -> Int in
                                Darwin.pread(
                                    slice.fd,
                                    raw.baseAddress!.advanced(by: cursor + totalRead),
                                    slice.length - totalRead,
                                    slice.fileOffset + Int64(totalRead)
                                )
                            }
                            if n <= 0 {
                                readOK = false
                                break
                            }
                            totalRead += n
                        }
                        if !readOK { break }
                        cursor += slice.length
                    }
                    if readOK {
                        let matches = scratch.withUnsafeBytes { raw -> Bool in
                            guard job.length <= raw.count else { return false }
                            let digest = Insecure.SHA1.hash(data: UnsafeRawBufferPointer(start: raw.baseAddress, count: job.length))
                            return job.expected.withUnsafeBytes { exp in
                                guard exp.count == Insecure.SHA1.byteCount,
                                      let expBase = exp.baseAddress else { return false }
                                return digest.withUnsafeBytes { d in
                                    guard let dBase = d.baseAddress else { return false }
                                    return memcmp(dBase, expBase, Insecure.SHA1.byteCount) == 0
                                }
                            }
                        }
                        if matches { results.flags[jobIdx] = 1 }
                    }
                    jobIdx += workers
                }
            }
            for (idx, job) in jobs.enumerated() where results.flags[idx] == 1 {
                bitfield.set(job.pieceIndex, true)
            }
            onProgress?(metadata.pieceCount, metadata.pieceCount)
        } else {
            var scratch = [UInt8](repeating: 0, count: maxLen)
            for (idx, job) in jobs.enumerated() {
                var cursor = 0
                var readOK = true
                for slice in job.slices {
                    var totalRead = 0
                    while totalRead < slice.length {
                        let n = scratch.withUnsafeMutableBytes { raw -> Int in
                            Darwin.pread(
                                slice.fd,
                                raw.baseAddress!.advanced(by: cursor + totalRead),
                                slice.length - totalRead,
                                slice.fileOffset + Int64(totalRead)
                            )
                        }
                        if n <= 0 {
                            readOK = false
                            break
                        }
                        totalRead += n
                    }
                    if !readOK { break }
                    cursor += slice.length
                }
                if readOK {
                    let matches = scratch.withUnsafeBytes { raw -> Bool in
                        guard job.length <= raw.count else { return false }
                        let digest = Insecure.SHA1.hash(data: UnsafeRawBufferPointer(start: raw.baseAddress, count: job.length))
                        return job.expected.withUnsafeBytes { exp in
                            guard exp.count == Insecure.SHA1.byteCount,
                                  let expBase = exp.baseAddress else { return false }
                            return digest.withUnsafeBytes { d in
                                guard let dBase = d.baseAddress else { return false }
                                return memcmp(dBase, expBase, Insecure.SHA1.byteCount) == 0
                            }
                        }
                    }
                    if matches { bitfield.set(job.pieceIndex, true) }
                }
                if idx % 16 == 0 || idx == jobs.count - 1 {
                    onProgress?(idx + 1, metadata.pieceCount)
                }
            }
            if jobs.isEmpty {
                onProgress?(metadata.pieceCount, metadata.pieceCount)
            }
        }
        return bitfield
    }

    private func lruUnlink(_ key: Int) {
        guard let node = diskCache[key] else { return }
        if let prev = node.prev {
            diskCache[prev]?.next = node.next
        } else if lruHead == key {
            lruHead = node.next
        }
        if let next = node.next {
            diskCache[next]?.prev = node.prev
        } else if lruTail == key {
            lruTail = node.prev
        }
        diskCache[key]?.prev = nil
        diskCache[key]?.next = nil
    }

    private func lruAppendTail(_ key: Int) {
        if let tail = lruTail {
            diskCache[tail]?.next = key
            diskCache[key]?.prev = tail
            diskCache[key]?.next = nil
            lruTail = key
        } else {
            diskCache[key]?.prev = nil
            diskCache[key]?.next = nil
            lruHead = key
            lruTail = key
        }
    }

    public func writePieceData(pieceIndex: Int, data: Data) throws {
        if diskCacheLimitBytes > 0 && data.count <= diskCacheLimitBytes {
            if let existing = diskCache[pieceIndex] {
                diskCacheBytes -= existing.data.count
                lruUnlink(pieceIndex)
                diskCache[pieceIndex] = CacheEntry(data: data, prev: nil, next: nil)
            } else {
                diskCache[pieceIndex] = CacheEntry(data: data, prev: nil, next: nil)
            }
            lruAppendTail(pieceIndex)
            diskCacheBytes += data.count
            while diskCacheBytes > diskCacheLimitBytes, let oldest = lruHead, let candidate = diskCache[oldest] {
                try writePieceDataDirect(pieceIndex: oldest, data: candidate.data)
                lruUnlink(oldest)
                diskCache.removeValue(forKey: oldest)
                diskCacheBytes = max(0, diskCacheBytes - candidate.data.count)
            }
            return
        }
        try writePieceDataDirect(pieceIndex: pieceIndex, data: data)
    }

    private func writePieceDataDirect(pieceIndex: Int, data: Data) throws {
        let logicalOffset = metadata.byteOffsetOfPiece(at: pieceIndex)
        let slices = metadata.fileSlices(offset: logicalOffset, length: data.count)
        var cursor = 0

        for slice in slices {
            let fd = try ensureOpen(fileIndex: slice.fileIndex)
            let start = data.index(data.startIndex, offsetBy: cursor)
            let end = data.index(start, offsetBy: slice.length)
            var written = 0
            try data[start..<end].withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                while written < slice.length {
                    let n = Darwin.pwrite(fd, base.advanced(by: written), slice.length - written, slice.fileOffset + Int64(written))
                    if n <= 0 {
                        let code = errno
                        let path = fileURLs[slice.fileIndex]?.path ?? ""
                        if code == ENOSPC {
                            throw PieceStoreError.diskFull(path)
                        }
                        throw PieceStoreError.ioFailed(path, code)
                    }
                    written += n
                }
            }
            cursor += slice.length
        }
    }

    /// Applies `com.apple.quarantine` across completed files if configured.
    public func quarantineAllFilesIfEnabled() {
        guard applyQuarantine else { return }
        for url in fileURLs.values {
            QuarantineHelper.apply(to: url)
        }
    }

    /// Deletes files permanently or moves them safely to the macOS Trash.
    public func deleteFiles(moveToTrash: Bool = false) {
        diskCache.removeAll()
        lruHead = nil
        lruTail = nil
        diskCacheBytes = 0
        closeAll()
        let fm = FileManager.default
        let target: URL? = metadata.isMultiFile ? baseDirectory : fileURLs[0]
        guard let target, fm.fileExists(atPath: target.path) else { return }
        if moveToTrash {
            do {
                try fm.trashItem(at: target, resultingItemURL: nil)
                return
            } catch {
                // Fall back only if Trash is unavailable on this volume
            }
        }
        try? fm.removeItem(at: target)
    }

    public func closeAll() {
        try? flushCache()
        for fd in fileDescriptors.values where fd >= 0 {
            Darwin.close(fd)
        }
        fileDescriptors.removeAll()
    }

    public func fileURL(for index: Int) -> URL? {
        fileURLs[index]
    }

    private func ensureOpen(fileIndex: Int) throws -> Int32 {
        if let fd = fileDescriptors[fileIndex], fd >= 0 {
            return fd
        }
        guard let url = fileURLs[fileIndex] else {
            throw PieceStoreError.fileOpenFailed("unknown", ENOENT)
        }
        let file = metadata.files[fileIndex]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = try openOrCreateFile(url: url, expectedLength: file.length)
        fileDescriptors[fileIndex] = fd
        return fd
    }

    private func openOrCreateFile(url: URL, expectedLength: Int64) throws -> Int32 {
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else {
            throw PieceStoreError.fileOpenFailed(url.path, errno)
        }
        // Sparse sizing on APFS: only extend if smaller than expectedLength
        var st = stat()
        if Darwin.fstat(fd, &st) == 0 && st.st_size < expectedLength {
            _ = Darwin.ftruncate(fd, expectedLength)
        }
        return fd
    }
}
