import Foundation
@testable import MusicWall

final class MockURLSession: URLSessionDataProviding, @unchecked Sendable {
    var dataHandler: ((URL) async throws -> (Data, URLResponse))?

    private let lock = NSLock()
    private var recordedDataCalls: [URL] = []

    /// Concurrent artwork loads record calls from multiple tasks, so recording is
    /// lock-protected. Handlers are set before requests start and not mutated while running.
    var dataCalls: [URL] {
        lock.withLock { recordedDataCalls }
    }

    func data(from url: URL) async throws -> (Data, URLResponse) {
        lock.withLock { recordedDataCalls.append(url) }
        if let dataHandler { return try await dataHandler(url) }
        return (Data(), URLResponse())
    }
}
