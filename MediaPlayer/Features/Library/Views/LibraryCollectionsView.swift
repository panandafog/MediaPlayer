import MusicKit
import SwiftUI

struct PinAlbumButton: View {
    @EnvironmentObject private var library: MusicLibraryViewModel
    let album: LibraryAlbum

    var body: some View {
        let pinned = library.preferences.pinnedAlbums.contains(album.id)
        Button(pinned ? "Unpin Album" : "Pin Album", systemImage: pinned ? "pin.slash" : "pin") {
            library.toggleAlbumPin(album.id)
        }
    }
}

struct PinArtistButton: View {
    @EnvironmentObject private var library: MusicLibraryViewModel
    let artist: LibraryArtist

    var body: some View {
        let pinned = library.preferences.pinnedArtists.contains(artist.id)
        Button(pinned ? "Unpin Artist" : "Pin Artist", systemImage: pinned ? "pin.slash" : "pin") {
            library.toggleArtistPin(artist.id)
        }
    }
}

struct LibraryBucketView: View {
    @EnvironmentObject private var library: MusicLibraryViewModel
    let section: MusicLibrarySection
    let id: String
    let player: MusicPlayerViewModel

    var body: some View {
        if let bucket = library.bucket(id: id, section: section) {
            CollectionTracks(title: bucket.title, songs: bucket.songs, player: player)
        } else {
            ContentUnavailableView("Collection Unavailable", systemImage: section.systemImage)
        }
    }
}

private struct CollectionTracks: View {
    let title: String
    let songs: [Song]
    let player: MusicPlayerViewModel

    var body: some View {
        SongListView(songs: songs, player: player)
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Queue", systemImage: "text.badge.plus") {
                        QueueActions(player: player, songs: songs)
                    }
                    .disabled(songs.isEmpty)
                }
            }
    }
}

struct SmartPlaylistsView: View {
    @EnvironmentObject private var library: MusicLibraryViewModel
    let player: MusicPlayerViewModel
    @State private var draft: SmartPlaylist?
    @State private var pendingDelete: SmartPlaylist?

    var body: some View {
        List {
            Button("New Smart Playlist", systemImage: "plus.circle") { draft = SmartPlaylist() }
            ForEach(library.results.smartPlaylists) { playlist in
                NavigationLink(value: LibraryNavigationDestination.smartPlaylist(playlist.id)) {
                    Label(playlist.name, systemImage: "sparkles")
                }
                .contextMenu {
                    Button("Edit Rules", systemImage: "pencil") { draft = playlist }
                    Button("Delete Playlist", systemImage: "trash", role: .destructive) {
                        pendingDelete = playlist
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) { pendingDelete = playlist }
                    Button("Edit") { draft = playlist }
                }
            }
            if library.results.smartPlaylists.isEmpty {
                Text(library.preferences.smartPlaylists.isEmpty
                     ? "Create a playlist that updates automatically as your library changes."
                     : "No matching smart playlists.")
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.plain)
        .avoidsPlayerAccessory()
        .sheet(item: $draft) { SmartPlaylistEditor(playlist: $0) }
        .confirmationDialog(
            "Delete “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible, presenting: pendingDelete
        ) { playlist in
            Button("Delete Playlist", role: .destructive) { library.deletePlaylist(playlist.id) }
        } message: { _ in
            Text("All songs will stay in your library.")
        }
    }
}

private struct RuleEvaluation: Equatable {
    let playlist: SmartPlaylist
    let revision: Int
    let favorites: Set<String>
}

struct SmartPlaylistDetail: View {
    @EnvironmentObject private var library: MusicLibraryViewModel
    let id: UUID
    let player: MusicPlayerViewModel
    @State private var draft: SmartPlaylist?
    @State private var songs: [Song]?

    var body: some View {
        if let playlist = library.preferences.smartPlaylists.first(where: { $0.id == id }) {
            Group {
                if let songs {
                    if songs.isEmpty {
                        ContentUnavailableView("No Matching Songs", systemImage: "sparkles",
                            description: Text("Edit the rules to include more songs."))
                    } else {
                        CollectionTracks(title: playlist.name, songs: songs, player: player)
                    }
                } else {
                    ProgressView()
                }
            }
            .navigationTitle(playlist.name)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit Rules", systemImage: "pencil") { draft = playlist }
                }
            }
            .sheet(item: $draft) { SmartPlaylistEditor(playlist: $0) }
            .task(id: RuleEvaluation(playlist: playlist, revision: library.revision, favorites: library.preferences.favorites)) {
                let matches = await library.songs(for: playlist)
                if !Task.isCancelled { songs = matches }
            }
        } else {
            ContentUnavailableView("Playlist Unavailable", systemImage: "sparkles")
        }
    }
}

private struct SmartPlaylistEditor: View {
    @EnvironmentObject private var library: MusicLibraryViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: SmartPlaylist
    @State private var firstYear: String
    @State private var lastYear: String
    @State private var plays: String
    @State private var count: Int?

    init(playlist: SmartPlaylist) {
        _draft = State(initialValue: playlist)
        _firstYear = State(initialValue: playlist.firstYear.map(String.init) ?? "")
        _lastYear = State(initialValue: playlist.lastYear.map(String.init) ?? "")
        _plays = State(initialValue: playlist.minimumPlays.map(String.init) ?? "")
    }

    private var rule: SmartPlaylist {
        var rule = draft
        rule.firstYear = firstYear.isEmpty ? nil : (Int(firstYear) ?? -1)
        rule.lastYear = lastYear.isEmpty ? nil : (Int(lastYear) ?? -1)
        rule.minimumPlays = plays.isEmpty ? nil : (Int(plays) ?? -1)
        return rule
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Playlist") {
                    TextField("Name", text: $draft.name)
                }
                Section("Match all conditions") {
                    TextField("Search terms", text: $draft.query)
                    TextField("Genre", text: $draft.genre)
                    TextField("From year", text: $firstYear)
                    TextField("Through year", text: $lastYear)
                    TextField("Minimum plays", text: $plays)
                    Toggle("Favorites only", isOn: $draft.favoritesOnly)
                }
                Section {
                    if !rule.isValid && !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Check the year range and enter a nonnegative play count.").foregroundStyle(.red)
                    } else if let count {
                        Text(LibraryItemCountFormatter.tracks(count))
                    }
                    Text("Leave fields empty to include all values. This playlist is saved in Trackfold on this device.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Smart Playlist")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        library.savePlaylist(rule)
                        dismiss()
                    }
                    .disabled(!rule.isValid)
                }
            }
            .task(id: RuleEvaluation(playlist: rule, revision: library.revision, favorites: library.preferences.favorites)) {
                count = nil
                do { try await Task.sleep(for: .milliseconds(130)) } catch { return }
                let matches = await library.songs(for: rule)
                if !Task.isCancelled { count = matches.count }
            }
        }
#if os(macOS)
        .frame(minWidth: 420, minHeight: 510)
#endif
    }
}
