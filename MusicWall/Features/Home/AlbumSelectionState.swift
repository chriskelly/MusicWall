import Observation

@MainActor
@Observable
final class AlbumSelectionState {
    private(set) var selectedAlbumID: AlbumID?
    @ObservationIgnored private var isTapInFlight = false

    func handleTap(
        albumID: AlbumID,
        playback: any PlaybackController,
        onFailure: @MainActor (any Error) -> Void
    ) async {
        // Ignore taps while a play is in flight so player side effects and selection stay ordered.
        guard !isTapInFlight else { return }
        isTapInFlight = true
        defer { isTapInFlight = false }
        do {
            selectedAlbumID = try await AlbumTapCoordinator.handleTap(
                albumID: albumID,
                selectedID: selectedAlbumID,
                playback: playback
            )
        } catch {
            onFailure(error)
        }
    }
}
