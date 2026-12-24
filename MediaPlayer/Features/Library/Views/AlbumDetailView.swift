//
//  AlbumDetailView.swift
//  MediaPlayer
//
//

import MusicKit
import SwiftUI

struct AlbumDetailView: View {
#if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var tagEditor: TagEditorModel
#endif
    let album: LibraryAlbum
    let player: MusicPlayerViewModel

    var body: some View {
        SongListView(
            songs: album.songs,
            context: .album,
            player: player
        )
        .navigationTitle(album.title)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Album Options", systemImage: "ellipsis.circle") {
                    PinAlbumButton(album: album)
                    QueueActions(player: player, songs: album.songs)
                }
                .disabled(album.songs.isEmpty)
            }
#if os(macOS)
            ToolbarItem(placement: .primaryAction) {
                Button("Edit Album", systemImage: "pencil") {
                    tagEditor.open(.album(title: album.title, artist: album.artistName))
                    openWindow(id: TagEditorModel.windowID)
                }
            }
#endif
        }
    }
}
