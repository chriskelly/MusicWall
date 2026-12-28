import Observation
import SwiftUI
import Testing
import UIKit
import ViewInspector
@testable import MusicWall

struct LayoutViewsTests {
    private static let validPNGData = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
    )!
    private static let defaultLoadKey = AlbumArtworkLoadKey(
        albumID: AlbumID(rawValue: "album-a"),
        pixelSize: 60
    )

    private func makeTempCacheDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func makeHTTPResponse(url: URL) -> HTTPURLResponse {
        HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: nil,
            headerFields: ["Content-Type": "image/png"]
        )!
    }

    private struct HomeFixture {
        let viewModel: HomeViewModel
        let playback: MockPlaybackController
        let view: HomePageView
    }

    @MainActor
    private func makeStore(with albums: [AlbumRecord]) -> AlbumStore {
        let store = AlbumStore(
            preferences: InMemoryPreferencesStore(),
            repository: MockAlbumRepository()
        )
        albums.forEach(store.addAlbum)
        return store
    }

    @MainActor
    private func makePlayback(throwing message: String? = nil) -> MockPlaybackController {
        let playback = MockPlaybackController()
        if let message {
            playback.playHandler = { _ in throw PlaybackError.playbackFailed(message) }
        }
        return playback
    }

    @MainActor
    private func seedSelection(_ selection: AlbumSelectionState, albumID: AlbumID) async {
        await selection.handleTap(
            albumID: albumID,
            playback: MockPlaybackController(),
            onFailure: { _ in }
        )
    }

    @MainActor
    private func makeHomeFixture(
        layout: LayoutMenu.Option,
        playback: MockPlaybackController
    ) async -> HomeFixture {
        let album = AlbumFixtures.record(id: "album-a", title: "Album A", artistName: "Artist")
        let preferences = InMemoryPreferencesStore()
        preferences.save([album], for: .albumRecordsItems)
        let repository = MockAlbumRepository()
        let viewModel = HomeViewModel(
            preferences: preferences,
            repository: repository,
            backup: MockAlbumBackupService()
        )
        viewModel.setLayout(layout)
        await viewModel.load()
        let dependencies = AppDependencies(
            preferencesStore: preferences,
            albumRepository: repository,
            artworkProvider: MockArtworkProvider(),
            playbackController: playback,
            albumBackupService: MockAlbumBackupService(),
            musicAuthorization: MockMusicAuthorizationProvider(authorizationStatus: .authorized)
        )
        return HomeFixture(
            viewModel: viewModel,
            playback: playback,
            view: HomePageView(viewModel: viewModel, dependencies: dependencies)
        )
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<100 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("Timed out waiting for condition")
    }

    @Test @MainActor
    func gridLayout_tapSelectsAndSecondTapDeselects() async throws {
        let album = AlbumFixtures.record(id: "album-a", title: "Album A", artistName: "Artist")
        let store = makeStore(with: [album])
        let selection = AlbumSelectionState()
        let playback = makePlayback()
        var failures: [any Error] = []
        let layout = GridLayout(
            store: store,
            playback: playback,
            selection: selection,
            onPlaybackFailed: { failures.append($0) }
        )
        let view = layout.environment(\.artworkProvider, MockArtworkProvider())

        try await ViewHosting.host(view) {
            try await layout.inspection.inspect { inspected in
                try inspected.find(GridLayout.AlbumTile.self).callOnTapGesture()
                await waitUntil { selection.selectedAlbumID == album.id }
                #expect(playback.playCalls == [album.id])
                #expect(failures.isEmpty)

                try inspected.find(GridLayout.AlbumTile.self).callOnTapGesture()
                await waitUntil { selection.selectedAlbumID == nil }
                #expect(playback.pauseCallCount == 1)
                #expect(failures.isEmpty)
            }
        }
    }

    @Test @MainActor
    func listLayout_tapSelectsAndSecondTapDeselects() async throws {
        let album = AlbumFixtures.record(id: "album-a", title: "Album A", artistName: "Artist")
        let store = makeStore(with: [album])
        let selection = AlbumSelectionState()
        let playback = makePlayback()
        var failures: [any Error] = []
        let layout = ListLayout(
            store: store,
            playback: playback,
            selection: selection,
            onPlaybackFailed: { failures.append($0) }
        )
        let view = layout.environment(\.artworkProvider, MockArtworkProvider())

        try await ViewHosting.host(view) {
            try await layout.inspection.inspect { inspected in
                try inspected.find(ViewType.HStack.self).callOnTapGesture()
                await waitUntil { selection.selectedAlbumID == album.id }
                #expect(playback.playCalls == [album.id])
                #expect(failures.isEmpty)

                try inspected.find(ViewType.HStack.self).callOnTapGesture()
                await waitUntil { selection.selectedAlbumID == nil }
                #expect(playback.pauseCallCount == 1)
                #expect(failures.isEmpty)
            }
        }
    }

    @Test @MainActor
    func gridLayout_failedTap_reportsFailureAndKeepsSelection() async throws {
        let album = AlbumFixtures.record(id: "album-a", title: "Album A", artistName: "Artist")
        let store = makeStore(with: [album])
        let selection = AlbumSelectionState()
        let previousID = AlbumID(rawValue: "previous")
        await seedSelection(selection, albumID: previousID)
        let playback = makePlayback(throwing: "offline")
        var failures: [any Error] = []
        let layout = GridLayout(
            store: store,
            playback: playback,
            selection: selection,
            onPlaybackFailed: { failures.append($0) }
        )
        let view = layout.environment(\.artworkProvider, MockArtworkProvider())

        try await ViewHosting.host(view) {
            try await layout.inspection.inspect { inspected in
                try inspected.find(GridLayout.AlbumTile.self).callOnTapGesture()
                await waitUntil { !failures.isEmpty }

                #expect(selection.selectedAlbumID == previousID)
                #expect(failures.count == 1)
                #expect(failures.first as? PlaybackError == .playbackFailed("offline"))
            }
        }
    }

    @Test @MainActor
    func listLayout_failedTap_reportsFailureAndKeepsSelection() async throws {
        let album = AlbumFixtures.record(id: "album-a", title: "Album A", artistName: "Artist")
        let store = makeStore(with: [album])
        let selection = AlbumSelectionState()
        let previousID = AlbumID(rawValue: "previous")
        await seedSelection(selection, albumID: previousID)
        let playback = makePlayback(throwing: "offline")
        var failures: [any Error] = []
        let layout = ListLayout(
            store: store,
            playback: playback,
            selection: selection,
            onPlaybackFailed: { failures.append($0) }
        )
        let view = layout.environment(\.artworkProvider, MockArtworkProvider())

        try await ViewHosting.host(view) {
            try await layout.inspection.inspect { inspected in
                try inspected.find(ViewType.HStack.self).callOnTapGesture()
                await waitUntil { !failures.isEmpty }

                #expect(selection.selectedAlbumID == previousID)
                #expect(failures.count == 1)
                #expect(failures.first as? PlaybackError == .playbackFailed("offline"))
            }
        }
    }

    @Test @MainActor
    func homePageView_gridFailedTap_showsSnackbarMessage() async throws {
        let fixture = await makeHomeFixture(layout: .grid, playback: makePlayback(throwing: "offline"))

        try await ViewHosting.host(fixture.view) {
            try await fixture.view.inspection.inspect { inspected in
                try inspected.find(GridLayout.AlbumTile.self).callOnTapGesture()
                await waitUntil { fixture.viewModel.snackbar != nil }

                #expect(fixture.viewModel.snackbar?.message == "Playback failed: offline")
            }
        }
    }

    @Test @MainActor
    func homePageView_listFailedTap_showsSnackbarMessage() async throws {
        let fixture = await makeHomeFixture(layout: .list, playback: makePlayback(throwing: "offline"))

        try await ViewHosting.host(fixture.view) {
            try await fixture.view.inspection.inspect { inspected in
                try inspected.find(ViewType.HStack.self).callOnTapGesture()
                await waitUntil { fixture.viewModel.snackbar != nil }

                #expect(fixture.viewModel.snackbar?.message == "Playback failed: offline")
            }
        }
    }

    @Test @MainActor
    func homePageView_gridTap_updatesSharedSelection() async throws {
        let fixture = await makeHomeFixture(layout: .grid, playback: makePlayback())
        let albumID = AlbumID(rawValue: "album-a")

        try await ViewHosting.host(fixture.view) {
            try await fixture.view.inspection.inspect { inspected in
                try inspected.find(GridLayout.AlbumTile.self).callOnTapGesture()
                await waitUntil { fixture.viewModel.selection.selectedAlbumID == albumID }
                #expect(fixture.playback.playCalls == [albumID])

                try inspected.find(GridLayout.AlbumTile.self).callOnTapGesture()
                await waitUntil { fixture.viewModel.selection.selectedAlbumID == nil }
                #expect(fixture.playback.pauseCallCount == 1)
                #expect(fixture.viewModel.snackbar == nil)
            }
        }
    }

    @Test @MainActor
    func homePageView_listTap_updatesSharedSelection() async throws {
        let fixture = await makeHomeFixture(layout: .list, playback: makePlayback())
        let albumID = AlbumID(rawValue: "album-a")

        try await ViewHosting.host(fixture.view) {
            try await fixture.view.inspection.inspect { inspected in
                try inspected.find(ViewType.HStack.self).callOnTapGesture()
                await waitUntil { fixture.viewModel.selection.selectedAlbumID == albumID }
                #expect(fixture.playback.playCalls == [albumID])

                try inspected.find(ViewType.HStack.self).callOnTapGesture()
                await waitUntil { fixture.viewModel.selection.selectedAlbumID == nil }
                #expect(fixture.playback.pauseCallCount == 1)
                #expect(fixture.viewModel.snackbar == nil)
            }
        }
    }

    @Test @MainActor
    func albumArtworkLoader_loadsFailsAndTracksKeys() async {
        let loader = AlbumArtworkLoader()
        let image = UIImage()
        let key120 = AlbumArtworkLoadKey(albumID: AlbumID(rawValue: "album-a"), pixelSize: 120)
        let key180 = AlbumArtworkLoadKey(albumID: key120.albumID, pixelSize: 180)

        await loader.load(key: key120) { image }

        guard case .loaded(let loaded) = loader.phase(for: key120) else {
            Issue.record("Expected loaded phase for matching key")
            return
        }
        #expect(loaded === image)
        guard case .loading = loader.phase(for: key180) else {
            Issue.record("Expected loading phase for different pixel size")
            return
        }

        await loader.load(key: key120) { nil }

        guard case .failed = loader.phase(for: key120) else {
            Issue.record("Expected failed phase")
            return
        }
    }

    @Test @MainActor
    func albumArtworkLoader_reloadsForLoadedAndFailedStates() async {
        let initialImages: [UIImage?] = [UIImage(), nil]

        for initialImage in initialImages {
            let loader = AlbumArtworkLoader()
            await loader.load(key: Self.defaultLoadKey) { initialImage }
            let gate = AsyncTestGate()
            let nextImage = UIImage()

            let reload = Task {
                await loader.load(key: Self.defaultLoadKey) {
                    await gate.hold()
                    return nextImage
                }
            }
            await gate.waitUntilStarted()
            guard case .loading = loader.phase(for: Self.defaultLoadKey) else {
                Issue.record("Expected loading while reloading")
                return
            }
            await gate.release()
            await reload.value

            guard case .loaded(let loaded) = loader.phase(for: Self.defaultLoadKey) else {
                Issue.record("Expected loaded phase")
                return
            }
            #expect(loaded === nextImage)
        }
    }

    @Test @MainActor
    func albumArtworkLoader_ignoresStaleAndCancelledLoads() async {
        let staleLoader = AlbumArtworkLoader()
        let staleGate = AsyncTestGate()
        let staleImage = UIImage()
        let latestImage = UIImage()

        let staleLoad = Task {
            await staleLoader.load(key: Self.defaultLoadKey) {
                await staleGate.hold()
                return staleImage
            }
        }
        await staleGate.waitUntilStarted()
        let latestLoad = Task {
            await staleLoader.load(key: Self.defaultLoadKey) { latestImage }
        }
        await latestLoad.value
        await staleGate.release()
        await staleLoad.value

        guard case .loaded(let staleResult) = staleLoader.phase(for: Self.defaultLoadKey) else {
            Issue.record("Expected loaded phase after stale result")
            return
        }
        #expect(staleResult === latestImage)

        let cancelLoader = AlbumArtworkLoader()
        let cancelGate = AsyncTestGate()
        let cancelLoad = Task {
            await cancelLoader.load(key: Self.defaultLoadKey) {
                await cancelGate.hold()
                return UIImage()
            }
        }
        await cancelGate.waitUntilStarted()
        cancelLoad.cancel()
        await cancelGate.release()
        await cancelLoad.value

        guard case .loading = cancelLoader.phase(for: Self.defaultLoadKey) else {
            Issue.record("Expected loading to remain after cancellation")
            return
        }
    }

    @Test @MainActor
    func albumArtworkContent_rendersLoadingLoadedAndFailedStates() throws {
        let loading = AlbumArtworkContent(phase: .loading, viewSize: 60)
        _ = try loading.inspect().find(ViewType.ProgressView.self)

        let loaded = AlbumArtworkContent(phase: .loaded(UIImage()), viewSize: 60)
        _ = try loaded.inspect().find(ViewType.Image.self)

        let failed = AlbumArtworkContent(phase: .failed, viewSize: 60)
        _ = try failed.inspect().find(ViewType.Label.self)
        _ = try failed.inspect().find(text: "Artwork unavailable")
        let image = try failed.inspect().find(ViewType.Image.self)
        #expect(try image.labelView().string() == "music.note")
        #expect(throws: (any Error).self) {
            _ = try failed.inspect().find(ViewType.ProgressView.self)
        }
    }

    @Test @MainActor
    func albumArtwork_albumChangeRestartsLoadAndRendersStates() async throws {
        let firstAlbum = AlbumFixtures.record(id: "album-first", title: "A", artistName: "B")
        let secondAlbum = AlbumFixtures.record(id: "album-second", title: "C", artistName: "D")
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { albumID, _, _ in
            albumID == firstAlbum.id ? remoteURL : nil
        }
        let session = MockURLSession()
        session.dataHandler = { _ in
            (Self.validPNGData, Self.makeHTTPResponse(url: remoteURL))
        }
        let cache = ImageCache(
            artworkProvider: provider,
            session: session,
            cacheDirectory: cacheDir
        )
        let loader = AlbumArtworkLoader()
        let model = AlbumSwitcherModel(album: firstAlbum)
        let view = AlbumArtworkSwitcher(model: model, cache: cache, loader: loader)
        let firstKey = AlbumArtworkLoadKey(albumID: firstAlbum.id, pixelSize: 120)
        let secondKey = AlbumArtworkLoadKey(albumID: secondAlbum.id, pixelSize: 120)

        try await ViewHosting.host(view) {
            await waitUntil {
                if case .loaded = loader.phase(for: firstKey) {
                    return true
                }
                return false
            }
            _ = try view.inspect().find(ViewType.Image.self)
            #expect(throws: (any Error).self) {
                _ = try view.inspect().find(ViewType.ProgressView.self)
            }

            model.album = secondAlbum
            _ = try view.inspect().find(ViewType.ProgressView.self)
            await waitUntil {
                if case .failed = loader.phase(for: secondKey) {
                    return true
                }
                return false
            }

            #expect(provider.artworkURLCalls.map(\.0) == [firstAlbum.id, secondAlbum.id])
            #expect(provider.artworkURLCalls.allSatisfy { $0.1 == 120 && $0.2 == 120 })
            let localURL = cacheDir.appendingPathComponent(
                ImageCache.cacheFilename(albumID: firstAlbum.id.rawValue, size: 120)
            )
            #expect(FileManager.default.fileExists(atPath: localURL.path))
            _ = try view.inspect().find(ViewType.Label.self)
            _ = try view.inspect().find(text: "Artwork unavailable")
        }
    }

    @Test @MainActor
    func albumArtwork_usesEnvironmentArtworkProviderWhenCacheNotInjected() async throws {
        let album = AlbumFixtures.record(
            id: "album-art-env-\(UUID().uuidString)",
            title: "A",
            artistName: "B"
        )
        let provider = MockArtworkProvider()
        let loader = AlbumArtworkLoader()
        let view = AlbumArtwork(
            album: album,
            viewSize: 60,
            loader: loader,
            displayScale: 2
        )
        .environment(\.artworkProvider, provider)
        let key = AlbumArtworkLoadKey(albumID: album.id, pixelSize: 120)

        try await ViewHosting.host(view) {
            await waitUntil {
                if case .failed = loader.phase(for: key) {
                    return true
                }
                return false
            }
            let calls = provider.artworkURLCalls
            #expect(calls.count == 1)
            #expect(calls.first?.0 == album.id)
            #expect(calls.first?.1 == 120)
            #expect(calls.first?.2 == 120)
            _ = try view.inspect().find(text: "Artwork unavailable")
        }
    }
}

@MainActor
@Observable
private final class AlbumSwitcherModel {
    var album: AlbumRecord

    init(album: AlbumRecord) {
        self.album = album
    }
}

private struct AlbumArtworkSwitcher: View {
    @Bindable var model: AlbumSwitcherModel
    let cache: ImageCache
    let loader: AlbumArtworkLoader

    var body: some View {
        AlbumArtwork(
            album: model.album,
            viewSize: 60,
            imageCache: cache,
            loader: loader,
            displayScale: 2
        )
    }
}

