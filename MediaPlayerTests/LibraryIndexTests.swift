import Foundation
import MusicKit
import Testing
@testable import PlayerApp

// MusicKit metadata only. No account, audio files or network required.
func libraryTestSong(
    _ id: Int, _ title: String, _ artist: String = "Artist", _ album: String = "Album",
    year: Int? = 2020, genre: String = "Rock"
) throws -> Song {
    let release = year.map { #","releaseDate":"\#($0)-04-01""# } ?? ""
    let json = """
    {"id":"s\(id)","type":"library-songs","attributes":{"name":"\(title)","artistName":"\(artist)","albumName":"\(album)","genreNames":["\(genre)"],"hasLyrics":false,"durationInMillis":120000,"trackNumber":\(id % 10 + 1)\(release)}}
    """
    return try JSONDecoder().decode(Song.self, from: Data(json.utf8))
}

struct LibraryIndexTests {
    @Test func searchesAcrossFieldsWithoutDependingOnWordOrder() async throws {
        let index = try MusicLibraryContent.build(from: [
            libraryTestSong(1, "Летний дождь", "Beyoncé", "Sky Blue"),
            libraryTestSong(2, "Летний ветер", "Beyoncé", "Sky Blue"),
            libraryTestSong(3, "Летний дождь", "Alice", "Sky Blue")
        ])
        for section in [PlayerApp.MusicLibrarySection.songs, .albums, .artists] {
            let result = try await index.results(
                section: section, sort: .title, preferences: LibraryPreferences(),
                text: "  BLUE  дожд  beyonce 2020  ", playlists: []
            )
            let matches = result.songs.count + result.artists.count + result.albums.count
            #expect(matches == 1)
        }
        let noMatch = try await index.results(
            section: .songs, sort: .title, preferences: LibraryPreferences(),
            text: "Alice ветер", playlists: []
        )
        #expect(noMatch.songs.isEmpty)
        #expect(LibraryQuery(" \t ").isEmpty)
    }

    @Test func narrowsPriorMatchesOnlyForCompatibleQueries() async throws {
        let index = try MusicLibraryContent.build(from: [
            libraryTestSong(1, "Blue Night"), libraryTestSong(2, "Blue Sky"), libraryTestSong(3, "Night")
        ])
        let result = try await index.results(
            section: .songs, sort: .title, preferences: LibraryPreferences(), text: "blu", playlists: []
        )
        let previous = try #require(result.search)
        let next = LibraryQuery("night blue")
        #expect(previous.candidates(for: next, revision: index.revision, sort: .title)?.count == 2)
        #expect(previous.candidates(for: next, revision: UUID(), sort: .title) == nil)
        #expect(previous.candidates(for: next, revision: index.revision, sort: .artist) == nil)
        #expect(!LibraryQuery("bl").refines(previous.query))
        let narrowed = try await index.results(
            section: .songs, sort: .title, preferences: LibraryPreferences(),
            text: "night blue", playlists: [], previousSearch: previous
        )
        #expect(narrowed.songs.map(\.id) == ["s1"])
        let expanded = try await index.results(
            section: .songs, sort: .title, preferences: LibraryPreferences(),
            text: "night", playlists: [], previousSearch: narrowed.search
        )
        #expect(expanded.songs.count == 2)
    }

    @Test func refreshReusesUnchangedRecordsAndRegroupsBothSidesOfMove() throws {
        let original = try [libraryTestSong(1, "First", "A", "One"), libraryTestSong(2, "Guest", "A feat. B", "One"),
                            libraryTestSong(3, "Stable", "Z", "Other"), libraryTestSong(4, "Removed", "D", "Gone")]
        let before = try MusicLibraryContent.build(from: original)
        #expect(before.albums.first { $0.title == "One" }?.songs.count == 2)
        let updated = try [libraryTestSong(1, "New", "X", "Two", year: 2022, genre: "Jazz"),
                           original[1], original[2], libraryTestSong(5, "Added", "X", "Two")]
        let after = try MusicLibraryContent.build(from: updated + [updated[0]], previous: before)
        #expect(after.records.count == 4)
        #expect(after.records["s3"] === before.records["s3"])
        #expect(after.records["s1"] !== before.records["s1"])
        #expect(after.records["s4"] == nil)
        #expect(after.albums.first { $0.title == "One" }?.artistName == "A feat. B")
        #expect(after.albums.first { $0.title == "Two" }?.songs.count == 2)
        #expect(after.artists.first { $0.name == "X" }?.albums.count == 1)
        #expect(after.artists.allSatisfy { $0.name != "D" && $0.name != "A" })
        let cold = try MusicLibraryContent.build(from: updated)
        for option in MusicLibrarySortOption.allCases {
            #expect(after.sorted[option]?.map(\.song.id) == cold.sorted[option]?.map(\.song.id))
        }
        #expect(after.albums.map(\.id) == cold.albums.map(\.id))
        #expect(after.years.map(\.id) == ["2022", "2020"])
        #expect(after.genres.map(\.title) == ["Jazz", "Rock"])
        let empty = try MusicLibraryContent.build(from: [], previous: after)
        #expect(empty.artists.isEmpty && empty.albums.isEmpty && empty.records.isEmpty)
    }

    @Test func refreshDetectsIndividualMetadataChangesAtStableIDs() throws {
        let source = try libraryTestSong(1, "Original")
        let initial = try MusicLibraryContent.build(from: [source])
        let identical = try MusicLibraryContent.build(from: [libraryTestSong(1, "Original")], previous: initial)
        #expect(identical.revision == initial.revision)
        let variants = try [
            libraryTestSong(1, "Changed"), libraryTestSong(1, "Original", "Other"), libraryTestSong(1, "Original", "Artist", "Changed"),
            libraryTestSong(1, "Original", year: 1990), libraryTestSong(1, "Original", genre: "Other")
        ]
        for song in variants {
            let updated = try MusicLibraryContent.build(from: [song], previous: initial)
            #expect(updated.revision != initial.revision)
            #expect(updated.records[song.id]?.song == song)
        }
    }

    @Test func smartGroupingInvalidatesCachedCredits() throws {
        let songs = try [libraryTestSong(1, "First", "A & B")]
        let before = try MusicLibraryContent.build(from: songs)
        let after = try MusicLibraryContent.build(
            from: songs, grouping: ArtistGrouping(enabled: true, separators: "&"), previous: before
        )
        #expect(before.artists.count == 1)
        #expect(after.artists.map(\.name) == ["A", "B"])
        #expect(after.artists.allSatisfy { $0.albums.count == 1 })
    }

    @Test func evaluatesRulesIncludingUnknownDatesAndCounts() throws {
        let index = try MusicLibraryContent.build(from: [
            libraryTestSong(1, "First", "Alice", year: 2021, genre: "Jazz"),
            libraryTestSong(2, "Second", "Alice", year: 2022, genre: "JAZZ"),
            libraryTestSong(3, "Last", "Alice", year: nil, genre: ""),
            libraryTestSong(4, "Other", "Bob", year: 2021, genre: "Jazz")
        ])
        #expect(index.genres.count == 2)
        #expect(index.years.last?.title == "Unknown Year")
        var playlist = SmartPlaylist(name: "New", query: "alice", genre: "jazz", firstYear: 2021, lastYear: 2022)
        #expect(playlist.songs(in: index.titles, favorites: []).map(\.id) == ["s1", "s2"])
        playlist.favoritesOnly = true
        #expect(playlist.songs(in: index.titles, favorites: ["s2", "s3"]).map(\.id) == ["s2"])
        playlist.minimumPlays = 5
        #expect(playlist.songs(in: index.titles, favorites: ["s2"]).isEmpty)
        playlist.firstYear = 2024
        #expect(!playlist.isValid)
        #expect(!SmartPlaylist(name: "   ").isValid)
    }

    @Test func separatesPinnedFavoritesAndRecentSections() async throws {
        let index = try MusicLibraryContent.build(from: [libraryTestSong(1, "A", "A", "First"), libraryTestSong(2, "B", "B", "Last")])
        var preferences = LibraryPreferences()
        preferences.pinnedArtists.insert("B")
        preferences.pinnedAlbums.insert(LibraryAlbum.ID(artistName: "B", title: "Last"))
        preferences.favorites.insert("s1")
        preferences.record("s1", at: Date(timeIntervalSince1970: 1))
        preferences.record("s2", at: Date(timeIntervalSince1970: 2))
        preferences.record("s1", at: Date(timeIntervalSince1970: 3))
        func results(_ section: PlayerApp.MusicLibrarySection) async throws -> LibraryResults {
            try await index.results(section: section, sort: .title, preferences: preferences, text: "", playlists: [])
        }
        let artists = try await results(.artists)
        let albums = try await results(.albums)
        let favorites = try await results(.favorites)
        let recent = try await results(.recentlyPlayed)
        #expect(artists.artists.first?.name == "B")
        #expect(albums.albums.first?.title == "Last")
        #expect(favorites.songs.map(\.id) == ["s1"])
        #expect(recent.songs.map(\.id) == ["s1", "s2"])
    }

    @Test @MainActor func savesAndEditsCollectionsAcrossLaunches() throws {
        let suite = "LibraryTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = MusicLibraryViewModel(defaults: defaults)
        library.toggleFavorite("fav")
        library.toggleAlbumPin(.init(artistName: "X", title: "Name"))
        library.toggleArtistPin("X")
        library.recordPlayback("song")
        var rule = SmartPlaylist(name: "Rule", firstYear: 1990)
        library.savePlaylist(rule)
        rule.name = "Renamed"
        library.savePlaylist(rule)
        let next = MusicLibraryViewModel(defaults: defaults)
        #expect(next.preferences == library.preferences)
        #expect(next.preferences.smartPlaylists == [rule])
        next.deletePlaylist(rule.id)
        next.toggleFavorite("fav")
        #expect(LibraryPreferences(defaults: defaults).smartPlaylists.isEmpty)
        #expect(LibraryPreferences(defaults: defaults).favorites.isEmpty)
    }

    @Test func recentHistoryIsBounded() {
        var preferences = LibraryPreferences()
        for i in 0..<120 { preferences.record(String(i), at: Date(timeIntervalSince1970: Double(i))) }
        #expect(preferences.recent.count == 100)
        #expect(preferences.recent["19"] == nil)
        #expect(preferences.recent["20"] != nil)
    }

    #if os(macOS)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TRACKFOLD_LIBRARY_BENCHMARK"] == "1"))
    func benchmarkLibrary() async throws {
        for size in [10_000, 50_000, 100_000] { try await measure(size) }
    }

    private func measure(_ size: Int) async throws {
        var songs = try (0..<size).map {
            try libraryTestSong($0, "Track \($0)", "Artist \($0 / 100)", "Collection \($0 / 10)")
        }
        let start = ProcessInfo.processInfo.systemUptime
        let index = try MusicLibraryContent.build(from: songs)
        let cold = ProcessInfo.processInfo.systemUptime - start
        #expect(index.artists.count == size / 100)
        #expect(index.albums.count == size / 10)
        let queries = ["collection \(size / 10 - 1) artist \(size / 100 - 1) track \(size - 1)", "missing", "track 123"]
        var times: [Double] = []
        for i in 0..<9 {
            let now = ProcessInfo.processInfo.systemUptime
            let result = try await index.results(
                section: .songs, sort: .title, preferences: LibraryPreferences(), text: queries[i % 3], playlists: []
            )
            times.append((ProcessInfo.processInfo.systemUptime - now) * 1000)
            if i % 3 == 0 { try #require(result.songs.count == 1) }
            if i % 3 == 1 { try #require(result.songs.isEmpty) }
        }
        let prefix = try await index.results(
            section: .songs, sort: .title, preferences: LibraryPreferences(), text: "123", playlists: []
        )
        let refinementStart = ProcessInfo.processInfo.systemUptime
        let refined = try await index.results(
            section: .songs, sort: .title, preferences: LibraryPreferences(),
            text: "1234", playlists: [], previousSearch: prefix.search
        )
        let refinement = (ProcessInfo.processInfo.systemUptime - refinementStart) * 1000
        #expect(!refined.songs.isEmpty && refined.songs.count < prefix.songs.count)
        songs[0] = try libraryTestSong(0, "Edited", "New artist", "New collection")
        let updateStart = ProcessInfo.processInfo.systemUptime
        let update = try MusicLibraryContent.build(from: songs, previous: index)
        let refresh = ProcessInfo.processInfo.systemUptime - updateStart
        let reused = update.records.values.filter { $0 === index.records[$0.song.id] }.count
        #expect(reused == size - 1)
        let data = try JSONSerialization.data(withJSONObject: [
            "tracks": size, "coldSeconds": cold, "refreshSeconds": refresh,
            "refineMs": refinement, "medianSearchMs": times.sorted()[4], "maxSearchMs": times.max() ?? 0, "reused": reused
        ] as [String: Any])
        Attachment.record(data, named: "library-\(size).json")
    }
    #endif
}
