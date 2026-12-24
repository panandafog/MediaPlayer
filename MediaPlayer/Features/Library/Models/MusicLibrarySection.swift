//
//  MusicLibrarySection.swift
//  MediaPlayer
//
//

nonisolated enum MusicLibrarySection: String, CaseIterable, Identifiable, Sendable {
    case songs
    case artists
    case albums
    case playlists
    case favorites
    case recentlyAdded
    case recentlyPlayed
    case genres
    case years
    case smartPlaylists

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .songs:
            "Songs"
        case .artists:
            "Artists"
        case .albums:
            "Albums"
        case .playlists:
            "Playlists"
        case .favorites: "Favorites"
        case .recentlyAdded: "Recently Added"
        case .recentlyPlayed: "Recently Played"
        case .genres: "Genres"
        case .years: "Years"
        case .smartPlaylists: "Smart Playlists"
        }
    }

    var systemImage: String {
        switch self {
        case .songs:
            "music.note.list"
        case .artists:
            "music.mic"
        case .albums:
            "square.stack"
        case .playlists: "music.note.list"
        case .favorites: "star.fill"
        case .recentlyAdded: "clock.badge.plus"
        case .recentlyPlayed: "clock.arrow.circlepath"
        case .genres: "guitars"
        case .years: "calendar"
        case .smartPlaylists: "sparkles"
        }
    }

}

enum ArtistLibrarySection: String, CaseIterable, Identifiable {
    case songs
    case albums

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .songs:
            "Songs"
        case .albums:
            "Albums"
        }
    }

    var systemImage: String {
        switch self {
        case .songs:
            "music.note.list"
        case .albums:
            "square.stack"
        }
    }
}
