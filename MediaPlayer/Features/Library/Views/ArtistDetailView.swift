//
//  ArtistDetailView.swift
//  MediaPlayer
//
//

import MusicKit
import SwiftUI

struct ArtistDetailView: View {
#if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var tagEditor: TagEditorModel
#endif
    let artist: LibraryArtist
    let player: MusicPlayerViewModel

    @State private var section: ArtistLibrarySection = .songs

    var body: some View {
        Group {
            switch section {
            case .songs:
                SongListView(
                    songs: artist.songs,
                    context: .artist(artist.name),
                    player: player
                )
            case .albums:
                List(artist.albums) { album in
                    NavigationLink(value: LibraryNavigationDestination.album(album.id)) {
                        AlbumRow(album: album)
                    }
                    .contextMenu {
                        PinAlbumButton(album: album)
                        QueueActions(player: player, songs: album.songs)
                    }
                }
                .listStyle(.plain)
                .avoidsPlayerAccessory()
            }
        }
        .navigationTitle(artist.name)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Artist Options", systemImage: "ellipsis.circle") {
                    PinArtistButton(artist: artist)
                    QueueActions(player: player, songs: artist.songs)
                }
                .disabled(artist.songs.isEmpty)
            }
#if os(macOS)
            ToolbarItem(placement: .primaryAction) {
                Button("Edit Artist", systemImage: "pencil") {
                    tagEditor.open(.artist(artist.name))
                    openWindow(id: TagEditorModel.windowID)
                }
            }
#endif
            ToolbarItem(placement: .primaryAction) {
                ArtistLibraryMenu(selection: $section)
            }
        }
    }
}
