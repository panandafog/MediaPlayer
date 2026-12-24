import MusicKit

/// An occurrence in a playlist is distinct from other rows of the same song.
struct SongSelection {
    private var rows: [Int: MusicItemID] = [:]
    private var anchor: Int?

    var count: Int { rows.count }

    func contains(_ index: Int, id: MusicItemID) -> Bool {
        rows[index] == id
    }

    mutating func toggle(_ index: Int, in songs: [Song], extending: Bool = false) {
        guard songs.indices.contains(index) else { return }
        if extending, let anchor, songs.indices.contains(anchor) {
            for i in min(index, anchor)...max(index, anchor) {
                rows[i] = songs[i].id
            }
        } else {
            anchor = index
            rows[index] = contains(index, id: songs[index].id) ? nil : songs[index].id
        }
    }

    mutating func selectAll(_ songs: [Song]) {
        rows = Dictionary(uniqueKeysWithValues: songs.enumerated().map { ($0.offset, $0.element.id) })
        anchor = nil
    }

    func ordered(in songs: [Song]) -> [Song] {
        let indices = rows.keys.sorted()
        guard indices.allSatisfy({ songs.indices.contains($0) && songs[$0].id == rows[$0] }) else { return [] }
        return indices.map { songs[$0] }
    }
}
