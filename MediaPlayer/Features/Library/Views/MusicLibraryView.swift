//
//  MusicLibraryView.swift
//  MediaPlayer
//
//

import MusicKit
import SwiftUI

struct MusicLibraryView: View {
    @ObservedObject var library: MusicLibraryViewModel
    let player: MusicPlayerViewModel

    var body: some View {
        libraryContent
    }

    @ViewBuilder
    private var libraryContent: some View {
        switch library.authorizationStatus {
        case .notDetermined:
            PermissionView {
                Task {
                    await library.requestAuthorization()
                }
            }
        case .denied:
            AccessUnavailableView(
                title: "Music Library Access Denied",
                message: "Allow Music access in Settings under Privacy & Security > Media & Apple Music, then return to the app.",
                actionTitle: "Open Settings",
                action: AppSettingsOpener.open
            )
        case .restricted:
            AccessUnavailableView(
                title: "Music Library Access Restricted",
                message: "System restrictions prevent access to your Music library."
            )
        case .authorized:
            authorizedContent
        @unknown default:
            AccessUnavailableView(
                title: "Music Library Unavailable",
                message: "The app could not determine the Music access status."
            )
        }
    }

    @ViewBuilder
    private var authorizedContent: some View {
        if library.isEmpty, library.isLoading {
            ProgressView("Loading your music library...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if library.isEmpty {
            ContentUnavailableView(
                "Your Music Library Is Empty",
                systemImage: "music.note.list",
                description: Text("Add music or playlists in the Music app, then refresh your library.")
            )
        } else {
            sectionContent
        }
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch library.section {
        case .songs, .favorites, .recentlyPlayed, .recentlyAdded:
            if library.results.songs.isEmpty {
                noMatchesView
            } else {
                SongListView(
                    songs: library.results.songs,
                    isLibraryRoot: true,
                    useFullLibrary: library.section == .songs && !library.searchText.isEmpty,
                    player: player,
                    isLoading: library.isLoading
                )
            }
        case .artists:
            if library.results.artists.isEmpty {
                noMatchesView
            } else {
                List {
                    ForEach(library.results.artists) { artist in
                        NavigationLink(value: LibraryNavigationDestination.artist(artist.id)) {
                            ArtistRow(artist: artist)
                            if library.preferences.pinnedArtists.contains(artist.id) {
                                Spacer()
                                Image(systemName: "pin.fill").foregroundStyle(.tint).accessibilityLabel("Pinned")
                            }
                        }
                        .contextMenu {
                            PinArtistButton(artist: artist)
                            QueueActions(player: player, songs: artist.songs)
                        }
                    }

                    loadingFooter
                }
                .listStyle(.plain)
                .avoidsPlayerAccessory()
            }
        case .albums:
            if library.results.albums.isEmpty {
                noMatchesView
            } else {
                List {
                    ForEach(library.results.albums) { album in
                        NavigationLink(value: LibraryNavigationDestination.album(album.id)) {
                            AlbumRow(album: album)
                            if library.preferences.pinnedAlbums.contains(album.id) {
                                Spacer()
                                Image(systemName: "pin.fill").foregroundStyle(.tint).accessibilityLabel("Pinned")
                            }
                        }
                        .contextMenu {
                            PinAlbumButton(album: album)
                            QueueActions(player: player, songs: album.songs)
                        }
                    }

                    loadingFooter
                }
                .listStyle(.plain)
                .avoidsPlayerAccessory()
            }
        case .years, .genres:
            if library.results.buckets.isEmpty {
                noMatchesView
            } else {
                List(library.results.buckets) { bucket in
                    NavigationLink(value: LibraryNavigationDestination.bucket(library.section, bucket.id)) {
                        HStack(spacing: LibraryRowMetrics.spacing) {
                            SongArtwork(artwork: bucket.songs.first?.artwork, size: LibraryRowMetrics.artworkSize)
                            Text(bucket.title)
                            Spacer()
                            Text(LibraryItemCountFormatter.tracks(bucket.songs.count))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu { QueueActions(player: player, songs: bucket.songs) }
                }
                .listStyle(.plain)
                .avoidsPlayerAccessory()
            }
        case .smartPlaylists:
            SmartPlaylistsView(player: player)
        case .playlists:
            if library.results.playlists.isEmpty {
                noMatchesView
            } else {
                List {
                    ForEach(library.results.playlists) { playlist in
                        NavigationLink(value: LibraryNavigationDestination.playlist(playlist.id)) {
                            PlaylistRow(playlist: playlist)
                        }
                        .contextMenu { QueueActions(player: player, playlist: playlist) }
                    }

                    loadingFooter
                }
                .listStyle(.plain)
                .avoidsPlayerAccessory()
            }
        }
    }

    @ViewBuilder
    private var noMatchesView: some View {
        if library.isFiltering {
            ProgressView()
        } else if !library.searchText.isEmpty {
            ContentUnavailableView.search(text: library.searchText)
        } else if library.section == .favorites {
            ContentUnavailableView("No Favorites", systemImage: "star",
                description: Text("Choose Add to Favorites from a song’s menu. Favorites are saved in Trackfold on this device."))
        } else if library.section == .recentlyPlayed {
            ContentUnavailableView("No Recent Plays", systemImage: "clock",
                description: Text("Play a song to see it here."))
        } else {
            ContentUnavailableView("No Items", systemImage: library.section.systemImage)
        }
    }

    @ViewBuilder
    private var loadingFooter: some View {
        if library.isLoading {
            HStack {
                Spacer()
                ProgressView()
                Spacer()
            }
        }
    }
}
