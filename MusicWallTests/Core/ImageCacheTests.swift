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

    private func makeTempRoot() throws -> URL {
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
        for _ in 0..<10_000 {
            if await coalescer.waiterCount(for: key) == 1 {
                return true
            }
            await Task.yield()
        }
        return false
    }

    @Test func cacheHitReturnsLocalURLWithoutCallingProviderOrSession() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let albumID = "album-1"
        let size = 100
        let cachedFile = Self.cachedFile(in: cacheDir, albumID: albumID, size: size)
        try Self.validPNGData.write(to: cachedFile)

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let result = await cache.getArtwork(albumID: albumID, size: size)

        #expect(result == cachedFile)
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

        let result = await cache.getArtwork(albumID: "album-2", size: 100)

        let expectedLocal = Self.cachedFile(in: cacheDir, albumID: "album-2", size: 100)
        let savedData = try Data(contentsOf: expectedLocal)
        #expect(result == expectedLocal)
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

        let result = await cache.getArtwork(albumID: albumID, size: 100)

        let savedData = try Data(contentsOf: localURL)
        #expect(result == localURL)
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

        let result = await cache.getArtwork(albumID: albumID, size: 100)

        #expect(result == nil)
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

        let result = await cache.getArtwork(albumID: "album-404", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-404", size: 100)
        #expect(result == nil)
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

        let result = await cache.getArtwork(albumID: "album-html", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-html", size: 100)
        #expect(result == nil)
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

        let result = await cache.getArtwork(albumID: "album-no-type", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-no-type", size: 100)
        #expect(result == nil)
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

        let result = await cache.getArtwork(albumID: "album-corrupt-download", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-corrupt-download", size: 100)
        #expect(result == nil)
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

            let result = await cache.getArtwork(albumID: albumID, size: 100)

            let localURL = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
            #expect(result == nil)
            #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
            #expect(provider.artworkURLCalls.count == 1)
            #expect(session.dataCalls.count == 1)
        }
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

        let result = await cache.getArtwork(albumID: "album-non-http", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-non-http", size: 100)
        #expect(result == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func missingArtworkURLReturnsNilWithoutDownloading() async throws {
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDir)

        let result = await cache.getArtwork(albumID: "album-missing", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-missing", size: 100)
        #expect(result == nil)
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

        let result = await cache.getArtwork(albumID: "album-offline", size: 100)

        let localURL = Self.cachedFile(in: cacheDir, albumID: "album-offline", size: 100)
        #expect(result == nil)
        #expect(FileManager.default.fileExists(atPath: localURL.path) == false)
    }

    @Test func cacheWriteFailureReturnsNil() async throws {
        let root = try makeTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let cacheDirectory = root.appendingPathComponent("not-a-directory")
        try Data([0x00]).write(to: cacheDirectory)

        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
        let session = MockURLSession()
        session.dataHandler = { _ in (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL)) }
        let cache = makeCache(artworkProvider: provider, session: session, cacheDirectory: cacheDirectory)

        let result = await cache.getArtwork(albumID: "album-write-fail", size: 100)

        #expect(result == nil)
    }

    @Test func maliciousAlbumIDsStayInsideCacheDirectory() async throws {
        let root = try makeTempRoot()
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
            let result = await cache.getArtwork(albumID: albumID, size: 100)
            let expected = Self.cachedFile(in: cacheDir, albumID: albumID, size: 100)
            #expect(result?.standardizedFileURL == expected.standardizedFileURL)
            #expect(
                result?.standardizedFileURL.path
                    .hasPrefix(cacheDir.standardizedFileURL.path + "/") == true
            )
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

        let first = Task { await cache.getArtwork(albumID: albumID, size: 100) }
        await gate.waitUntilStarted()
        let second = Task { await cache.getArtwork(albumID: albumID, size: 100) }
        let joined = await waitForWaiter(on: coalescer, key: localURL)
        let heldCount = await gate.heldCount()
        let providerCallsWhileHeld = provider.artworkURLCalls.count
        let sessionCallsWhileHeld = session.dataCalls.count
        await gate.release()
        let firstResult = await first.value
        let secondResult = await second.value

        #expect(joined)
        #expect(heldCount == 1)
        #expect(providerCallsWhileHeld == 1)
        #expect(sessionCallsWhileHeld == 1)
        #expect(firstResult == localURL)
        #expect(secondResult == localURL)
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

        let first = Task { await cache.getArtwork(albumID: albumID, size: 100) }
        await gate.waitUntilStarted()
        let second = Task { await cache.getArtwork(albumID: albumID, size: 100) }
        let joined = await waitForWaiter(on: coalescer, key: localURL)
        await gate.release()
        let firstResult = await first.value
        let secondResult = await second.value
        let waitersAfterFailure = await coalescer.waiterCount(for: localURL)
        let fileExistsAfterFailure = FileManager.default.fileExists(atPath: localURL.path)

        session.dataHandler = { _ in (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL)) }
        let retryResult = await cache.getArtwork(albumID: albumID, size: 100)

        #expect(joined)
        #expect(firstResult == nil)
        #expect(secondResult == nil)
        #expect(waitersAfterFailure == 0)
        #expect(fileExistsAfterFailure == false)
        #expect(retryResult == localURL)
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
