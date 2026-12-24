import Foundation
import MusicKit
import Testing
@testable import PlayerApp

@MainActor
struct PlayerControlsTests {
    @Test func navigationRestoresSearchAndDropsForwardBranch() {
        var history = LibraryHistory()
        let root = LibraryPage(section: .artists, search: "night")
        let artist = LibraryPage(section: .artists, path: [.artist("Night")], search: "night")
        let album = LibraryPage(section: .albums)
        history.record(from: root, to: artist)
        history.record(from: artist, to: album)
        #expect(history.back(from: album) == artist)
        #expect(history.back(from: artist) == root)
        #expect(!history.canGoBack)
        #expect(history.forward(from: root) == artist)
        history.record(from: artist, to: LibraryPage(section: .years))
        #expect(!history.canGoForward)
    }

    @Test func nativeBackAndForwardRespectPlaylistDestinations() {
        var history = LibraryHistory()
        let root = LibraryPage(section: .playlists)
        let playlist = LibraryPage(section: .playlists, path: [.playlist("list")])
        history.record(from: root, to: playlist)
        history.record(from: playlist, to: root, nativePop: true)
        #expect(!history.canGoBack)
        #expect(history.forward(from: root) == playlist)
        #expect(history.back(from: playlist) == root)
    }

    @Test func showCurrentSongIsReversibleEvenInSameSection() {
        var history = LibraryHistory()
        let page = LibraryPage(section: .songs, path: [.artist("A")], search: "A")
        let revealed = LibraryPage(section: .songs)
        history.record(from: page, to: revealed)
        history.record(from: revealed, to: revealed)
        #expect(history.back(from: revealed) == page)
        #expect(history.forward(from: page) == revealed)
    }

    @Test func quickSearchIsIndependentBoundedAndUsesRecentTracks() async throws {
        let songs = try (1...80).map { try libraryTestSong($0, "Sunset \($0)", "Alice") }
        let index = try MusicLibraryContent.build(from: songs)
        var preferences = LibraryPreferences()
        preferences.record("s70", at: Date())
        let recent = try await index.quickSearch(text: "", sort: .title, preferences: preferences)
        let result = try await index.quickSearch(text: "alice SUN", sort: .title, preferences: preferences)
        let missing = try await index.quickSearch(text: "other", sort: .title, preferences: preferences)
        #expect(recent.map(\.id) == ["s70"])
        #expect(result.count == 50)
        #expect(result.first?.title == "Sunset 1")
        #expect(missing.isEmpty)
    }

    @Test func selectionKeepsOccurrenceOrderAndRejectsChangedRows() throws {
        let a = try libraryTestSong(1, "A")
        let b = try libraryTestSong(2, "B")
        let songs = [a, b, a]
        var selection = SongSelection()
        selection.toggle(2, in: songs)
        selection.toggle(0, in: songs)
        #expect(selection.ordered(in: songs).map(\.id) == ["s1", "s1"])
        #expect(selection.ordered(in: [b, a, a]).isEmpty)
        #expect(selection.ordered(in: [a, b]).isEmpty)
        selection.toggle(0, in: songs)
        selection.toggle(1, in: songs)
        #expect(selection.ordered(in: songs).map(\.id) == ["s2", "s1"])
    }

    @Test func rangeAndAllSelectionKeepVisibleOrder() throws {
        let songs = try (1...6).map { try libraryTestSong($0, "Track \($0)") }
        var selection = SongSelection()
        selection.toggle(4, in: songs)
        selection.toggle(1, in: songs, extending: true)
        #expect(selection.ordered(in: songs).map(\.id) == ["s2", "s3", "s4", "s5"])
        selection.toggle(20, in: songs)
        #expect(selection.count == 4)
        selection.selectAll(songs)
        #expect(selection.ordered(in: songs) == songs)
    }

    @Test func batchFavoritesPersistAndRespectUnrelatedTracks() throws {
        let suite = "Controls.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = MusicLibraryViewModel(defaults: defaults)
        library.toggleFavorite("other")
        library.setFavorites(["a", "b"], enabled: true)
        library.setFavorites(["b", "c"], enabled: false)
        #expect(LibraryPreferences(defaults: defaults).favorites == ["a", "other"])
    }

    @Test func timerCancelsAndOnlyLatestDeadlineFires() async throws {
        let timer = PlaybackSleepTimer()
        var callbacks: [Int] = []
        timer.schedule(seconds: 0.01) { callbacks.append(1) }
        timer.cancel()
        #expect(timer.deadline == nil)
        timer.schedule(seconds: 0.01) { callbacks.append(2) }
        timer.schedule(seconds: 0.02) { callbacks.append(3) }
        #expect(timer.deadline != nil)
        for _ in 0..<100 where timer.deadline != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(callbacks == [3])
        #expect(timer.deadline == nil)
    }

    @Test func invalidTimersNeverArm() {
        let timer = PlaybackSleepTimer()
        for value in [Double.nan, .infinity, -1, 0] {
            timer.schedule(seconds: value) { Issue.record("Invalid timer fired") }
            #expect(timer.deadline == nil)
        }
    }

    #if os(macOS)
    @Test func staleWindowRequestCannotDiscardNewAction() throws {
        let navigation = MainWindowNavigation()
        navigation.open(.artist("A"))
        let old = try #require(navigation.request)
        navigation.send(.revealSong)
        navigation.consume(old.id)
        #expect(navigation.request?.action == .revealSong)
    }
    #endif
}
