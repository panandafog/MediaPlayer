//
//  SongListView.swift
//  MediaPlayer
//
//

import MusicKit
import SwiftUI

struct SongListView: View {
    @EnvironmentObject private var library: MusicLibraryViewModel
    @State private var selectedSong: Song?
    @State private var selection: SongSelection?
    @State private var highlightedIndex: Int?
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @AppStorage(PlayerSettingsKey.songListFieldOrder)
    private var storedFieldOrder = "releaseYear,genre,playCount,dateAdded,lastPlayed"
    @AppStorage(PlayerSettingsKey.songListEnabledFields)
    private var storedEnabledFields = "releaseYear,genre"
    @AppStorage(PlayerSettingsKey.songListShowsAlbum)
    private var showsAlbum = true
    @AppStorage(PlayerSettingsKey.songListShowsDuration)
    private var showsDuration = true
    @AppStorage(PlayerSettingsKey.songListShowsInfoButton)
    private var showsInfoButton = true

    let songs: [Song]
    let isLibraryRoot: Bool
    let useFullLibrary: Bool
    let context: SongListContext
    let playlistID: String?
    let player: MusicPlayerViewModel
    let isLoading: Bool

    init(
        songs: [Song],
        isLibraryRoot: Bool = false,
        useFullLibrary: Bool = false,
        context: SongListContext = .library,
        playlistID: String? = nil,
        player: MusicPlayerViewModel,
        isLoading: Bool = false
    ) {
        self.songs = songs
        self.isLibraryRoot = isLibraryRoot
        self.useFullLibrary = useFullLibrary
        self.context = context
        self.playlistID = playlistID
        self.player = player
        self.isLoading = isLoading
    }

    var body: some View {
        GeometryReader { geometry in
            let enabled = SongListField.enabled(from: storedEnabledFields)
            let orderedFields = SongListField.order(from: storedFieldOrder)
                .filter { enabled.contains($0) }
            let layout = SongListLayout(
                availableWidth: geometry.size.width,
                textScale: textScale,
                context: context,
                orderedFields: orderedFields,
                showsAlbum: showsAlbum,
                showsDuration: showsDuration,
                showsInfoButton: showsInfoButton
            )

            ScrollViewReader { proxy in
                songList(layout: layout)
                    .task(id: pendingReveal) {
                        guard let request = pendingReveal,
                              let index = songs.firstIndex(where: { $0.id == request.songID }) else { return }
                        selection = nil
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo(index, anchor: .center)
                        highlightedIndex = index
                        library.finishReveal()
                    }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(selection == nil ? "Select" : "Done",
                       systemImage: selection == nil ? "checkmark.circle" : "checkmark.circle.fill") {
                    selection = selection == nil ? SongSelection() : nil
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let selection { selectionBar(selection) }
        }
        .onChange(of: library.revision) { selection = nil }
        .onChange(of: library.section) { selection = nil }
        .onChange(of: library.searchText) { selection = nil }
        .onChange(of: library.sortOption) { selection = nil }
        .onChange(of: songs.count) { selection = nil }
        .task(id: highlightedIndex) {
            guard highlightedIndex != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            highlightedIndex = nil
        }
        .sheet(item: $selectedSong) { song in
            TrackDetailsView(song: song)
        }
    }

    private var pendingReveal: MusicLibraryViewModel.SongReveal? {
        isLibraryRoot && library.section == .songs && !library.isFiltering ? library.revealRequest : nil
    }

    private func songList(layout: SongListLayout) -> some View {
        List {
            if layout.density == .expanded {
                SongListColumnHeader(layout: layout)
                    .listRowSeparator(.hidden)
                    .accessibilityHidden(true)
            }

            ForEach(songs.enumerated(), id: \.offset) { index, song in
                let favorite = library.preferences.favorites.contains(song.id.rawValue)
                HStack(spacing: 8) {
                    SongRow(
                        song: song,
                        favorite: favorite,
                        layout: layout,
                        context: context,
                        source: playlistID.map { PlaylistPosition(playlistID: $0, index: index) },
                        currentSongState: player.currentSongState,
                        selected: selection.map { $0.contains(index, id: song.id) },
                        onPlay: { activate(index) }
                    )

                    if layout.showsInfoButton {
                        Button {
                            selectedSong = song
                        } label: {
                            Image(systemName: "info.circle")
                                .frame(width: 32, height: 44)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Track info: \(song.title)")
                    }
                }
                .listRowBackground(highlightedIndex == index ? Color.accentColor.opacity(0.18) : nil)
                .contextMenu {
                    Button(favorite ? "Remove from Favorites" : "Add to Favorites",
                           systemImage: favorite ? "star.slash" : "star") {
                        library.toggleFavorite(song.id)
                    }
                    QueueActions(player: player, songs: [song])
                    Divider()
                    Button {
                        selectedSong = song
                    } label: {
                        Label("Track Info", systemImage: "info.circle")
                    }
                }
            }

            if isLoading {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
        }
        .listStyle(.plain)
        .avoidsPlayerAccessory()
    }

    private func activate(_ index: Int) {
#if os(macOS)
        let flags = NSEvent.modifierFlags
        let extend = flags.contains(.shift)
        if selection == nil && (flags.contains(.command) || extend) { selection = SongSelection() }
#else
        let extend = false
#endif
        if selection != nil {
            selection?.toggle(index, in: songs, extending: extend)
            return
        }
        let queue = useFullLibrary ? library.sortedSongs : songs
        let position = useFullLibrary ? queue.firstIndex { $0.id == songs[index].id } : index
        if let position {
            Task { await player.play(at: position, in: queue, playlistID: playlistID) }
        }
    }

    private func selectionBar(_ selection: SongSelection) -> some View {
        HStack {
            Text("\(selection.count) selected").font(.callout.monospacedDigit())
            Spacer()
            Button(selection.count == songs.count ? "Clear" : "Select All") {
                if selection.count == songs.count {
                    self.selection = SongSelection()
                } else {
                    self.selection?.selectAll(songs)
                }
            }
            Menu("Actions", systemImage: "ellipsis.circle") {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    enqueueSelection(selection, at: .next)
                }
                Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") {
                    enqueueSelection(selection, at: .last)
                }
                Divider()
                Button("Add to Favorites", systemImage: "star") { favoriteSelection(selection, enabled: true) }
                Button("Remove from Favorites", systemImage: "star.slash") { favoriteSelection(selection, enabled: false) }
            }
            .disabled(selection.count == 0)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func enqueueSelection(_ selection: SongSelection, at placement: QueuePlacement) {
        let tracks = selection.ordered(in: songs)
        self.selection = nil
        Task { await player.enqueue(tracks, at: placement) }
    }

    private func favoriteSelection(_ selection: SongSelection, enabled: Bool) {
        let ids = Set(selection.ordered(in: songs).map { $0.id.rawValue })
        self.selection = nil
        if !ids.isEmpty { library.setFavorites(ids, enabled: enabled) }
    }
}

private struct SongListColumnHeader: View {
    let layout: SongListLayout

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: LibraryRowMetrics.spacing) {
                Color.clear
                    .frame(width: LibraryRowMetrics.artworkSize, height: 1)

                Text("Track")
                    .frame(maxWidth: .infinity, alignment: .leading)

                if layout.showsAlbumColumn {
                    Text("Album")
                        .frame(width: layout.albumColumnWidth, alignment: .leading)
                }

                ForEach(layout.fields) { field in
                    Text(field.title)
                        .frame(width: layout.width(for: field), alignment: .leading)
                }

                Color.clear
                    .frame(width: LibraryRowMetrics.currentSongIndicatorWidth, height: 1)

                if layout.showsDuration {
                    Text("Time")
                        .frame(width: 44, alignment: .trailing)
                }
            }
            .frame(maxWidth: .infinity)

            if layout.showsInfoButton {
                Color.clear
                    .frame(width: 32, height: 1)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
