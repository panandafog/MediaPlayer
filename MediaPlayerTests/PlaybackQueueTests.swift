import Foundation
import MusicKit
import Testing
@testable import PlayerApp

@MainActor
struct PlaybackQueueTests {
    @Test func traversesFullQueueInBothDirections() throws {
        let count = 10_000
        var window = PlaybackQueueWindow.indices(count: count, current: 0, repeating: false)
        for index in Array(0..<count) + (0..<count).reversed() {
            guard window.contains(index) else {
                Issue.record("Lost track \(index) at the edge of \(window)")
                return
            }
            if PlaybackQueueWindow.needsRefill(window, current: index, count: count, repeating: false) {
                window = PlaybackQueueWindow.indices(count: count, current: index, repeating: false)
                #expect(window.count <= 61)
            }
        }
        #expect(window.first == 0)
    }

    @Test func repeatWrapsAtRealEnds() {
        let last = PlaybackQueueWindow.indices(count: 500, current: 499, repeating: true)
        #expect(Array(last[9...12]) == [498, 499, 0, 1])
        let first = PlaybackQueueWindow.indices(count: 62, current: 0, repeating: true)
        #expect(first[9] == 61)
        #expect(Set(first).count == first.count)
        #expect(PlaybackQueueWindow.indices(count: 2, current: 1, repeating: true) == [0, 1])
    }

    @Test func shuffleStartsWithSelectedOccurrenceAndUsesWholeCollection() throws {
        let tracks = Array(0..<1000)
        let mode = PlaybackMode(shuffle: true, repeatMode: .queue)
        var order = try #require(PlaybackQueue(tracks, startingAt: 999, mode: mode))
        #expect(order.current.track == 999)
        #expect(order.upcoming.map(\.track).sorted() == Array(0..<999))
        let shuffled = order.entries
        order.setMode(PlaybackMode(shuffle: true, repeatMode: .one))
        #expect(order.entries == shuffled)
        #expect(order.mode.nativeRepeatMode == .one)
        order.setMode(PlaybackMode(repeatMode: .one))
        #expect(order.current.track == 999)
        #expect(order.upcoming.map(\.track) == Array(0..<999))
    }

    @Test func editsProtectHistoryAndPreserveBatchOrder() throws {
        var order = try #require(PlaybackQueue(["A", "B", "C"], startingAt: 1))
        order.enqueue(["D", "E"], at: .next)
        order.enqueue(["F", "G"], at: .last)
        #expect(order.upcoming.map(\.track) == ["D", "E", "C", "F", "G"])
        order.move(from: IndexSet([0, 1]), to: 5)
        #expect(order.upcoming.map(\.track) == ["C", "F", "G", "D", "E"])
        order.remove(ids: [0, 1, 2, 4])
        #expect(order.entries.map(\.track) == ["A", "B", "F", "G", "D"])
        #expect(order.current.id == 1)
        order.move(from: IndexSet(integer: 10), to: 0)
        order.move(from: IndexSet(integer: 1), to: -1)
        #expect(order.upcoming.map(\.track) == ["F", "G", "D"])
    }

    @Test func staleDragCannotMoveAnotherTrack() throws {
        var order = try #require(PlaybackQueue(["A", "B", "C", "D"], startingAt: 0))
        let first = try #require(order.upcoming.first)
        order.select(1)
        order.move(from: IndexSet(integer: 0), to: 2, expectedFirstID: first.id)
        #expect(order.upcoming.map(\.track) == ["C", "D"])
    }

    @Test func playlistIndicatorFollowsSelectedOccurrence() throws {
        var order = try #require(PlaybackQueue(["A", "B", "A"], startingAt: 2, playlistID: "playlist"))
        let state = CurrentSongState()
        state.update(to: "A", source: order.current.source)
        #expect(!state.isCurrent("A", at: order.entries[0].source))
        #expect(state.isCurrent("A", at: order.entries[2].source))
        #expect(state.isCurrent("A", at: nil))
        order.select(0)
        state.update(to: "A", source: order.current.source)
        #expect(state.isCurrent("A", at: order.entries[0].source))
        #expect(!state.isCurrent("A", at: order.entries[2].source))
    }

    @Test func duplicateSongsHaveIndependentPositions() throws {
        var order = try #require(PlaybackQueue(["A", "B", "A", "A"], startingAt: 2))
        #expect(order.current.id == 2)
        order.enqueue(["A"], at: .next)
        #expect(order.upcoming.map(\.id) == [4, 3])
        order.remove(ids: [4])
        order.select(3)
        #expect(order.current.id == 3)
        #expect(order.upcoming.isEmpty)
        order.select(99)
        #expect(order.current.id == 3)
    }

    @Test func disablingShuffleDoesNotReplayHistoryOrResurrectRemovedTracks() throws {
        var order = try #require(PlaybackQueue(Array(0..<15), startingAt: 3))
        order.setMode(PlaybackMode(shuffle: true))
        order.select(6)
        let played = Array(order.entries.prefix(7))
        let removed = try #require(order.upcoming.first)
        order.remove(ids: [removed.id])
        let remaining = order.upcoming.map(\.track).sorted()
        order.enqueue([18, 19], at: .next)
        order.enqueue([20], at: .last)
        order.setMode(PlaybackMode())
        #expect(Array(order.entries.prefix(7)) == played)
        #expect(order.upcoming.map(\.track) == [18, 19] + remaining + [20])
    }

    @Test func restoresEditedShuffleAndExactDuplicateAfterRelaunch() throws {
        let name = "PlaybackTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        let directory = URL.temporaryDirectory.appending(path: name)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = PlaybackRestorationStore(defaults: defaults, directory: directory)
        var order = try #require(PlaybackQueue(["a", "b", "a", "c", "d", "e"], startingAt: 2))
        order.setMode(PlaybackMode(shuffle: true, repeatMode: .queue))
        order.move(from: IndexSet(integer: 2), to: 0)
        order.enqueue(["a", "x"], at: .next)
        let saved = PlaybackRestorationSnapshot(
            queueSongIDs: order.entries.map { MusicItemID(rawValue: $0.track) },
            currentIndex: 2, playbackTime: 0, mode: order.mode, originalIndices: order.originalIndices,
            sources: [3: PlaylistPosition(playlistID: "playlist", index: 10)]
        )
        try store.save(saved)
        store.savePosition(index: 3, time: 23.5)
        let nextLaunch = PlaybackRestorationStore(defaults: defaults, directory: directory)
        let snapshot = try #require(nextLaunch.load())
        #expect(snapshot.playbackTime == 23.5)
        var restored = try #require(snapshot.restore { $0.rawValue })
        #expect(restored.current.track == "a")
        #expect(restored.index == 3)
        #expect(restored.current.source == saved.sources[3])
        #expect(restored.mode == order.mode)
        #expect(restored.entries.map(\.track) == order.entries.map(\.track))
        order.select(3)
        order.setMode(PlaybackMode())
        restored.setMode(PlaybackMode())
        #expect(restored.entries.map(\.track) == order.entries.map(\.track))
    }

    @Test func skipsMissingSongsAndRejectsBrokenOrder() throws {
        let snapshot = PlaybackRestorationSnapshot(
            queueSongIDs: ["missing", "a", "b", "c"], currentIndex: 2, playbackTime: 50,
            mode: PlaybackMode(shuffle: true), originalIndices: [1, 1, 3, 900]
        )
        var restored = try #require(snapshot.restore { ["a", "c"].contains($0.rawValue) ? $0.rawValue : nil })
        #expect(restored.current.track == "c")
        #expect(restored.current.id != snapshot.currentIndex)
        #expect(restored.originalIndices == [0, 1])
        restored.setMode(PlaybackMode())
        #expect(restored.entries.map(\.track) == ["a", "c"])
        #expect(snapshot.restore { _ -> String? in nil } == nil)
    }

    @Test func migratesLegacyDefaults() throws {
        let name = "PlaybackTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(["a", "b"], forKey: "playback.restoration.queueSongIDs")
        defaults.set("b", forKey: "playback.restoration.currentSongID")
        defaults.set(37, forKey: "playback.restoration.playbackTime")
        let store = PlaybackRestorationStore(defaults: defaults, directory: .temporaryDirectory.appending(path: name))
        let old = try #require(store.load())
        #expect(old.currentIndex == 1)
        #expect(old.playbackTime == 37)
        #expect(old.mode == PlaybackMode())
    }
}
