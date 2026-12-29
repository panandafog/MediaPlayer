#if os(macOS)
import AppKit
import MusicKit
import SwiftUI

struct MacMiniPlayer: View {
    static let windowID = "mini-player"

    @Environment(\.openWindow) private var openWindow
    @ObservedObject var player: MusicPlayerViewModel
    @ObservedObject var library: MusicLibraryViewModel
    let navigation: MainWindowNavigation
    var inMenuBar = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                if let track = player.currentTrack {
                    PlayerTrackArtwork(track: track, size: 52, cornerRadius: 10)
                } else {
                    SongArtwork(artwork: nil, size: 52, cornerRadius: 10)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(player.currentTrack?.title ?? "Trackfold")
                        .font(.headline)
                    Text(player.currentTrack?.artistName ?? "Choose a song to start")
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let song = player.currentSong {
                    let favorite = library.preferences.favorites.contains(song.id.rawValue)
                    Button(favorite ? "Remove from Favorites" : "Add to Favorites",
                           systemImage: favorite ? "star.fill" : "star") {
                        library.toggleFavorite(song.id)
                    }
                    .foregroundStyle(favorite ? Color.accentColor : Color.secondary)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                }
            }

            if let song = player.currentTrack {
                MiniProgress(time: player.playbackTime, duration: song.duration, onSeek: player.seek)
                    .id(song.id)
            }

            HStack(spacing: 16) {
                Button("Quick Search", systemImage: "magnifyingglass") { open(QuickSearchView.windowID) }
                    .help("Quick Search")
                Spacer()
                Button("Previous", systemImage: "backward.fill") { Task { await player.skipToPreviousSong() } }
                    .disabled(player.currentTrack == nil)
                Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                    if player.currentTrack == nil { open(QuickSearchView.windowID) }
                    else { Task { await player.togglePlayback() } }
                }
                .font(.title2)
                .frame(width: 34, height: 34)
                .background(.quaternary, in: Circle())
                Button("Next", systemImage: "forward.fill") { Task { await player.skipToNextSong() } }
                    .disabled(player.currentTrack == nil)
                Spacer()
                Menu("More", systemImage: "ellipsis.circle") {
                    Button("Show Current Song", systemImage: "scope") {
                        navigation.send(.revealSong)
                        open(MainWindowNavigation.windowID)
                    }
                    .disabled(player.currentTrack == nil)
                    SleepTimerMenu(player: player)
                    Divider()
                    Button("Library", systemImage: "music.note.list") { open(MainWindowNavigation.windowID) }
                    Button("Player", systemImage: "macwindow") { open(PlayerWindow.id) }
                    if inMenuBar {
                        Button("Mini Player", systemImage: "pip") { open(Self.windowID) }
                        Divider()
                        Button("Quit Trackfold") { NSApplication.shared.terminate(nil) }
                    }
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .font(.title3)
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(width: 330)
    }

    private func open(_ id: String) {
        openWindow(id: id)
        NSApp.activate()
    }
}

private struct MiniProgress: View {
    @ObservedObject var time: PlaybackTimeState
    let duration: TimeInterval?
    let onSeek: (TimeInterval) -> Void

    var body: some View {
        PlaybackProgressSlider(playbackTime: time.value, duration: duration, onSeek: onSeek)
            .controlSize(.small)
    }
}

struct PlaybackCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var player: MusicPlayerViewModel
    let navigation: MainWindowNavigation

    var body: some Commands {
        CommandMenu("Playback") {
            Button("Quick Search…") { openWindow(id: QuickSearchView.windowID) }
                .keyboardShortcut("k", modifiers: .command)
            Button("Mini Player") { openWindow(id: MacMiniPlayer.windowID) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Button("Show Current Song") { send(.revealSong) }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(player.currentTrack == nil)
            Divider()
            Button("Back") { send(.back) }
                .keyboardShortcut("[", modifiers: .command)
            Button("Forward") { send(.forward) }
                .keyboardShortcut("]", modifiers: .command)
            Divider()
            Group {
                Button(player.isPlaying ? "Pause" : "Play") { Task { await player.togglePlayback() } }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Previous Track") { Task { await player.skipToPreviousSong() } }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Next Track") { Task { await player.skipToNextSong() } }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button(player.playbackMode.shuffle ? "Turn Off Shuffle" : "Turn On Shuffle") {
                    var mode = player.playbackMode
                    mode.shuffle.toggle()
                    player.setPlaybackMode(mode)
                }
                .keyboardShortcut("s", modifiers: [.command, .option])
                SleepTimerMenu(player: player)
            }
            .disabled(player.currentTrack == nil)
        }
    }

    private func send(_ action: MainWindowNavigation.Action) {
        navigation.send(action)
        openWindow(id: MainWindowNavigation.windowID)
    }
}
#endif
