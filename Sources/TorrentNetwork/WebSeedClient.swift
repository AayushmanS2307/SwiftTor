import Foundation
import TorrentCore

/// BEP 19 HTTP/HTTPS WebSeed client supporting byte-range piece downloads from mirror servers.
public struct WebSeedClient: Sendable {
    private let session: URLSession

    public init(timeout: TimeInterval = 20) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        self.session = URLSession(configuration: config)
    }

    public func fetchPiece(
        metadata: TorrentMetadata,
        pieceIndex: Int,
        webSeedBaseURL: URL
    ) async throws -> Data {
        let pieceLen = metadata.lengthOfPiece(at: pieceIndex)
        let logicalOffset = metadata.byteOffsetOfPiece(at: pieceIndex)
        let slices = metadata.fileSlices(offset: logicalOffset, length: pieceLen)
        var assembled = Data(capacity: pieceLen)

        for slice in slices {
            let file = metadata.files[slice.fileIndex]
            let targetURL: URL
            if metadata.isMultiFile {
                var u = webSeedBaseURL
                for comp in file.pathComponents {
                    u.appendPathComponent(comp)
                }
                targetURL = u
            } else if webSeedBaseURL.absoluteString.hasSuffix("/") {
                targetURL = webSeedBaseURL.appendingPathComponent(file.displayName)
            } else {
                targetURL = webSeedBaseURL
            }

            var req = URLRequest(url: targetURL)
            let endByte = slice.fileOffset + Int64(slice.length) - 1
            req.setValue("bytes=\(slice.fileOffset)-\(endByte)", forHTTPHeaderField: "Range")

            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, (http.statusCode == 206 || http.statusCode == 200) else {
                throw URLError(.badServerResponse)
            }
            if http.statusCode == 200 && slice.fileOffset == 0 {
                assembled.append(data.prefix(slice.length))
            } else {
                assembled.append(data)
            }
        }
        return assembled
    }
}
