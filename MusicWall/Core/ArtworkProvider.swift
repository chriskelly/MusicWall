import Foundation

protocol ArtworkProvider: Sendable {
    /// Returns a URL serving artwork encoded as a complete PNG or JPEG image, or nil when unavailable.
    func artworkURL(for id: AlbumID, width: Int, height: Int) async -> URL?
}
