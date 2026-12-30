import Foundation
import Testing
@testable import TorrentCore
@testable import TorrentEngine

@Suite("Roadmap A-G Engine Features")
struct RoadmapAGEngineTests {
    @Test("RAM write-coalescing cache, flush, mmap read, and APFS clonefile")
    func testPieceStoreCacheMmapAndClone() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-ag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let src = tmp.appendingPathComponent("source.bin")
        let payload = Data((0..<40_000).map { UInt8($0 % 251) })
        try payload.write(to: src)

        let meta = try TorrentCreator.create(from: src, options: TorrentCreateOptions(pieceLength: 16_384))
        let dstDir = tmp.appendingPathComponent("dl", isDirectory: true)
        let store = try PieceStore(metadata: meta, destinationDirectory: dstDir)
        await store.configureCache(limitBytes: 1024 * 1024, useMemoryMappedReads: true, applyQuarantine: false)
        try await store.prepareFiles()

        for i in 0..<meta.pieceCount {
            let start = meta.byteOffsetOfPiece(at: i)
            let len = meta.lengthOfPiece(at: i)
            let slice = payload.subdata(in: Int(start)..<Int(start + Int64(len)))
            try await store.writePieceData(pieceIndex: i, data: slice)
        }
        let statsBefore = await store.cacheStats()
        #expect(statsBefore.cachedPieces == meta.pieceCount)

        let readBack = try await store.readBlock(pieceIndex: 0, offset: 0, length: 16_384)
        #expect(readBack == payload.prefix(16_384))

        try await store.flushCache()
        let statsAfter = await store.cacheStats()
        #expect(statsAfter.cachedPieces == 0)

        let clonedURL = tmp.appendingPathComponent("cloned.bin")
        #expect(APFSClone.cloneItem(from: src, to: clonedURL))
        #expect(try Data(contentsOf: clonedURL) == payload)

        // Verify mmap read-only path returns identical bytes
        let mmapRead = try await store.readBlock(pieceIndex: 0, offset: 0, length: 16_384)
        #expect(mmapRead == payload.prefix(16_384))
        await store.closeAll()
    }

    @Test("Metalink v4 parser & Prowlarr/Jackett JSON parsing")
    func testMetalinkAndIndexerParsers() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
          <file name="ubuntu.iso">
            <size>1048576</size>
            <url priority="1">https://mirror1.example.org/ubuntu.iso</url>
            <url priority="2">http://mirror2.example.org/ubuntu.iso</url>
          </file>
        </metalink>
        """
        let files = MetalinkParser().parse(data: Data(xml.utf8))
        #expect(files.count == 1)
        #expect(files[0].name == "ubuntu.iso")
        #expect(files[0].mirrors.count == 2)

        let prowlarrJSON = """
        [{"guid":"1","title":"Ubuntu 24.04","indexer":"LinuxTracker","size":5000000,"seeders":42,"leechers":3,"magnetUrl":"magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"}]
        """
        let parsed = ProwlarrClient.parseProwlarrJSON(Data(prowlarrJSON.utf8))
        #expect(parsed.count == 1)
        #expect(parsed[0].seeders == 42)
    }

    @Test("Safe zip auto-extraction using native ditto")
    func testArchiveExtraction() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("swifttor-zip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let txt = tmp.appendingPathComponent("hello.txt")
        try Data("SwiftTor!".utf8).write(to: txt)
        let zip = tmp.appendingPathComponent("sample.zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-c", "-k", txt.path, zip.path]
        try proc.run()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let outDir = tmp.appendingPathComponent("extracted", isDirectory: true)
        let res = ArchiveExtractor.extract(archiveURL: zip, to: outDir)
        #expect(res.succeeded)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("hello.txt")) == Data("SwiftTor!".utf8))
    }

    @Test("Thermal monitor reports valid current level")
    func testThermalMonitor() {
        let level = ThermalLevel.current
        #expect(level.recommendedPeerScale > 0 && level.recommendedPeerScale <= 1.0)
    }
}
