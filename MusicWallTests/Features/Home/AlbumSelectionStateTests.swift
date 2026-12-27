import Testing
@testable import MusicWall

@Suite(.timeLimit(.minutes(1)))
struct AlbumSelectionStateTests {
    @Test @MainActor
    func success_selectsAlbum() async {
        let playback = MockPlaybackController()
        let selection = AlbumSelectionState()
        var failures: [any Error] = []
        let albumID = AlbumID(rawValue: "album-1")

        await selection.handleTap(
            albumID: albumID,
            playback: playback,
            onFailure: { failures.append($0) }
        )

        #expect(selection.selectedAlbumID == albumID)
        #expect(failures.isEmpty)
        #expect(playback.playCalls == [albumID])
    }

    @Test @MainActor
    func deselect_tappingSelectedAlbumPausesAndClearsSelection() async {
        let playback = MockPlaybackController()
        let selection = AlbumSelectionState()
        var failures: [any Error] = []
        let albumID = AlbumID(rawValue: "album-1")

        await selection.handleTap(
            albumID: albumID,
            playback: playback,
            onFailure: { failures.append($0) }
        )
        await selection.handleTap(
            albumID: albumID,
            playback: playback,
            onFailure: { failures.append($0) }
        )

        #expect(selection.selectedAlbumID == nil)
        #expect(playback.pauseCallCount == 1)
        #expect(playback.playCalls == [albumID])
        #expect(failures.isEmpty)
    }

    @Test @MainActor
    func failure_preservesSelectionAndReportsError() async {
        let playback = MockPlaybackController()
        let selection = AlbumSelectionState()
        var failures: [any Error] = []
        let firstAlbumID = AlbumID(rawValue: "album-1")
        let secondAlbumID = AlbumID(rawValue: "album-2")

        await selection.handleTap(
            albumID: firstAlbumID,
            playback: playback,
            onFailure: { failures.append($0) }
        )
        playback.playHandler = { _ in throw PlaybackError.playbackFailed("offline") }

        await selection.handleTap(
            albumID: secondAlbumID,
            playback: playback,
            onFailure: { failures.append($0) }
        )

        #expect(selection.selectedAlbumID == firstAlbumID)
        #expect(failures.count == 1)
        #expect(failures.first as? PlaybackError == .playbackFailed("offline"))
    }

    @Test @MainActor
    func failure_withoutSelectionReportsError() async {
        let playback = MockPlaybackController()
        playback.playHandler = { _ in throw PlaybackError.albumNotFound }
        let selection = AlbumSelectionState()
        var failures: [any Error] = []

        await selection.handleTap(
            albumID: AlbumID(rawValue: "album-1"),
            playback: playback,
            onFailure: { failures.append($0) }
        )

        #expect(selection.selectedAlbumID == nil)
        #expect(failures.count == 1)
        #expect(failures.first as? PlaybackError == .albumNotFound)
    }

    @Test @MainActor
    func sameAlbumTapWhilePlayInFlight_isIgnored() async {
        let playback = SuspendedPlayback()
        let selection = AlbumSelectionState()
        var failures: [any Error] = []
        let albumID = AlbumID(rawValue: "album-1")

        let firstTap = Task {
            await selection.handleTap(
                albumID: albumID,
                playback: playback,
                onFailure: { failures.append($0) }
            )
        }
        await playback.waitUntilStarted(albumID)
        let secondTap = Task {
            await selection.handleTap(
                albumID: albumID,
                playback: playback,
                onFailure: { failures.append($0) }
            )
        }
        await secondTap.value

        var playCalls = await playback.playCalls
        #expect(playCalls == [albumID])
        #expect(playback.pauseCallCount == 0)

        await playback.succeed(albumID)
        await firstTap.value

        playCalls = await playback.playCalls
        #expect(selection.selectedAlbumID == albumID)
        #expect(failures.isEmpty)
        #expect(playCalls == [albumID])
        #expect(playback.pauseCallCount == 0)
    }

    @Test @MainActor
    func tapWhileAnotherPlayInFlight_isDropped() async {
        let playback = SuspendedPlayback()
        let selection = AlbumSelectionState()
        var failures: [any Error] = []
        let firstID = AlbumID(rawValue: "album-1")
        let secondID = AlbumID(rawValue: "album-2")

        let firstTap = Task {
            await selection.handleTap(
                albumID: firstID,
                playback: playback,
                onFailure: { failures.append($0) }
            )
        }
        await playback.waitUntilStarted(firstID)
        let droppedTap = Task {
            await selection.handleTap(
                albumID: secondID,
                playback: playback,
                onFailure: { failures.append($0) }
            )
        }
        await droppedTap.value

        var playCalls = await playback.playCalls
        #expect(selection.selectedAlbumID == nil)
        #expect(playCalls == [firstID])

        await playback.succeed(firstID)
        await firstTap.value
        #expect(selection.selectedAlbumID == firstID)

        let nextTap = Task {
            await selection.handleTap(
                albumID: secondID,
                playback: playback,
                onFailure: { failures.append($0) }
            )
        }
        await playback.waitUntilStarted(secondID)
        await playback.succeed(secondID)
        await nextTap.value

        playCalls = await playback.playCalls
        #expect(selection.selectedAlbumID == secondID)
        #expect(failures.isEmpty)
        #expect(playCalls == [firstID, secondID])
    }

    @Test @MainActor
    func failure_releasesInFlightGuardForNextTap() async {
        let playback = SuspendedPlayback()
        let selection = AlbumSelectionState()
        var failures: [any Error] = []
        let firstID = AlbumID(rawValue: "album-1")
        let secondID = AlbumID(rawValue: "album-2")

        let firstTap = Task {
            await selection.handleTap(
                albumID: firstID,
                playback: playback,
                onFailure: { failures.append($0) }
            )
        }
        await playback.waitUntilStarted(firstID)
        await playback.fail(firstID, with: PlaybackError.playbackFailed("offline"))
        await firstTap.value

        #expect(selection.selectedAlbumID == nil)
        #expect(failures.count == 1)

        let secondTap = Task {
            await selection.handleTap(
                albumID: secondID,
                playback: playback,
                onFailure: { failures.append($0) }
            )
        }
        await playback.waitUntilStarted(secondID)
        await playback.succeed(secondID)
        await secondTap.value

        let playCalls = await playback.playCalls
        #expect(selection.selectedAlbumID == secondID)
        #expect(failures.count == 1)
        #expect(playCalls == [firstID, secondID])
    }
}
