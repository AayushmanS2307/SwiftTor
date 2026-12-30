import Foundation
import TorrentCore

/// Abstraction boundary between the SwiftUI layer and the BitTorrent engine backend.
/// Currently backed by `PureSwiftTorrentEngine`; allows swapping in alternative engines cleanly.
public protocol TorrentEngineProtocol: Sendable {
    func start() async
    func stop() async
    func snapshotStream() -> AsyncStream<[TorrentSnapshot]>
    func currentSettings() async -> EngineSettings
    func updateSettings(_ settings: EngineSettings) async

    @discardableResult
    func addTorrent(metadata: TorrentMetadata, options: AddTorrentOptions) async throws -> InfoHash
    @discardableResult
    func addTorrentFile(at url: URL, options: AddTorrentOptions) async throws -> InfoHash
    @discardableResult
    func addMagnet(_ magnet: MagnetLink, options: AddTorrentOptions) async throws -> InfoHash

    func pause(id: InfoHash) async
    func resume(id: InfoHash) async
    func pauseAll() async
    func resumeAll() async
    func remove(id: InfoHash, deleteFiles: Bool) async
    func recheck(id: InfoHash) async
    func reannounce(id: InfoHash) async
    func setFilePriority(id: InfoHash, fileIndex: Int, priority: FilePriority) async
    func setStrategy(id: InfoHash, strategy: PieceSelectionStrategy) async
    func fileURL(id: InfoHash, fileIndex: Int) async -> URL?
    func connectPeer(id: InfoHash, endpoint: PeerEndpoint) async
}
