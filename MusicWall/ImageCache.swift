//
//  ImageCache.swift
//  MusicWall
//

import CryptoKit
import Foundation
import ImageIO
import UIKit

actor ArtworkRequestCoalescer {
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private var waiters: [URL: Int] = [:]

    func run(for key: URL, operation: @escaping @Sendable () async -> UIImage?) async -> UIImage? {
        if let existing = inFlight[key] {
            waiters[key, default: 0] += 1
            let image = await existing.value
            let remaining = (waiters[key] ?? 1) - 1
            waiters[key] = remaining > 0 ? remaining : nil
            return image
        }
        let task = Task { await operation() }
        inFlight[key] = task
        let image = await task.value
        inFlight.removeValue(forKey: key)
        return image
    }

    /// Number of callers currently awaiting another caller's in-flight task for `key`.
    func waiterCount(for key: URL) -> Int {
        waiters[key, default: 0]
    }
}

// FileManager is not Sendable; cache reads/writes use a dedicated directory synchronously.
struct ImageCache: @unchecked Sendable {
    private let artworkProvider: any ArtworkProvider
    private let session: any URLSessionDataProviding
    private let fileManager: FileManager
    private let cacheDirectory: URL
    private let coalescer: ArtworkRequestCoalescer

    private static let sharedCoalescer = ArtworkRequestCoalescer()

    init(
        artworkProvider: any ArtworkProvider,
        session: any URLSessionDataProviding = URLSession.shared,
        fileManager: FileManager = .default,
        cacheDirectory: URL? = nil,
        coalescer: ArtworkRequestCoalescer? = nil
    ) {
        self.artworkProvider = artworkProvider
        self.session = session
        self.fileManager = fileManager
        self.cacheDirectory = cacheDirectory
            ?? fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        self.coalescer = coalescer ?? Self.sharedCoalescer
    }

    /// Opaque, collision-resistant cache filename derived from the album ID and size.
    static func cacheFilename(albumID: String, size: Int) -> String {
        let digest = SHA256.hash(data: Data("\(albumID)_\(size)".utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "\(hex).img"
    }

    /// Returns a validated local cache file URL, or nil on failure.
    /// Never returns a remote URL; evicts corrupt cache files and coalesces concurrent loads.
    func getArtwork(albumID: String, size: Int) async -> URL? {
        await resolveArtwork(albumID: albumID, size: size)?.url
    }

    /// Returns the decoded cached or downloaded artwork image, or nil on failure.
    func loadImage(albumID: String, size: Int) async -> UIImage? {
        await resolveArtwork(albumID: albumID, size: size)?.image
    }

    private func resolveArtwork(albumID: String, size: Int) async -> (url: URL, image: UIImage)? {
        let localURL = cacheDirectory.appendingPathComponent(
            Self.cacheFilename(albumID: albumID, size: size)
        )
        let image = await coalescer.run(for: localURL) { [self] in
            await loadOrDownloadImage(albumID: albumID, size: size, to: localURL)
        }
        return image.map { (localURL, $0) }
    }

    /// Sole owner of cache reads, eviction, downloads, and writes for a destination URL.
    private func loadOrDownloadImage(albumID: String, size: Int, to localURL: URL) async -> UIImage? {
        if let cached = cachedImage(at: localURL) {
            return cached
        }
        try? fileManager.removeItem(at: localURL)

        let id = AlbumID(rawValue: albumID)
        guard let artworkURL = await artworkProvider.artworkURL(for: id, width: size, height: size) else {
            return nil
        }

        do {
            let (data, response) = try await session.data(from: artworkURL)
            guard Self.isValidImageResponse(response),
                  let image = Self.decodeImage(from: data) else {
                return nil
            }
            try data.write(to: localURL, options: .atomic)
            return image
        } catch {
            return nil
        }
    }

    private func cachedImage(at url: URL) -> UIImage? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return Self.decodeImage(from: data)
    }

    private static func isValidImageResponse(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased(),
              contentType.hasPrefix("image/") else {
            return false
        }
        return true
    }

    private static func decodeImage(from data: Data) -> UIImage? {
        guard hasCompleteImageContainer(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private static let jpegSOI = Data([0xFF, 0xD8])
    private static let jpegEOI = Data([0xFF, 0xD9])
    private static let pngIEND = Data("IEND".utf8)

    private static func hasCompleteImageContainer(_ data: Data) -> Bool {
        if data.starts(with: pngSignature) {
            return hasCompletePNGChunks(data)
        }
        if data.starts(with: jpegSOI) {
            return data.count >= 4 && Data(data.suffix(2)) == jpegEOI
        }
        return true
    }

    private static func hasCompletePNGChunks(_ data: Data) -> Bool {
        var index = pngSignature.count
        while index + 8 <= data.count {
            let lengthBytes = data[index..<(index + 4)]
            let length = lengthBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let type = data[(index + 4)..<(index + 8)]
            let chunkEnd = index + 8 + Int(length) + 4
            guard chunkEnd <= data.count else {
                return false
            }
            if type == pngIEND {
                return chunkEnd == data.count
            }
            index = chunkEnd
        }
        return false
    }
}
