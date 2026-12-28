import Foundation
@testable import MusicWall

final class MockArtworkProvider: ArtworkProvider, @unchecked Sendable {
    var artworkURLHandler: ((AlbumID, Int, Int) async -> URL?)?

    private let lock = NSLock()
    private var recordedArtworkURLCalls: [(AlbumID, Int, Int)] = []

    /// Concurrent artwork loads record calls from multiple tasks, so recording is
    /// lock-protected. Handlers are set before requests start and not mutated while running.
    var artworkURLCalls: [(AlbumID, Int, Int)] {
        lock.withLock { recordedArtworkURLCalls }
    }

    func artworkURL(for id: AlbumID, width: Int, height: Int) async -> URL? {
        lock.withLock { recordedArtworkURLCalls.append((id, width, height)) }
        if let artworkURLHandler { return await artworkURLHandler(id, width, height) }
        return nil
    }
}
