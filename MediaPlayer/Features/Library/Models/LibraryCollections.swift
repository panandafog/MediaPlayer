import Foundation
import MusicKit

nonisolated struct LibraryQuery: Sendable {
    private let terms: [String]
    var isEmpty: Bool { terms.isEmpty }

    init(_ text: String) {
        terms = Self.normalize(text).split(whereSeparator: \.isWhitespace)
            .map(String.init).sorted { $0.utf8.count > $1.utf8.count }
    }

    static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\0", with: " ").folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: .current
        )
    }

    func matches(_ text: String) -> Bool {
        isEmpty || matchesNormalized(Self.normalize(text))
    }

    func refines(_ previous: Self) -> Bool {
        // A previous result is a safe upper bound only while every old term
        // is still required. Backspace and replacements may expand the set.
        previous.terms.allSatisfy { old in terms.contains { $0.contains(old) } }
    }

    func filter(_ records: [LibraryRecord]) throws -> [LibraryRecord] {
        guard let first = terms.first else { return records }
        let remaining = Array(terms.dropFirst())
        return try first.withCString { needle in
            var matches: [LibraryRecord] = []
            for index in records.indices {
                if index.isMultiple(of: 512) { try Task.checkCancellation() }
                let record = records[index]
                let found = record.searchText.withCString { text in
                    guard strstr(text, needle) != nil else { return false }
                    if remaining.isEmpty { return true }
                    for term in remaining {
                        if !term.withCString({ strstr(text, $0) != nil }) { return false }
                    }
                    return true
                }
                if found { matches.append(record) }
            }
            return matches
        }
    }

    func matchesNormalized(_ text: String) -> Bool {
        if terms.isEmpty { return true }
        // Both sides are folded UTF-8, so literal substring checks need no
        // per-song locale conversion or Unicode collation.
        return text.withCString { haystack in
            for term in terms {
                if !term.withCString({ strstr(haystack, $0) != nil }) { return false }
            }
            return true
        }
    }
}

nonisolated struct SmartPlaylist: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name = ""
    var query = ""
    var genre = ""
    var firstYear: Int?
    var lastYear: Int?
    var minimumPlays: Int?
    var favoritesOnly = false

    var isValid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (1...9999).contains(firstYear ?? 1) && (1...9999).contains(lastYear ?? 9999) &&
            (firstYear ?? 1) <= (lastYear ?? 9999) && (minimumPlays ?? 0) >= 0
    }

    @concurrent func evaluate(records: [LibraryRecord], favorites: Set<String>) async -> [Song] {
        songs(in: records, favorites: favorites)
    }

    func songs(in records: [LibraryRecord], favorites: Set<String>) -> [Song] {
        let terms = LibraryQuery(query)
        let genreKey = LibraryQuery.normalize(genre.trimmingCharacters(in: .whitespacesAndNewlines))
        var songs: [Song] = []
        for record in records {
            if Task.isCancelled { return [] }
            if favoritesOnly && !favorites.contains(record.song.id.rawValue) { continue }
            if let minimumPlays, (record.song.playCount ?? 0) < minimumPlays { continue }
            if let firstYear, (record.year ?? 0) < firstYear { continue }
            if let lastYear, (record.year ?? Int.max) > lastYear { continue }
            if !genreKey.isEmpty && !record.genreKeys.contains(genreKey) { continue }
            if terms.matchesNormalized(record.searchText) { songs.append(record.song) }
        }
        return songs
    }
}

nonisolated struct LibraryPreferences: Codable, Equatable, Sendable {
    static let key = "library.collections.v1"
    static let recentLimit = 100
    var favorites: Set<String> = []
    var pinnedArtists: Set<String> = []
    var pinnedAlbums: Set<LibraryAlbum.ID> = []
    var smartPlaylists: [SmartPlaylist] = []
    var recent: [String: Date] = [:]

    init() {}

    init(defaults: UserDefaults) {
        self = defaults.data(forKey: Self.key).flatMap {
            try? JSONDecoder().decode(Self.self, from: $0)
        } ?? Self()
    }

    func save(to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }

    mutating func record(_ id: String, at date: Date) {
        recent[id] = date
        if recent.count > Self.recentLimit, let oldest = recent.min(by: { $0.value < $1.value }) {
            recent.removeValue(forKey: oldest.key)
        }
    }
}

nonisolated struct LibraryBucket: Identifiable, Sendable {
    let id: String
    let title: String
    let songs: [Song]
}

nonisolated final class LibraryRecord: Sendable {
    let song: Song
    let searchText: String
    let year: Int?
    let genres: [String]
    let genreKeys: [String]
    let artistNames: [String]
    let albumTitle: String

    init(_ song: Song, grouping: ArtistGrouping) {
        self.song = song
        year = song.releaseDate.map { Calendar.current.component(.year, from: $0) }
        genres = song.genreNames.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        genreKeys = genres.map(LibraryQuery.normalize)
        albumTitle = MusicLibraryGrouping.displayAlbumTitle(song.albumTitle)
        artistNames = MusicLibraryGrouping.artistNames(
            for: song, usesSmartArtistGrouping: grouping.enabled, artistSeparatorCharacters: grouping.separators
        )
        let fields = [song.title, song.artistName, albumTitle, year.map(String.init) ?? ""]
        searchText = LibraryQuery.normalize((fields + genres + artistNames).joined(separator: "\n"))
    }

    func matches(_ new: Song) -> Bool {
        // Compare the complete MusicKit value, including metadata, not just
        // its ID. Check library-only statistics separately from catalog data.
        song == new && song.lastPlayedDate == new.lastPlayedDate &&
            song.libraryAddedDate == new.libraryAddedDate && song.playCount == new.playCount
    }
}

nonisolated struct ArtistGrouping: Equatable, Sendable {
    var enabled = false
    var separators = SmartArtistGroupingSettings.defaultSeparatorCharacters
}
