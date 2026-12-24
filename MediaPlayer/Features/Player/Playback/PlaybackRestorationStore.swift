import Foundation
import MusicKit

struct PlaybackRestorationSnapshot: Equatable {
    let queueSongIDs: [MusicItemID]
    let currentIndex: Int
    let playbackTime: TimeInterval
    var mode = PlaybackMode()
    var originalIndices: [Int] = []
    var sources: [Int: PlaylistPosition] = [:]

    func restore<Track>(lookup: (MusicItemID) -> Track?) -> PlaybackQueue<Track>? {
        PlaybackQueue(
            restoring: queueSongIDs.map(lookup), index: currentIndex,
            mode: mode, originalIndices: originalIndices, sources: sources
        )
    }
}

@MainActor
final class PlaybackRestorationStore {
    private struct SavedQueue: Codable {
        let revision: UUID
        let songs: [String]
        let index: Int
        let mode: PlaybackMode
        let originalIndices: [Int]
        let sources: [Int: PlaylistPosition]?
    }

    private struct Cursor: Codable {
        let revision: UUID
        let index: Int
        let time: TimeInterval
    }

    private let defaults: UserDefaults
    private let keyPrefix = "playback.restoration."
    private let file: URL
    private var revision: UUID?

    init(defaults: UserDefaults = .standard, directory: URL = URL.applicationSupportDirectory) {
        self.defaults = defaults
        file = directory.appending(path: "Trackfold/PlaybackQueue.json")
    }

    func load() -> PlaybackRestorationSnapshot? {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(SavedQueue.self, from: data),
              saved.songs.indices.contains(saved.index) else {
            return legacySnapshot()
        }
        revision = saved.revision
        let cursor = defaults.data(forKey: keyPrefix + "cursor")
            .flatMap { try? JSONDecoder().decode(Cursor.self, from: $0) }
        let valid = cursor.flatMap {
            $0.revision == saved.revision && saved.songs.indices.contains($0.index) ? $0 : nil
        }
        return PlaybackRestorationSnapshot(
            queueSongIDs: saved.songs.map(MusicItemID.init(rawValue:)),
            currentIndex: valid?.index ?? saved.index,
            playbackTime: max(0, valid?.time ?? 0),
            mode: saved.mode,
            originalIndices: saved.originalIndices,
            sources: saved.sources ?? [:]
        )
    }

    private func legacySnapshot() -> PlaybackRestorationSnapshot? {
        guard let current = defaults.string(forKey: keyPrefix + "currentSongID") else { return nil }
        var songs = defaults.stringArray(forKey: keyPrefix + "queueSongIDs") ?? []
        if !songs.contains(current) { songs = [current] }
        let time = defaults.double(forKey: keyPrefix + "playbackTime")
        return PlaybackRestorationSnapshot(
            queueSongIDs: songs.map(MusicItemID.init(rawValue:)),
            currentIndex: songs.firstIndex(of: current) ?? 0,
            playbackTime: time.isFinite ? max(0, time) : 0
        )
    }

    func save(_ snapshot: PlaybackRestorationSnapshot) throws {
        let saved = SavedQueue(
            revision: UUID(), songs: snapshot.queueSongIDs.map(\.rawValue),
            index: snapshot.currentIndex, mode: snapshot.mode, originalIndices: snapshot.originalIndices,
            sources: snapshot.sources.isEmpty ? nil : snapshot.sources
        )
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        revision = saved.revision
        savePosition(index: saved.index, time: snapshot.playbackTime)
        for key in ["queueSongIDs", "currentSongID", "playbackTime"] {
            defaults.removeObject(forKey: keyPrefix + key)
        }
    }

    // Progress ticks should never rewrite a large playlist.
    func savePosition(index: Int, time: TimeInterval) {
        guard let revision else { return }
        let cursor = Cursor(revision: revision, index: index, time: time.isFinite ? max(0, time) : 0)
        if let data = try? JSONEncoder().encode(cursor) {
            defaults.set(data, forKey: keyPrefix + "cursor")
        }
    }
}
