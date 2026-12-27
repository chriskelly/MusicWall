import Foundation

enum AlbumTapCoordinator {
    static func handleTap(
        albumID: AlbumID,
        selectedID: AlbumID?,
        playback: any PlaybackController
    ) async throws -> AlbumID? {
        if selectedID == albumID {
            playback.pause()
            return nil
        } else {
            try await playback.play(albumId: albumID)
            return albumID
        }
    }
}
