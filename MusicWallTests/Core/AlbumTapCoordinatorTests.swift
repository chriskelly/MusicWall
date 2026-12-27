import Foundation
import Testing
@testable import MusicWall

@Suite struct AlbumTapCoordinatorTests {
    @Test func deselectPausesAndClearsSelection() async throws {
        let playback = MockPlaybackController()
        let albumID = AlbumID(rawValue: "album-1")

        let selected = try await AlbumTapCoordinator.handleTap(
            albumID: albumID,
            selectedID: albumID,
            playback: playback
        )

        #expect(playback.pauseCallCount == 1)
        #expect(playback.playCalls.isEmpty)
        #expect(selected == nil)
    }

    @Test func newSelectionPlaysAlbum() async throws {
        let playback = MockPlaybackController()
        let albumID = AlbumID(rawValue: "album-2")

        let selected = try await AlbumTapCoordinator.handleTap(
            albumID: albumID,
            selectedID: nil,
            playback: playback
        )

        #expect(playback.playCalls == [albumID])
        #expect(selected == albumID)
    }

    @Test func playbackFailurePropagatesWithoutPausing() async {
        let playback = MockPlaybackController()
        playback.playHandler = { _ in throw PlaybackError.albumNotFound }
        let albumID = AlbumID(rawValue: "album-3")

        await #expect(throws: PlaybackError.albumNotFound) {
            _ = try await AlbumTapCoordinator.handleTap(
                albumID: albumID,
                selectedID: AlbumID(rawValue: "album-other"),
                playback: playback
            )
        }
        #expect(playback.playCalls == [albumID])
        #expect(playback.pauseCallCount == 0)
    }
}
