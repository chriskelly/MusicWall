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
    func albumArtworkLoader_publishesLoadedImage() async {
        let loader = AlbumArtworkLoader()
        let image = UIImage()

        await loader.load(key: Self.defaultLoadKey) { image }

        guard case .loaded(let loaded) = loader.phase else {
            Issue.record("Expected loaded phase")
            return
        }
        #expect(loaded === image)
    }

    @Test @MainActor
    func albumArtworkLoader_publishesFailedForNilImage() async {
        let loader = AlbumArtworkLoader()

        await loader.load(key: Self.defaultLoadKey) { nil }

        guard case .failed = loader.phase else {
            Issue.record("Expected failed phase")
            return
        }
    }

    @Test @MainActor
    func albumArtworkContent_loadingShowsProgressView() throws {
        let sut = AlbumArtworkContent(phase: .loading, viewSize: 60)

        _ = try sut.inspect().find(ViewType.ProgressView.self)
    }

    @Test @MainActor
    func albumArtworkContent_loadedShowsImage() throws {
        let sut = AlbumArtworkContent(phase: .loaded(UIImage()), viewSize: 60)

        _ = try sut.inspect().find(ViewType.Image.self)
    }

    @Test @MainActor
    func albumArtwork_albumChangeRestartsLoad() async throws {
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

        try await ViewHosting.host(view) {
            await waitUntil {
                if case .loaded = loader.phase {
                    return true
                }
                return false
            }
            model.album = secondAlbum
            _ = try view.inspect().find(ViewType.ProgressView.self)
            await waitUntil {
                if case .failed = loader.phase {
                    return true
                }
                return false
            }
            #expect(provider.artworkURLCalls.map(\.0) == [firstAlbum.id, secondAlbum.id])
            _ = try view.inspect().find(text: "Artwork unavailable")
        }
    }

    @Test @MainActor
    func albumArtworkContent_failedShowsLabeledFallback() throws {
        let sut = AlbumArtworkContent(phase: .failed, viewSize: 60)

        _ = try sut.inspect().find(ViewType.Label.self)
        _ = try sut.inspect().find(text: "Artwork unavailable")
        let image = try sut.inspect().find(ViewType.Image.self)
        #expect(try image.labelView().string() == "music.note")
        #expect(throws: (any Error).self) {
            _ = try sut.inspect().find(ViewType.ProgressView.self)
        }
    }

    @Test @MainActor
    func albumArtworkLoader_phaseForDifferentPixelSizeIsLoading() async {
        let loader = AlbumArtworkLoader()
        let albumID = AlbumID(rawValue: "album-phase")
        let key120 = AlbumArtworkLoadKey(albumID: albumID, pixelSize: 120)
        let key180 = AlbumArtworkLoadKey(albumID: albumID, pixelSize: 180)

        await loader.load(key: key120) { UIImage() }

        guard case .loaded = loader.phase(for: key120) else {
            Issue.record("Expected loaded phase for matching key")
            return
        }
        guard case .loading = loader.phase(for: key180) else {
            Issue.record("Expected loading phase for different pixel size")
            return
        }
    }

    @Test @MainActor
    func albumArtworkLoader_ignoresStaleResult() async {
        let loader = AlbumArtworkLoader()
        let gate = AsyncTestGate()
        let staleImage = UIImage()
        let latestImage = UIImage()

        let staleLoad = Task {
            await loader.load(key: Self.defaultLoadKey) {
                await gate.hold()
                return staleImage
            }
        }
        await gate.waitUntilStarted()
        let latestLoad = Task {
            await loader.load(key: Self.defaultLoadKey) { latestImage }
        }
        await latestLoad.value
        await gate.release()
        await staleLoad.value

        guard case .loaded(let image) = loader.phase else {
            Issue.record("Expected loaded phase")
            return
        }
        #expect(image === latestImage)
    }

    @Test @MainActor
    func albumArtworkLoader_reloadFromLoadedShowsLoadingThenResult() async {
        let loader = AlbumArtworkLoader()
        let firstImage = UIImage()
        await loader.load(key: Self.defaultLoadKey) { firstImage }
        let gate = AsyncTestGate()
        let nextImage = UIImage()

        let reload = Task {
            await loader.load(key: Self.defaultLoadKey) {
                await gate.hold()
                return nextImage
            }
        }
        await gate.waitUntilStarted()
        guard case .loading = loader.phase else {
            Issue.record("Expected loading while reloading from loaded")
            return
        }
        await gate.release()
        await reload.value

        guard case .loaded(let loaded) = loader.phase else {
            Issue.record("Expected loaded phase")
            return
        }
        #expect(loaded === nextImage)
    }

    @Test @MainActor
    func albumArtworkLoader_reloadFromFailedShowsLoadingThenResult() async {
        let loader = AlbumArtworkLoader()
        await loader.load(key: Self.defaultLoadKey) { nil }
        let gate = AsyncTestGate()
        let nextImage = UIImage()

        let reload = Task {
            await loader.load(key: Self.defaultLoadKey) {
                await gate.hold()
                return nextImage
            }
        }
        await gate.waitUntilStarted()
        guard case .loading = loader.phase else {
            Issue.record("Expected loading while reloading from failed")
            return
        }
        await gate.release()
        await reload.value

        guard case .loaded(let loaded) = loader.phase else {
            Issue.record("Expected loaded phase")
            return
        }
        #expect(loaded === nextImage)
    }

    @Test @MainActor
    func albumArtworkLoader_cancelledLoadDoesNotPublishResult() async {
        let loader = AlbumArtworkLoader()
        let gate = AsyncTestGate()
        let image = UIImage()

        let load = Task {
            await loader.load(key: Self.defaultLoadKey) {
                await gate.hold()
                return image
            }
        }
        await gate.waitUntilStarted()
        load.cancel()
        await gate.release()
        await load.value

        guard case .loading = loader.phase else {
            Issue.record("Expected loading to remain after cancellation")
            return
        }
    }

    @Test @MainActor
    func albumArtwork_failedLoad_rendersLabeledFallbackWithPixelSize() async throws {
        let album = AlbumFixtures.record(id: "album-art-fail", title: "A", artistName: "B")
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let provider = MockArtworkProvider()
        let session = MockURLSession()
        let cache = ImageCache(
            artworkProvider: provider,
            session: session,
            cacheDirectory: cacheDir
        )
        let loader = AlbumArtworkLoader()
        let view = AlbumArtwork(
            album: album,
            viewSize: 60,
            imageCache: cache,
            loader: loader,
            displayScale: 2
        )

        try await ViewHosting.host(view) {
            await waitUntil {
                if case .failed = loader.phase {
                    return true
                }
                return false
            }
            let calls = provider.artworkURLCalls
            #expect(calls.count == 1)
            #expect(calls.first?.0 == album.id)
            #expect(calls.first?.1 == 120)
            #expect(calls.first?.2 == 120)
            #expect(session.dataCalls.isEmpty)
            _ = try view.inspect().find(ViewType.Label.self)
            _ = try view.inspect().find(text: "Artwork unavailable")
            #expect(throws: (any Error).self) {
                _ = try view.inspect().find(ViewType.ProgressView.self)
            }
        }
    }

    @Test @MainActor
    func albumArtwork_successfulLoad_rendersDecodedImage() async throws {
        let album = AlbumFixtures.record(id: "album-art-ok", title: "A", artistName: "B")
        let cacheDir = try makeTempCacheDirectory()
        defer { try? FileManager.default.removeItem(at: cacheDir) }
        let remoteURL = URL(string: "https://example.com/art.png")!
        let provider = MockArtworkProvider()
        provider.artworkURLHandler = { _, _, _ in remoteURL }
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
        let view = AlbumArtwork(
            album: album,
            viewSize: 60,
            imageCache: cache,
            loader: loader,
            displayScale: 3
        )

        try await ViewHosting.host(view) {
            await waitUntil {
                if case .loaded = loader.phase {
                    return true
                }
                return false
            }
            guard case .loaded(let loaded) = loader.phase else {
                Issue.record("Expected loaded phase")
                return
            }
            #expect(loaded.cgImage?.width == 1)
            let calls = provider.artworkURLCalls
            #expect(calls.count == 1)
            #expect(calls.first?.0 == album.id)
            #expect(calls.first?.1 == 180)
            #expect(calls.first?.2 == 180)
            #expect(session.dataCalls == [remoteURL])
            let localURL = cacheDir.appendingPathComponent(
                ImageCache.cacheFilename(albumID: album.id.rawValue, size: 180)
            )
            #expect(FileManager.default.fileExists(atPath: localURL.path))
            _ = try view.inspect().find(ViewType.Image.self)
            #expect(throws: (any Error).self) {
                _ = try view.inspect().find(ViewType.ProgressView.self)
            }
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

        try await ViewHosting.host(view) {
            await waitUntil {
                if case .failed = loader.phase {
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

