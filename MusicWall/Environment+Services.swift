import SwiftUI

private struct UnimplementedArtworkProvider: ArtworkProvider {
    func artworkURL(for id: AlbumID, width: Int, height: Int) async -> URL? {
        preconditionFailure("artworkProvider not installed — set .environment(\\.artworkProvider, ...)")
    }
}

extension EnvironmentValues {
    @Entry var artworkProvider: any ArtworkProvider = UnimplementedArtworkProvider()
}
