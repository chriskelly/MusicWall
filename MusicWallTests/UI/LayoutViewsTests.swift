import SwiftUI
import Testing
import UIKit
import ViewInspector
@testable import MusicWall

struct LayoutViewsTests {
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

        await loader.load(albumID: AlbumID(rawValue: "album-a"), pixelSize: 60) { _, _ in
            image
        }

        guard case .loaded(let loaded) = loader.phase else {
            Issue.record("Expected loaded phase")
            return
        }
        #expect(loaded === image)
    }

    @Test @MainActor
    func albumArtworkLoader_publishesFailedForNilImage() async {
        let loader = AlbumArtworkLoader()

        await loader.load(albumID: AlbumID(rawValue: "album-a"), pixelSize: 60) { _, _ in
            nil
        }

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
    func albumArtworkContent_failedShowsFallbackSymbol() throws {
        let sut = AlbumArtworkContent(phase: .failed, viewSize: 60)

        let image = try sut.inspect().find(ViewType.Image.self)
        #expect(try image.labelView().string() == "music.note")
        #expect(throws: (any Error).self) {
            _ = try sut.inspect().find(ViewType.ProgressView.self)
        }
    }
}
