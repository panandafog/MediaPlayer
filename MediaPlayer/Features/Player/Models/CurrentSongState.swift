import Combine
import MusicKit

@MainActor
final class CurrentSongState: ObservableObject {
    @Published private var songID: MusicItemID?
    @Published private var source: PlaylistPosition?

    func update(to songID: MusicItemID?, source: PlaylistPosition?) {
        if self.songID != songID { self.songID = songID }
        if self.source != source { self.source = source }
    }

    func isCurrent(_ id: MusicItemID, at row: PlaylistPosition?) -> Bool {
        guard songID == id else { return false }
        guard let row, let source, row.playlistID == source.playlistID else { return true }
        return row.index == source.index
    }
}
