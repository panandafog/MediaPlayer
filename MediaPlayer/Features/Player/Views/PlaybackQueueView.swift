//
//  PlaybackQueueView.swift
//  MediaPlayer
//
//

import MusicKit
import SwiftUI

struct PlaybackQueueView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var player: MusicPlayerViewModel

    private var endMessage: String {
        switch player.playbackMode.repeatMode {
        case .off: "The queue ends after the current track."
        case .queue: "The queue will start again."
        case .one: "The current track will repeat."
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let currentSong = player.currentTrack {
                    List {
                        Section("Now Playing") {
                            PlaybackQueueRow(
                                song: currentSong,
                                isCurrent: true
                            )
                        }

                        Section("Up Next") {
                            if !player.hasUpcoming {
                                Text(endMessage)
                                    .foregroundStyle(.secondary)
                            } else {
                                let upcoming = player.upcoming
                                ForEach(upcoming) { entry in
                                    Button {
                                        Task {
                                            await player.playFromCurrentQueue(id: entry.id)
                                        }
                                    } label: {
                                        PlaybackQueueRow(song: entry.track)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button("Remove from Queue", systemImage: "trash", role: .destructive) {
                                            player.removeUpcoming(ids: [entry.id])
                                        }
                                    }
                                }
                                .onMove { offsets, destination in
                                    player.moveUpcoming(from: offsets, to: destination, firstID: upcoming.first?.id)
                                }
                                .onDelete { offsets in
                                    let ids = offsets.map { upcoming[upcoming.index(upcoming.startIndex, offsetBy: $0)].id }
                                    player.removeUpcoming(ids: Set(ids))
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                } else {
                    ContentUnavailableView(
                        "Queue Is Empty",
                        systemImage: "list.bullet",
                        description: Text("Choose a track from your library to start playback.")
                    )
                }
            }
            .navigationTitle("Playing Next")
            .toolbar {
#if os(iOS)
                ToolbarItem(placement: .cancellationAction) {
                    EditButton().disabled(!player.hasUpcoming)
                }
#endif
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss.callAsFunction)
                }
            }
        }
        .frame(
            minWidth: Layout.minimumWidth,
            minHeight: Layout.minimumHeight
        )
    }
}

private struct PlaybackQueueRow: View {
    let song: PlayerTrack
    var isCurrent = false

    var body: some View {
        HStack(spacing: Layout.rowSpacing) {
            PlayerTrackArtwork(track: song, size: Layout.artworkSize)

            VStack(alignment: .leading, spacing: Layout.metadataSpacing) {
                Text(song.title)
                    .lineLimit(1)
                Text(song.artistName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: Layout.minimumTrailingSpacing)

            if isCurrent {
                Image(systemName: "speaker.wave.2.fill")
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Now Playing")
            }
        }
        .contentShape(Rectangle())
    }
}

private enum Layout {
    static let minimumWidth: CGFloat = 320
    static let minimumHeight: CGFloat = 360
    static let rowSpacing: CGFloat = 12
    static let artworkSize: CGFloat = 44
    static let metadataSpacing: CGFloat = 3
    static let minimumTrailingSpacing: CGFloat = 8
}
