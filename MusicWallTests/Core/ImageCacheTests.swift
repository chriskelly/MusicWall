import Foundation
import Testing
import UIKit
@testable import MusicWall

@Suite struct ImageCacheTests {
    private static let validPNGData = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    )!
    private static let validJPEGData = UIImage(data: validPNGData)!.jpegData(compressionQuality: 0.8)!
    private static let corruptImageData = Data([0xFF, 0xD8, 0xFF])

    private func makeTempCacheDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func cachedFile(in cacheDir: URL, albumID: String, size: Int) -> URL {
        cacheDir.appendingPathComponent(ImageCache.cacheFilename(albumID: albumID, size: size))
    }

    private static func makeHTTPResponse(
        url: URL,
        statusCode: Int = 200,
        contentType: String? = "image/png"
    ) -> HTTPURLResponse {
        var headers: [String: String] = [:]
        if let contentType {
            headers["Content-Type"] = contentType
        }
        return HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: nil, headerFields: headers)!
    }

    private func makeCache(
        artworkProvider: MockArtworkProvider = MockArtworkProvider(),
        session: MockURLSession = MockURLSession(),
        cacheDirectory: URL,
        coalescer: ArtworkRequestCoalescer? = nil
    ) -> ImageCache {
        ImageCache(
            artworkProvider: artworkProvider,
            session: session,
            fileManager: .default,
            cacheDirectory: cacheDirectory,
            coalescer: coalescer
        )
    }

    private func waitForWaiter(on coalescer: ArtworkRequestCoalescer, key: URL) async -> Bool {
        for _ in 0..<200 {
            if await coalescer.waiterCount(for: key) == 1 {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test func cacheHitDecodesLocalImageWithoutCallingProviderOrSession() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let albumID = "album-1"
        let size = 100
        let cachedFile = Self.cachedFile(in: cacheDir, albumID: albumID, size: size)
        try Self.validPNGData.write(to: cachedFile)

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: albumID, size: size)

        #expect(image != nil)
        let savedData = try Data(contentsOf: cachedFile)
        #expect(savedData == Self.validPNGData)
        #expect(provider.artworkURLCalls.isEmpty)
        #expect(session.dataCalls.isEmpty)
    }

    @Test func cacheMissDownloadsValidatedImageAndWritesFile() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, width, height in
            #expect(width == 100)
            #expect(height == 100)
            return remoteURL
        }
        let session = MockURLSession()
        session.dataHandler = { url in
            #expect(url == remoteURL)
            return (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL))
        }

        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-2", size: 100)

        let expectedLocal = Self.cachedFile(in: cacheDir, albumID: "album-2", size: 100)
        let savedData = try Data(contentsOf: expectedLocal)
        #expect(image != nil)
        #expect(savedData == Self.validPNGData)
        #expect(provider.artworkURLCalls.count == 1)
        #expect(session.dataCalls == [remoteURL])
    }

    @Test func corruptCacheFileIsEvictedAndRefetched() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let albumID = "album-corrupt-refetch"
        let localURL = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
        try Self.corruptImageData.write(to: localURL)

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL)) }

        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: albumID, size: 100)

        let savedData = try Data(contentsOf: localURL)
        #expect(image != nil)
        #expect(savedData == Self.validPNGData)
        #expect(provider.artworkURLCalls.count == 1)
        #expect(session.dataCalls == [remoteURL])
    }

    @Test func corruptCacheFileWithNoArtworkURLIsEvictedAndReturnsNil() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let albumID = "album-corrupt-missing"
        let localURL = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
        try Self.corruptImageData.write(to: localURL)

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: albumID, size: 100)

        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
        #expect(session.dataCalls.isEmpty)
    }

    @Test func nonSuccessHTTPStatusReturnsNilAndDoesNotCache() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in
            (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL, statusCode: 404))
        }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-404", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-404", size: 100)
        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func nonImageContentTypeReturnsNilAndDoesNotCache() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in
            (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL, contentType: "text/html"))
        }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-html", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-html", size: 100)
        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func missingContentTypeReturnsNilAndDoesNotCache() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in
            (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL, contentType: nil))
        }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-no-type", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-no-type", size: 100)
        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func undecodableImageDataReturnsNilAndDoesNotCache() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in
            (Self.corruptImageData, Self.makeHTTPResponse(url: remoteURL))
        }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-corrupt-download", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-corrupt-download", size: 100)
        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func truncatedImagePayloadsAreRejectedAndNotCached() async throws {
        let remoteURL = URL(string: "https://example.com/art")!
        let cases: [(data: Data, contentType: String)] = [
            (Data(Self.validPNGData.prefix(45)), "image/png"),
            (Data(Self.validJPEGData.dropLast(2)), "image/jpeg")
        ]

        for (index, testCase) in cases.enumerated() {
            let cacheDir = try makeTempCacheDirectory()
            defer { try? FileManager.default.removeItem(at: cacheDir) }

            let albumID = "album-truncated-\(index)"
            let provider = MockArtworkProvider()
            provider.artworkURLHandler = { _, _, _ in remoteURL }
            let session = MockURLSession()
            session.dataHandler = { _ in
                (
                    testCase.data,
                    Self.makeHTTPResponse(url: remoteURL, contentType: testCase.contentType)
                )
            }
            let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

            let image = await cache.loadImage(albumID: albumID, size: 100)

            let localURL = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
            #expect(image == nil)
            #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
            #expect(provider.artworkURLCalls.count == 1)
            #expect(session.dataCalls.count == 1)
        }
    }

    @Test func loadImageAcceptsValidJPEGWithTrailingDataAndCaches() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        var jpegWithTrailingData = Self.validJPEGData
        jpegWithTrailingData.append(contentsOf: [0x00, 0x11, 0xFF, 0x22])

        let remoteURL = URL(string: "https://example.com/art.jpg")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in
            (
                jpegWithTrailingData,
                Self.makeHTTPResponse(url: remoteURL, contentType: "image/jpeg")
            )
        }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-jpeg-trailing", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-jpeg-trailing", size: 100)
        #expect(image != nil)
        let savedData = try Data(contentsOf: localURL)
        #expect(savedData == jpegWithTrailingData)
    }

    @Test func unsupportedImageFormatIsRejectedAndNotCached() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let gifData = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!
        let remoteURL = URL(string: "https://example.com/art.gif")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in
            (gifData, Self.makeHTTPResponse(url: remoteURL, contentType: "image/gif"))
        }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-gif", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-gif", size: 100)
        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @MainActor
    @Test func pngSliceWithNonZeroStartIndexIsAcceptedAndCached() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let padded = Data([0x00]) + Self.validPNGData
        let slice = padded.dropFirst()
        #expect(slice.startIndex != 0)

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in
            (slice, Self.makeHTTPResponse(url: remoteURL))
        }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-slice", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-slice", size: 100)
        #expect(image != nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path))
    }

    @MainActor
    @Test func loadImageScalesDecodedImageToRequestedPixelSize() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        let sourceImage = renderer.image { context in
            UIColor.red.setFill()
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let pngData = try #require(sourceImage.pngData())
        let cachedFile = Self.cachedFile(in: cacheDir, albumID: "album-scale", size: 2)
        try pngData.write(to: cachedFile)

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-scale", size: 2)

        #expect(image?.cgImage?.width == 2)
        #expect(image?.cgImage?.height == 2)
    }

    @Test func nonHTTPResponseReturnsNilAndDoesNotCache() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in (Self.validPNGData, URLResponse()) }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-non-http", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-non-http", size: 100)
        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func missingArtworkURLReturnsNilWithoutDownloading() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-missing", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-missing", size: 100)
        #expect(image == nil)
        #expect(session.dataCalls.isEmpty)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func networkFailureReturnsNilAndDoesNotCache() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in throw URLError(.notConnectedToInternet) }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-offline", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-offline", size: 100)
        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func cacheWriteFailureReturnsDecodedImageWithoutCaching() async throws {
        let root = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDirectory = root.appendingPathComponent("not-a-directory")
        try Data([0x00]).write(to: cacheDirectory)

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL)) }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDirectory)

        let image = await cache.loadImage(albumID: "album-write-fail", size: 100)

        let localURL = cacheDirectory.appendingPathComponent(
            ImageCache.cacheFilename(albumID: "album-write-fail", size: 100)
        )
        #expect(image != nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
        #expect(provider.artworkURLCalls.count == 1)
        #expect(session.dataCalls == [remoteURL])
    }

    @Test func maliciousAlbumIDsStayInsideCacheDirectory() async throws {
        let root = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let outside = root.appendingPathComponent("escape_100.jpg")
        try Data([0x00]).write(to: outside)

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL)) }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        for albumID in ["../escape", "a/b", ".."] {
            let image = await cache.loadImage(albumID: albumID, size: 100)
            let expected = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
            #expect(image != nil)
            #expect(expected.standardizedFileURL.path.hasPrefix(cacheDir.standardizedFileURL.path + "/"))
            #expect(FileManager.default.fileExists(atPath: expected.path))
        }

        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(try Data(contentsOf: outside) == Data([0x00]))
    }

    @Test func concurrentRequestsForSameAlbumAndSizeDownloadOnce() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let gate = DownloadGate()
        let session = MockURLSession()
        session.dataHandler = { _ in
            await gate.hold()
            return (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL))
        }
        let coalescer = ArtworkRequestCoalescer()
        let cache = makeCache(
            artworkProvider: provider,
            session: session,
            cacheDirectory: cacheDir,
            coalescer: coalescer
        )

        let albumID = "album-4"
        let localURL = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)

        let first = Task { await cache.loadImage(albumID: albumID, size: 100) }
        await gate.waitUntilStarted()
        let second = Task { await cache.loadImage(albumID: albumID, size: 100) }
        let joined = await waitForWaiter(on: coalescer, key: localURL)
        let heldCount = await gate.heldCount()
        let providerCallsWhileHeld = provider.artworkURLCalls.count
        let sessionCallsWhileHeld = session.dataCalls.count
        await gate.release()
        let firstImage = await first.value
        let secondImage = await second.value

        #expect(joined)
        #expect(heldCount == 1)
        #expect(providerCallsWhileHeld == 1)
        #expect(sessionCallsWhileHeld == 1)
        #expect(firstImage != nil)
        #expect(secondImage != nil)
        #expect(firstImage === secondImage)
        #expect(FileManager.default.fileExists(atPath: localURL.path))
    }

    @Test func loadImageDecodesValidCachedImage() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let albumID = "album-6"
        let cachedFile = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
        try Self.validPNGData.write(to: cachedFile)

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: albumID, size: 100)

        #expect(image != nil)
        #expect(image?.size == CGSize(width: 1, height: 1))
        #expect(provider.artworkURLCalls.isEmpty)
        #expect(session.dataCalls.isEmpty)
    }

    @Test func loadImageDecodesValidJPEGCachedImage() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let albumID = "album-7"
        let cachedFile = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
        try Self.validJPEGData.write(to: cachedFile)

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: albumID, size: 100)

        #expect(image != nil)
        #expect(provider.artworkURLCalls.isEmpty)
        #expect(session.dataCalls.isEmpty)
    }

    @Test func loadImageDownloadsAndDecodesOnCacheMiss() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL)) }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-8", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-8", size: 100)
        #expect(image != nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path))
        #expect(provider.artworkURLCalls.count == 1)
        #expect(session.dataCalls == [remoteURL])
    }

    @Test func loadImageReturnsNilWhenCacheIsCorruptAndArtworkUnavailable() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let albumID = "album-9"
        let localURL = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
        try Self.corruptImageData.write(to: localURL)

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: albumID, size: 100)

        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func loadImageReturnsNilWhenDownloadFails() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in throw URLError(.notConnectedToInternet) }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let image = await cache.loadImage(albumID: "album-10", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-10", size: 100)
        #expect(image == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func separateCacheInstancesCoordinateThroughSharedCoalescer() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let gate = DownloadGate()
        let session = MockURLSession()
        session.dataHandler = { _ in
            await gate.hold()
            return (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL))
        }
        let coalescer = ArtworkRequestCoalescer()
        let firstCache = makeCache(
            artworkProvider: provider,
            session: session,
            cacheDirectory: cacheDir,
            coalescer: coalescer
        )
        let secondCache = makeCache(
            artworkProvider: provider,
            session: session,
            cacheDirectory: cacheDir,
            coalescer: coalescer
        )

        let albumID = "album-shared"
        let localURL = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)

        let first = Task { await firstCache.loadImage(albumID: albumID, size: 100) }
        await gate.waitUntilStarted()
        let second = Task { await secondCache.loadImage(albumID: albumID, size: 100) }
        let joined = await waitForWaiter(on: coalescer, key: localURL)
        let heldCount = await gate.heldCount()
        await gate.release()
        let firstImage = await first.value
        let secondImage = await second.value

        #expect(joined)
        #expect(heldCount == 1)
        #expect(firstImage != nil)
        #expect(secondImage != nil)
        #expect(firstImage === secondImage)
        #expect(provider.artworkURLCalls.count == 1)
        #expect(session.dataCalls == [remoteURL])
    }

    @Test func differentAlbumOrSizeKeysUseDistinctCacheFiles() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL)) }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let albumA100 = await cache.loadImage(albumID: "album-a", size: 100)
        let albumA200 = await cache.loadImage(albumID: "album-a", size: 200)
        let albumB100 = await cache.loadImage(albumID: "album-b", size: 100)

        #expect(albumA100 != nil)
        #expect(albumA200 != nil)
        #expect(albumB100 != nil)
        let filenames = [
            ImageCache.cacheFilename(albumID: "album-a", size: 100),
            ImageCache.cacheFilename(albumID: "album-a", size: 200),
            ImageCache.cacheFilename(albumID: "album-b", size: 100)
        ]
        #expect(Set(filenames).count == 3)
        #expect(provider.artworkURLCalls.count == 3)
        #expect(session.dataCalls.count == 3)
    }

    @Test func failedCoalescedRequestCleansUpAndAllowsRetry() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let gate = DownloadGate()
        let session = MockURLSession()
        session.dataHandler = { _ in
            await gate.hold()
            throw URLError(.notConnectedToInternet)
        }
        let coalescer = ArtworkRequestCoalescer()
        let cache = makeCache(
            artworkProvider: provider,
            session: session,
            cacheDirectory: cacheDir,
            coalescer: coalescer
        )

        let albumID = "album-retry"
        let localURL = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)

        let first = Task { await cache.loadImage(albumID: albumID, size: 100) }
        await gate.waitUntilStarted()
        let second = Task { await cache.loadImage(albumID: albumID, size: 100) }
        let joined = await waitForWaiter(on: coalescer, key: localURL)
        await gate.release()
        let firstImage = await first.value
        let secondImage = await second.value
        let waitersAfterFailure = await coalescer.waiterCount(for: localURL)
        let fileExistsAfterFailure = FileManager.default.fileExists(atPath: localURL.path)

        session.dataHandler = { _ in (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL)) }
        let retryImage = await cache.loadImage(albumID: albumID, size: 100)

        #expect(joined)
        #expect(firstImage == nil)
        #expect(secondImage == nil)
        #expect(waitersAfterFailure == 0)
        #expect(fileExistsAfterFailure == false)
        #expect(retryImage != nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path))
        #expect(provider.artworkURLCalls.count == 2)
        #expect(session.dataCalls.count == 2)
    }
}

private actor DownloadGate {
    private var started = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var isReleased = false
    private var holds = 0

    func waitUntilStarted() async {
        if started {
            return
        }
        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func hold() async {
        holds += 1
        started = true
        let pendingStarts = startWaiters
        startWaiters.removeAll()
        for continuation in pendingStarts {
            continuation.resume()
        }
        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        isReleased = true
        let pendingReleases = releaseWaiters
        releaseWaiters.removeAll()
        for continuation in pendingReleases {
            continuation.resume()
        }
    }

    func heldCount() -> Int {
        holds
    }
}
