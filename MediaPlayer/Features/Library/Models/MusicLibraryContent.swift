import Foundation
import MusicKit

nonisolated struct MusicLibraryContent: Sendable {
    let revision = UUID()
    let grouping: ArtistGrouping
    let records: [MusicItemID: LibraryRecord]
    let sorted: [MusicLibrarySortOption: [LibraryRecord]]
    let artists: [LibraryArtist]
    let albums: [LibraryAlbum]
    let genres: [LibraryBucket]
    let years: [LibraryBucket]
    let added: [LibraryRecord]
    let played: [LibraryRecord]

    var titles: [LibraryRecord] { sorted[.title] ?? [] }

    @concurrent static func updating(
        _ previous: Self?, from songs: [Song], grouping: ArtistGrouping
    ) async throws -> Self {
        try build(from: songs, grouping: grouping, previous: previous)
    }

    static func build(
        from songs: [Song], grouping: ArtistGrouping = ArtistGrouping(), previous: Self? = nil
    ) throws -> Self {
        let prior = previous?.grouping == grouping ? previous : nil
        var records: [MusicItemID: LibraryRecord] = [:]
        records.reserveCapacity(songs.count)
        var changed: [LibraryRecord] = []
        var affectedTitles = Set<String>()
        for song in songs {
            try Task.checkCancellation()
            guard records[song.id] == nil else { continue } // overlapping MusicKit pages
            if let cached = prior?.records[song.id], cached.matches(song) {
                records[song.id] = cached
            } else {
                let record = LibraryRecord(song, grouping: grouping)
                records[song.id] = record
                changed.append(record)
                affectedTitles.insert(record.albumTitle)
            }
        }
        if let prior {
            if changed.isEmpty && records.count == prior.records.count { return prior }
            for (id, old) in prior.records where records[id] !== old {
                affectedTitles.insert(old.albumTitle)
            }
        }

        // A small delta should not repeat locale-aware comparisons for
        // every pair of neighbors in each of the five existing orders.
        func updateOrder(
            _ old: [LibraryRecord]?, adding additions: [LibraryRecord],
            before: (Song, Song) -> Bool
        ) -> [LibraryRecord] {
            var result = old?.filter { records[$0.song.id] === $0 } ?? []
            if additions.count > 32 || result.isEmpty {
                result.append(contentsOf: additions)
                result.sort { before($0.song, $1.song) }
            } else {
                for addition in additions {
                    var low = 0
                    var high = result.count
                    while low < high {
                        let mid = low + (high - low) / 2
                        if before(addition.song, result[mid].song) { high = mid } else { low = mid + 1 }
                    }
                    result.insert(addition, at: low)
                }
            }
            return result
        }
        var sorted: [MusicLibrarySortOption: [LibraryRecord]] = [:]
        for option in MusicLibrarySortOption.allCases {
            try Task.checkCancellation()
            sorted[option] = updateOrder(prior?.sorted[option], adding: changed, before: option.areInIncreasingOrder)
        }
        let titleOrder = sorted[.title] ?? []
        let groups = MusicLibraryGrouping.groups(
            records: titleOrder, affectedTitles: affectedTitles, previous: prior
        )
        try Task.checkCancellation()
        let added = updateOrder(prior?.added, adding: changed.filter { $0.song.libraryAddedDate != nil }) {
            ($0.libraryAddedDate ?? .distantPast) > ($1.libraryAddedDate ?? .distantPast)
        }
        let played = updateOrder(prior?.played, adding: changed.filter { $0.song.lastPlayedDate != nil }) {
            ($0.lastPlayedDate ?? .distantPast) > ($1.lastPlayedDate ?? .distantPast)
        }
        var genreNames: [String: String] = [:]
        var byGenre: [String: [Song]] = [:]
        var byYear: [Int: [Song]] = [:]
        for record in titleOrder {
            var seen = Set<String>()
            for (key, name) in zip(record.genreKeys, record.genres) where seen.insert(key).inserted {
                genreNames[key] = genreNames[key] ?? name
                byGenre[key, default: []].append(record.song)
            }
            if seen.isEmpty { byGenre["", default: []].append(record.song) }
            byYear[record.year ?? 0, default: []].append(record.song)
        }
        let genres = byGenre.map { key, songs in
            LibraryBucket(id: key, title: genreNames[key] ?? "Unknown Genre", songs: songs)
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let years = byYear.keys.sorted(by: >).map { year in
            LibraryBucket(id: String(year), title: year == 0 ? "Unknown Year" : String(year), songs: byYear[year] ?? [])
        }
        return Self(
            grouping: grouping, records: records, sorted: sorted, artists: groups.artists, albums: groups.albums,
            genres: genres, years: years, added: added, played: played
        )
    }

    private func recent(_ preferences: LibraryPreferences) -> [LibraryRecord] {
        let limit = LibraryPreferences.recentLimit
        var dates = preferences.recent
        for record in played.prefix(limit) {
            let id = record.song.id.rawValue
            dates[id] = max(dates[id] ?? .distantPast, record.song.lastPlayedDate ?? .distantPast)
        }
        return Array(dates.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.compactMap { records[MusicItemID(rawValue: $0.key)] }.prefix(limit))
    }

    @concurrent func quickSearch(
        text: String, sort: MusicLibrarySortOption, preferences: LibraryPreferences, limit: Int = 50
    ) async throws -> [Song] {
        guard limit > 0 else { return [] }
        let query = LibraryQuery(text)
        let order = sorted[sort] ?? []
        if query.isEmpty {
            let recentTracks = recent(preferences)
            return (recentTracks.isEmpty ? order : recentTracks).prefix(limit).map(\.song)
        }
        var matches: [Song] = []
        for (index, record) in order.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            if query.matchesNormalized(record.searchText) {
                matches.append(record.song)
                if matches.count == limit { break }
            }
        }
        return matches
    }

    @concurrent func results(
        section: MusicLibrarySection, sort: MusicLibrarySortOption, preferences: LibraryPreferences,
        text: String, playlists: [Playlist], previousSearch: SongSearch? = nil
    ) async throws -> LibraryResults {
        let query = LibraryQuery(text)
        var results = LibraryResults()
        switch section {
        case .songs, .favorites, .recentlyPlayed, .recentlyAdded:
            let source: [LibraryRecord]
            switch section {
            case .recentlyPlayed: source = recent(preferences)
            case .recentlyAdded: source = Array(added.prefix(LibraryPreferences.recentLimit))
            case .favorites:
                source = (sorted[sort] ?? []).filter { preferences.favorites.contains($0.song.id.rawValue) }
            default: source = sorted[sort] ?? []
            }
            if section == .songs, !query.isEmpty {
                let candidates = previousSearch?.candidates(for: query, revision: revision, sort: sort) ?? source
                let matches = try query.filter(candidates)
                results.search = SongSearch(revision: revision, sort: sort, query: query, matches: matches)
                results.songs = matches.map(\.song)
            } else {
                results.songs = try query.filter(source).map(\.song)
            }
        case .artists:
            results.artists = try artists.filter { artist in
                try Task.checkCancellation()
                return query.isEmpty || query.matches(artist.name) || artist.songs.contains {
                    records[$0.id].map { query.matchesNormalized($0.searchText) } == true
                }
            }
            results.artists = pinnedFirst(results.artists, pins: preferences.pinnedArtists)
        case .albums:
            results.albums = try albums.filter { album in
                try Task.checkCancellation()
                return query.isEmpty || album.songs.contains {
                    records[$0.id].map { query.matchesNormalized($0.searchText) } == true
                }
            }
            results.albums = pinnedFirst(results.albums, pins: preferences.pinnedAlbums)
        case .genres, .years:
            results.buckets = (section == .genres ? genres : years).filter { query.matches($0.title) }
        case .playlists:
            results.playlists = playlists.filter { query.matches($0.name + " " + ($0.curatorName ?? "")) }
        case .smartPlaylists:
            results.smartPlaylists = preferences.smartPlaylists.filter { query.matches($0.name) }
        }
        return results
    }

    private func pinnedFirst<T: Identifiable>(_ items: [T], pins: Set<T.ID>) -> [T] {
        guard !pins.isEmpty else { return items }
        return items.filter { pins.contains($0.id) } + items.filter { !pins.contains($0.id) }
    }
}

nonisolated struct SongSearch: Sendable {
    let revision: UUID
    let sort: MusicLibrarySortOption
    let query: LibraryQuery
    let matches: [LibraryRecord]

    func candidates(for next: LibraryQuery, revision: UUID, sort: MusicLibrarySortOption) -> [LibraryRecord]? {
        guard self.revision == revision, self.sort == sort, next.refines(query) else { return nil }
        return matches
    }
}

nonisolated struct LibraryResults: Sendable {
    var search: SongSearch?
    var songs: [Song] = []
    var artists: [LibraryArtist] = []
    var albums: [LibraryAlbum] = []
    var playlists: [Playlist] = []
    var buckets: [LibraryBucket] = []
    var smartPlaylists: [SmartPlaylist] = []
}
