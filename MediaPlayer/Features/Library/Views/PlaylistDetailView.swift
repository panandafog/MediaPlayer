//
//  PlaylistDetailView.swift
//  MediaPlayer
//
//

import MusicKit
import SwiftUI

struct PlaylistDetailView: View {
    let playlist: Playlist
    let player: MusicPlayerViewModel

    @StateObject private var viewModel: PlaylistDetailViewModel

    init(
        playlist: Playlist,
        player: MusicPlayerViewModel
    ) {
        self.playlist = playlist
        self.player = player
        _viewModel = StateObject(
            wrappedValue: PlaylistDetailViewModel(playlist: playlist)
        )
    }

    var body: some View {
        content
            .navigationTitle(playlist.name)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Queue", systemImage: "text.badge.plus") {
                        QueueActions(player: player, songs: viewModel.songs, playlistID: playlist.id.rawValue)
                    }
                    .disabled(viewModel.songs.isEmpty)
                }
            }
            .task {
                await viewModel.load()
            }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading, viewModel.songs.isEmpty {
            ProgressView("Loading playlist...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage = viewModel.errorMessage {
            ContentUnavailableView {
                Label("Could Not Load Playlist", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") {
                    Task {
                        await viewModel.reload()
                    }
                }
            }
        } else if viewModel.songs.isEmpty {
            ContentUnavailableView(
                "No Songs in This Playlist",
                systemImage: "music.note.list",
                description: Text("This player currently shows songs from your playlists.")
            )
        } else {
            SongListView(
                songs: viewModel.songs,
                context: .playlist,
                playlistID: playlist.id.rawValue,
                player: player,
                isLoading: viewModel.isLoading
            )
        }
    }
}
