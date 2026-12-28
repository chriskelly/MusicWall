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
        let task = Task { [weak self] in
            let image = await operation()
            await self?.finish(key)
            return image
        }
        inFlight[key] = task
        return await task.value
    }

    private func finish(_ key: URL) {
        inFlight.removeValue(forKey: key)
    }

    /// Number of callers currently awaiting another caller's in-flight task for `key`.
    func waiterCount(for key: URL) -> Int {
        waiters[key, default: 0]
    }
}

// FileManager is not Sendable; cache reads/writes use a dedicated directory synchronously.
struct ImageCache: @unchecked Sendable {
    private enum CachedImageLookup {
        case valid(UIImage)
        case missing
        case corrupt
    }

    private let artworkProvider: any ArtworkProvider
    private let session: any URLSessionDataProviding
    private let fileManager: FileManager
    private let cacheDirectory: URL
    private let coalescer: ArtworkRequestCoalescer

    static let sharedCoalescer = ArtworkRequestCoalescer()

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

    /// Returns the decoded cached or downloaded artwork image, or nil on failure.
    func loadImage(albumID: String, size: Int) async -> UIImage? {
        let localURL = cacheDirectory.appendingPathComponent(
            Self.cacheFilename(albumID: albumID, size: size)
        )
        return await coalescer.run(for: localURL) { [self] in
            await loadOrDownloadImage(albumID: albumID, size: size, to: localURL)
        }
    }

    /// Sole owner of cache reads, eviction, downloads, and writes for a destination URL.
    private func loadOrDownloadImage(albumID: String, size: Int, to localURL: URL) async -> UIImage? {
        switch cachedImage(at: localURL, maxPixelSize: size) {
        case .valid(let image):
            return image
        case .corrupt:
            try? fileManager.removeItem(at: localURL)
        case .missing:
            break
        }

        let id = AlbumID(rawValue: albumID)
        guard let artworkURL = await artworkProvider.artworkURL(for: id, width: size, height: size) else {
            return nil
        }

        do {
            let (data, response) = try await session.data(from: artworkURL)
            guard Self.isValidImageResponse(response),
                  let image = Self.decodeImage(from: data, maxPixelSize: size) else {
                return nil
            }
            do {
                try fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
                try data.write(to: localURL, options: .atomic)
            } catch {
                // A cache write failure must not hide a valid decoded image.
            }
            return image
        } catch {
            return nil
        }
    }

    private func cachedImage(at url: URL, maxPixelSize: Int) -> CachedImageLookup {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .corrupt
        }
        guard let image = Self.decodeImage(from: data, maxPixelSize: maxPixelSize) else {
            return .corrupt
        }
        return .valid(image)
    }

    private static func isValidImageResponse(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              http.mimeType?.lowercased().hasPrefix("image/") == true else {
            return false
        }
        return true
    }

    private static func decodeImage(from data: Data, maxPixelSize: Int) -> UIImage? {
        guard hasCompleteImageContainer(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let cgImage = thumbnailImage(from: source, maxPixelSize: maxPixelSize) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private static func thumbnailImage(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private static let jpegSOI = Data([0xFF, 0xD8])
    private static let pngIEND = Data("IEND".utf8)

    private static func hasCompleteImageContainer(_ data: Data) -> Bool {
        // Complete-container checks support PNG and JPEG; other image formats are rejected
        // rather than trusting ImageIO's status for truncated payloads.
        if data.starts(with: pngSignature) {
            return hasCompletePNGChunks(data)
        }
        if data.starts(with: jpegSOI) {
            return hasCompleteJPEG(data)
        }
        return false
    }

    private static func hasCompletePNGChunks(_ data: Data) -> Bool {
        let count = data.count
        let start = data.startIndex
        var offset = pngSignature.count
        while offset + 8 <= count {
            let lengthStart = start + offset
            let lengthEnd = lengthStart + 4
            let typeEnd = lengthStart + 8
            let length = data[lengthStart..<lengthEnd].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let type = data[lengthEnd..<typeEnd]
            let chunkEnd = offset + 8 + Int(length) + 4
            guard chunkEnd <= count else {
                return false
            }
            if type == pngIEND {
                return chunkEnd == count
            }
            offset = chunkEnd
        }
        return false
    }

    private static func hasCompleteJPEG(_ data: Data) -> Bool {
        let count = data.count
        guard count >= 4 else {
            return false
        }
        let start = data.startIndex
        func byte(at offset: Int) -> UInt8 {
            data[start + offset]
        }

        // Walk JPEG marker segments until EOI. Inside SOS scan data, FF 00 is byte stuffing
        // and FF D0...D7 are restart markers; other FF markers end the scan (offset rewinds to
        // the last FF so the outer loop can parse that marker).
        var offset = 2
        while offset < count {
            guard byte(at: offset) == 0xFF else {
                return false
            }
            var markerIndex = offset
            while markerIndex < count && byte(at: markerIndex) == 0xFF {
                markerIndex += 1
            }
            guard markerIndex < count else {
                return false
            }
            let marker = byte(at: markerIndex)
            offset = markerIndex + 1
            if marker == 0xD9 {
                return true
            }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) || marker == 0xD8 {
                continue
            }
            guard offset + 2 <= count else {
                return false
            }
            let segmentLength = (Int(byte(at: offset)) << 8) | Int(byte(at: offset + 1))
            guard segmentLength >= 2, offset + segmentLength <= count else {
                return false
            }
            offset += segmentLength
            if marker == 0xDA {
                while offset < count {
                    if byte(at: offset) != 0xFF {
                        offset += 1
                        continue
                    }
                    var next = offset + 1
                    while next < count && byte(at: next) == 0xFF {
                        next += 1
                    }
                    guard next < count else {
                        return false
                    }
                    let code = byte(at: next)
                    if code == 0x00 || (0xD0...0xD7).contains(code) {
                        offset = next + 1
                        continue
                    }
                    offset = next - 1
                    break
                }
                if offset >= count {
                    return false
                }
            }
        }
        return false
    }
}
