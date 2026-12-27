import Foundation
import os
@testable import MusicWall

final class MockPlaybackController: PlaybackController, @unchecked Sendable {
    private(set) var playCalls: [AlbumID] = []
    private(set) var pauseCallCount = 0
    var playHandler: ((AlbumID) async throws -> Void)?

    func play(albumId: AlbumID) async throws {
        playCalls.append(albumId)
        if let playHandler { try await playHandler(albumId) }
    }

    func pause() {
        pauseCallCount += 1
    }
}

actor SuspendedPlayback: PlaybackController {
    private var continuations: [AlbumID: CheckedContinuation<Void, any Error>] = [:]
    private var started: Set<AlbumID> = []
    private var startWaiters: [AlbumID: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var playCalls: [AlbumID] = []
    nonisolated private let pauseCount = OSAllocatedUnfairLock(initialState: 0)

    nonisolated var pauseCallCount: Int {
        pauseCount.withLock { $0 }
    }

    func play(albumId: AlbumID) async throws {
        playCalls.append(albumId)
        try await withCheckedThrowingContinuation { continuation in
            continuations[albumId] = continuation
            started.insert(albumId)
            startWaiters.removeValue(forKey: albumId)?.forEach { $0.resume() }
        }
    }

    nonisolated func pause() {
        pauseCount.withLock { $0 += 1 }
    }

    func waitUntilStarted(_ albumID: AlbumID) async {
        if started.contains(albumID) { return }
        await withCheckedContinuation { continuation in
            startWaiters[albumID, default: []].append(continuation)
        }
    }

    func succeed(_ albumID: AlbumID) {
        continuations.removeValue(forKey: albumID)?.resume()
    }

    func fail(_ albumID: AlbumID, with error: any Error) {
        continuations.removeValue(forKey: albumID)?.resume(throwing: error)
    }
}
