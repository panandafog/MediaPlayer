//
//  LibraryNavigationDestination.swift
//  MediaPlayer
//
//

import MusicKit
import SwiftUI

enum LibraryNavigationDestination: Hashable {
    case artist(LibraryArtist.ID)
    case album(LibraryAlbum.ID)
    case bucket(MusicLibrarySection, String)
    case playlist(MusicItemID)
    case smartPlaylist(UUID)
}

struct LibraryNavigationDestinationView: View {
    let destination: LibraryNavigationDestination
    @ObservedObject var library: MusicLibraryViewModel
    let player: MusicPlayerViewModel

    @ViewBuilder
    var body: some View {
        switch destination {
        case let .bucket(section, id):
            LibraryBucketView(section: section, id: id, player: player)
        case let .smartPlaylist(id):
            SmartPlaylistDetail(id: id, player: player)
        case let .playlist(id):
            if let playlist = library.playlist(id: id) {
                PlaylistDetailView(playlist: playlist, player: player)
                    .id(playlist.id)
            } else {
                unavailableView
            }
        case let .artist(id):
            if let artist = library.artist(id: id) {
                ArtistDetailView(
                    artist: artist,
                    player: player
                )
            } else {
                unavailableView
            }
        case let .album(id):
            if let album = library.album(id: id) {
                AlbumDetailView(
                    album: album,
                    player: player
                )
            } else {
                unavailableView
            }
        }
    }

    private var unavailableView: some View {
        ContentUnavailableView(
            "Item Unavailable",
            systemImage: "music.note",
            description: Text("This item is no longer available in your music library.")
        )
    }
}
