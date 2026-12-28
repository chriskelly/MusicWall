//
//  LayoutView.swift
//  MusicWall
//
//  Created by Chris Kelly on 10/1/25.
//

import Observation
import SwiftUI
import UIKit

struct LayoutContainer<Content: View>: View {
    let store: AlbumStore
    @State private var deletedAlbum: AlbumRecord?
    @State private var deleteSnackbarID = UUID()
    @State private var showAlbumDeleteSnackbar = false
    @State private var editingAlbum: AlbumRecord?
    
    private let content: (
        _ onDeleteSnackbar: @escaping (AlbumRecord) -> Void,
        _ onEdit: @escaping (AlbumRecord) -> Void
    ) -> Content
    
    init(store: AlbumStore, @ViewBuilder content: @escaping (
        _ onDeleteSnackbar: @escaping (AlbumRecord) -> Void, 
        _ onEdit: @escaping (AlbumRecord) -> Void
    ) -> Content) {
        self.store = store
        self.content = content
    }
    
    private func handleDeleteSnackbar(album: AlbumRecord) {
        deletedAlbum = album
        deleteSnackbarID = UUID()
        showAlbumDeleteSnackbar = true
    }
    
    private func handleEdit(album: AlbumRecord) {
        editingAlbum = album
    }
    
    var body: some View {
        content(
            handleDeleteSnackbar,
            handleEdit
        )
        .snackbar(
            isPresented: $showAlbumDeleteSnackbar,
            message: "Removed \(deletedAlbum?.title ?? "album")",
            presentationID: deleteSnackbarID,
            actionLabel: "Undo",
            action: {
                if let album = deletedAlbum {
                    store.addAlbum(album)
                }
            }
        )
        .sheet(item: $editingAlbum) { album in
            AlbumEditView(album: album) { updatedAlbum in
                store.updateAlbum(updatedAlbum)
            }
        }
    }
}

struct GridLayout: View {
    let store: AlbumStore
    let playback: any PlaybackController
    let selection: AlbumSelectionState
    let onPlaybackFailed: @MainActor (any Error) -> Void
    let inspection = Inspection<Self>()
    
    private static let size = CGFloat(150)
    
    var body: some View {
        LayoutContainer(store: store) { onDeleteSnackbar, onEdit in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: GridLayout.size))]) {
                    ForEach(store.items) { album in
                        AlbumTile(
                            album: album,
                            isSelected: selection.selectedAlbumID == album.id,
                            store: store,
                            onDeleteSnackbar: onDeleteSnackbar,
                            onEdit: onEdit
                        )
                        .onAlbumTap(
                            albumID: album.id,
                            selection: selection,
                            playback: playback,
                            onFailure: onPlaybackFailed
                        )
                    }
                }
                .padding(20)
            }
        }
        .onReceive(inspection.notice) { self.inspection.visit(self, $0) }
    }
    
    struct AlbumTile: View {
        let album: AlbumRecord
        let isSelected: Bool
        let store: AlbumStore
        let onDeleteSnackbar: (AlbumRecord) -> Void
        let onEdit: (AlbumRecord) -> Void
        
        @State private var animationID = UUID()
        
        var body: some View {
            VStack {
                vinylAnimation(AlbumArtwork(album: album, viewSize: GridLayout.size))
                Text(album.title)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .font(.headline)
                Text(album.artistName)
                    .lineLimit(1)
                    .allowsTightening(true)
                    .font(.footnote)
            }
            .contextMenu {tileContextMenu()}
            .padding(.bottom, 25)
        }
        
        private func vinylAnimation(_ content: some View) -> some View {
            content
                .frame(width: isSelected ? 50 : GridLayout.size,
                       height: isSelected ? 50 : GridLayout.size)
                .clipShape(
                    isSelected
                    ? AnyShape(Circle())
                    : AnyShape(RoundedRectangle(cornerRadius: 20))
                )
                .overlay(
                    Circle().inset(by: -25).stroke(Color.black.opacity(0.95), lineWidth: isSelected ? 50 : 0)
                )
                .overlay(Circle().inset(by: -5).stroke(Color.black, lineWidth: isSelected ? 5 : 0))
                .overlay(Circle().inset(by: -20).stroke(Color.black, lineWidth: isSelected ? 2 : 0))
                .overlay(Circle().inset(by: -35).stroke(Color.black, lineWidth: isSelected ? 2 : 0))
                .frame(width: GridLayout.size, height: GridLayout.size)
                .animation(.default, value: isSelected)
                .rotationEffect(.degrees(isSelected ? 360 : 0))
                .animation(
                    isSelected
                    ? .linear(duration: 1.5).repeatForever(autoreverses: false)
                    : .default,
                    value: isSelected
                )
                .id(animationID)
                .onChange(of: isSelected, { wasSelected, isNowSelected in
                    if wasSelected && !isNowSelected {
                        animationID = UUID() // forces the View to rebuild, which is necessary to force all animations to stop even when out of view
                    }
                })
        }
        
        private func tileContextMenu() -> some View {
            Group {
                Button {
                    onEdit(album)
                } label: {
                    Label("Edit", systemImage: "pencil")
                }
                
                Button(role: .destructive) {
                    store.remove(album: album)
                    onDeleteSnackbar(album)
                } label: {
                    Label("Remove Album", systemImage: "trash")
                }
            }
        }
    }
}

struct ListLayout: View {
    let store: AlbumStore
    let playback: any PlaybackController
    let selection: AlbumSelectionState
    let onPlaybackFailed: @MainActor (any Error) -> Void
    let inspection = Inspection<Self>()
    
    var body: some View {
        LayoutContainer(store: store) { onDeleteSnackbar, onEdit in
            List {
                ForEach(store.items) { album in
                    listItem(album)
                        .onAlbumTap(
                            albumID: album.id,
                            selection: selection,
                            playback: playback,
                            onFailure: onPlaybackFailed
                        )
                        .swipeActions(edge: .leading) {
                            Button {
                                onEdit(album)
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                }
                .onDelete { indexSet in
                    let deletedAlbum = indexSet.first.map { store.items[$0] }
                    store.remove(atOffsets: indexSet)
                    if let deletedAlbum {
                        onDeleteSnackbar(deletedAlbum)
                    }
                }
            }
        }
        .onReceive(inspection.notice) { self.inspection.visit(self, $0) }
    }
    
    private func listItem(_ album: AlbumRecord) -> some View {
        return HStack {
            VStack(alignment: .leading) {
                Text(album.title)
                    .font(.headline)
                Text(album.artistName)
                    .font(.footnote)
            }
            Spacer()
            AlbumArtwork(album: album, viewSize: CGFloat(60))
        }
    }
}

private extension View {
    func onAlbumTap(
        albumID: AlbumID,
        selection: AlbumSelectionState,
        playback: any PlaybackController,
        onFailure: @escaping @MainActor (any Error) -> Void
    ) -> some View {
        onTapGesture {
            Task {
                await selection.handleTap(
                    albumID: albumID,
                    playback: playback,
                    onFailure: onFailure
                )
            }
        }
    }
}

struct AlbumArtworkLoadKey: Hashable {
    let albumID: AlbumID
    let pixelSize: Int
}

@MainActor
@Observable
final class AlbumArtworkLoader {
    enum Phase {
        case loading
        case loaded(UIImage)
        case failed
    }

    private(set) var phase: Phase = .loading
    private var currentKey: AlbumArtworkLoadKey?
    private var loadGeneration = 0

    func load(
        key: AlbumArtworkLoadKey,
        using operation: @escaping @Sendable () async -> UIImage?
    ) async {
        currentKey = key
        loadGeneration += 1
        let generation = loadGeneration
        switch phase {
        case .loading:
            break
        case .loaded, .failed:
            phase = .loading
        }
        let image = await operation()
        guard generation == loadGeneration, !Task.isCancelled else {
            return
        }
        phase = image.map(Phase.loaded) ?? .failed
    }

    func phase(for key: AlbumArtworkLoadKey) -> Phase {
        currentKey == key ? phase : .loading
    }
}

struct AlbumArtworkContent: View {
    let phase: AlbumArtworkLoader.Phase
    let viewSize: CGFloat

    var body: some View {
        Group {
            switch phase {
            case .loading:
                ProgressView()
            case .loaded(let image):
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            case .failed:
                Label {
                    Text("Artwork unavailable")
                } icon: {
                    Image(systemName: "music.note")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(.secondary)
                        .padding(viewSize * 0.25)
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Artwork unavailable")
            }
        }
        .frame(width: viewSize, height: viewSize)
    }
}

struct AlbumArtwork: View {
    let album: AlbumRecord
    let viewSize: CGFloat
    private let imageCache: ImageCache?
    private let displayScaleOverride: CGFloat?

    @Environment(\.artworkProvider) private var artworkProvider
    @Environment(\.displayScale) private var environmentDisplayScale
    @State private var loader: AlbumArtworkLoader

    init(
        album: AlbumRecord,
        viewSize: CGFloat,
        imageCache: ImageCache? = nil,
        loader: AlbumArtworkLoader = AlbumArtworkLoader(),
        displayScale: CGFloat? = nil
    ) {
        self.album = album
        self.viewSize = viewSize
        self.imageCache = imageCache
        self.displayScaleOverride = displayScale
        _loader = State(initialValue: loader)
    }

    var body: some View {
        let scale = displayScaleOverride ?? environmentDisplayScale
        let pixelSize = Int((viewSize * scale).rounded())
        let loadKey = AlbumArtworkLoadKey(albumID: album.id, pixelSize: pixelSize)
        AlbumArtworkContent(phase: loader.phase(for: loadKey), viewSize: viewSize)
            .task(id: loadKey) {
                let cache = imageCache ?? ImageCache(artworkProvider: artworkProvider)
                await loader.load(key: loadKey) {
                    await cache.loadImage(albumID: album.id.rawValue, size: pixelSize)
                }
            }
    }
}

struct LayoutMenu: View {
    @Bindable var viewModel: HomeViewModel

    enum Option: String, CaseIterable, Identifiable, Codable {
        var id: String { rawValue }

        case grid = "Grid"
        case list = "List"
    }

    var body: some View {
        Section {
            ForEach(LayoutMenu.Option.allCases) { option in
                Button {
                    viewModel.setLayout(option)
                } label: {
                    HStack {
                        if viewModel.currentLayout == option {
                            Image(systemName: "checkmark")
                        }
                        Text(option.rawValue)
                    }
                }
            }
        }
    }
}

#Preview {
    let deps = AppDependencies.preview()
    let layoutViewModel = HomeViewModel.preview(dependencies: deps)
    LayoutMenu(viewModel: layoutViewModel)
    ListLayout(
        store: layoutViewModel.store,
        playback: deps.playbackController,
        selection: layoutViewModel.selection,
        onPlaybackFailed: { _ in }
    )
    .environment(\.artworkProvider, deps.artworkProvider)
    GridLayout(
        store: layoutViewModel.store,
        playback: deps.playbackController,
        selection: layoutViewModel.selection,
        onPlaybackFailed: { _ in }
    )
    .environment(\.artworkProvider, deps.artworkProvider)
}

