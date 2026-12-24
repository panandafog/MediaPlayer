import MusicKit
import SwiftUI

struct QueueActions: View {
    private let enqueue: (QueuePlacement) -> Void

    init(player: MusicPlayerViewModel, songs: [Song], playlistID: String? = nil) {
        enqueue = { placement in
            Task { await player.enqueue(songs, at: placement, playlistID: playlistID) }
        }
    }

    init(player: MusicPlayerViewModel, playlist: Playlist) {
        enqueue = { placement in
            Task { await player.enqueue(playlist, at: placement) }
        }
    }

    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            enqueue(.next)
        }
        Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") {
            enqueue(.last)
        }
    }
}
