import SwiftUI

private struct UnimplementedPlaybackController: PlaybackController {
    func play(albumId: AlbumID) async throws {
        preconditionFailure("playback not installed")
    }

    func pause() {
        preconditionFailure("playback not installed")
    }
}

private struct UnimplementedArtworkProvider: ArtworkProvider {
    func artworkURL(for id: AlbumID, width: Int, height: Int) async -> URL? {
        preconditionFailure("artworkProvider not installed — set .environment(\\.artworkProvider, ...)")
    }
}

extension EnvironmentValues {
    @Entry var playback: any PlaybackController = UnimplementedPlaybackController()
    @Entry var artworkProvider: any ArtworkProvider = UnimplementedArtworkProvider()
}
