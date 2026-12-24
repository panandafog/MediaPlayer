import Foundation
import SwiftUI

struct PlaylistPosition: Codable, Equatable {
    let playlistID: String
    let index: Int
}

enum QueuePlacement {
    case next, last
}

/// The same song can occur many times. Only occurrence IDs identify queue rows.
struct PlaybackQueue<Track> {
    struct Entry: Identifiable, Equatable {
        let id: Int
        var track: Track
        var source: PlaylistPosition?

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    private(set) var entries: [Entry]
    private(set) var index: Int
    private(set) var mode: PlaybackMode
    private var nextID: Int
    private var originalOrder: [Int]

    var current: Entry { entries[index] }
    var upcoming: ArraySlice<Entry> { entries[(index + 1)...] }

    init?(
        _ tracks: [Track], startingAt index: Int, mode: PlaybackMode = PlaybackMode(),
        playlistID: String? = nil
    ) {
        guard tracks.indices.contains(index) else { return nil }
        entries = tracks.enumerated().map { offset, track in
            Entry(id: offset, track: track, source: playlistID.map { PlaylistPosition(playlistID: $0, index: offset) })
        }
        self.index = index
        self.mode = mode
        nextID = tracks.count
        originalOrder = []
        if mode.shuffle {
            originalOrder = Array(tracks.indices)
            // Starting a new shuffled collection includes songs before the selected row.
            entries.insert(entries.remove(at: index), at: 0)
            self.index = 0
            entries = PlaybackQueueOrder.shuffledItems(from: entries, startingAt: 0)
        }
    }

    mutating func select(_ index: Int) {
        guard entries.indices.contains(index) else { return }
        self.index = index
    }

    mutating func updateTracks(_ transform: (Track) -> Track) {
        for i in entries.indices { entries[i].track = transform(entries[i].track) }
    }

    mutating func setMode(_ newMode: PlaybackMode) {
        defer { mode = newMode }
        guard newMode.shuffle != mode.shuffle else { return }
        if newMode.shuffle {
            originalOrder = entries.map(\.id)
            entries = PlaybackQueueOrder.shuffledItems(from: entries, startingAt: index)
        } else {
            // Preserve history, even after skipping or moving tracks in shuffle.
            let future = Dictionary(uniqueKeysWithValues: upcoming.map { ($0.id, $0) })
            entries.replaceSubrange(upcoming.indices, with: originalOrder.compactMap { future[$0] })
            originalOrder = []
        }
    }

    mutating func enqueue(_ tracks: [Track], at placement: QueuePlacement, playlistID: String? = nil) {
        let added = tracks.enumerated().map { offset, track in
            Entry(id: nextID + offset, track: track, source: playlistID.map { PlaylistPosition(playlistID: $0, index: offset) })
        }
        nextID += added.count
        if mode.shuffle {
            if placement == .next {
                let future = Set(upcoming.map(\.id))
                let target = originalOrder.firstIndex(where: future.contains) ?? originalOrder.endIndex
                originalOrder.insert(contentsOf: added.map(\.id), at: target)
            } else {
                originalOrder.append(contentsOf: added.map(\.id))
            }
        }
        entries.insert(contentsOf: added, at: placement == .next ? index + 1 : entries.endIndex)
    }

    mutating func remove(ids: Set<Int>) {
        let removable = ids.intersection(upcoming.map(\.id))
        entries.removeAll { removable.contains($0.id) }
        originalOrder.removeAll(where: removable.contains)
    }

    mutating func move(from offsets: IndexSet, to destination: Int, expectedFirstID: Int? = nil) {
        // A track may finish while the user is dragging.
        if let expectedFirstID, upcoming.first?.id != expectedFirstID { return }
        guard !offsets.isEmpty, offsets.allSatisfy((0..<upcoming.count).contains),
              (0...upcoming.count).contains(destination) else { return }
        let positions = IndexSet(offsets.map { index + 1 + $0 })
        let moved = positions.map { entries[$0].id }
        entries.move(fromOffsets: positions, toOffset: index + 1 + destination)
        guard mode.shuffle, let last = moved.last,
              let end = entries.firstIndex(where: { $0.id == last }) else { return }
        let movedIDs = Set(moved)
        originalOrder.removeAll(where: movedIDs.contains)
        let anchor = entries.dropFirst(end + 1).first?.id
        let target = anchor.flatMap { originalOrder.firstIndex(of: $0) } ?? originalOrder.endIndex
        originalOrder.insert(contentsOf: moved, at: target)
    }

    // Persist the original order as positions in the saved playback order.
    var originalIndices: [Int] {
        guard mode.shuffle else { return [] }
        let positions = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($0.element.id, $0.offset) })
        return originalOrder.compactMap { positions[$0] }
    }

    init?(
        restoring tracks: [Track?], index: Int, mode: PlaybackMode,
        originalIndices: [Int], sources: [Int: PlaylistPosition]
    ) {
        guard tracks.indices.contains(index) else { return nil }
        let remaining = tracks.enumerated().compactMap { position, track in
            track.map { Entry(id: position, track: $0, source: sources[position]) }
        }
        guard !remaining.isEmpty else { return nil }
        entries = remaining
        self.index = remaining.firstIndex { $0.id >= index } ?? remaining.count - 1
        self.mode = mode
        nextID = tracks.count
        originalOrder = []
        if mode.shuffle {
            let ids = Set(remaining.map(\.id))
            let restored = originalIndices.filter(ids.contains)
            originalOrder = restored.count == ids.count && Set(restored) == ids ? restored : remaining.map(\.id)
        }
    }
}
