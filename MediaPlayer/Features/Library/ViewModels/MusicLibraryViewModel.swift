import Combine
import Foundation
import MusicKit
import OSLog

extension Notification.Name {
    static let trackfoldPlaybackStarted = Notification.Name("trackfold.playbackStarted")
}

@MainActor
final class MusicLibraryViewModel: ObservableObject {
    @Published private(set) var authorizationStatus = MusicAuthorization.currentStatus
    @Published private(set) var songs: [Song] = []
    @Published private(set) var results = LibraryResults()
    @Published private(set) var preferences: LibraryPreferences
    @Published private(set) var isLoading = false
    @Published private(set) var isFiltering = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var revision = 0
    @Published private(set) var revealRequest: SongReveal?

    struct SongReveal: Equatable {
        let id = UUID()
        let songID: MusicItemID
    }

    @Published var searchText = "" {
        didSet {
            if searchText != oldValue { refreshFilteredContent(debounce: true) }
        }
    }
    @Published var sortOption: MusicLibrarySortOption {
        didSet {
            defaults.set(sortOption.rawValue, forKey: PlayerSettingsKey.librarySortOption)
            refreshFilteredContent()
        }
    }
    @Published var section: MusicLibrarySection {
        didSet {
            guard section != oldValue else { return }
            defaults.set(section.rawValue, forKey: PlayerSettingsKey.librarySection)
            results = LibraryResults()
            refreshFilteredContent()
        }
    }

    private let service: any MusicLibraryLoading
    private let defaults: UserDefaults
    private var content: MusicLibraryContent?
    private var playlists: [Playlist] = []
    private var filteringTask: Task<Void, Never>?
    private var groupingTask: Task<Void, Never>?
    private var grouping = ArtistGrouping()
    private var observers = Set<AnyCancellable>()
    private var needsReloadAfterCurrentLoad = false
    private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PlayerApp", category: "MusicLibrary"
    )

    init(
        service: any MusicLibraryLoading = MusicKitLibraryService(),
        defaults: UserDefaults = .standard
    ) {
        self.service = service
        self.defaults = defaults
        preferences = LibraryPreferences(defaults: defaults)
        sortOption = defaults.string(forKey: PlayerSettingsKey.librarySortOption)
            .flatMap(MusicLibrarySortOption.init(rawValue:)) ?? .title
        section = defaults.string(forKey: PlayerSettingsKey.librarySection)
            .flatMap(MusicLibrarySection.init(rawValue:)) ?? .songs
        NotificationCenter.default.publisher(for: .trackfoldPlaybackStarted)
            .sink { [weak self] notification in
                guard let id = notification.object as? String else { return }
                Task { @MainActor in self?.recordPlayback(id) }
            }
            .store(in: &observers)
#if os(macOS)
        NotificationCenter.default.publisher(for: .musicTrackMetadataDidChange)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if isLoading {
                        needsReloadAfterCurrentLoad = true
                    } else {
                        await loadLibrary()
                    }
                }
            }
            .store(in: &observers)
#endif
    }

    var isEmpty: Bool { songs.isEmpty && playlists.isEmpty }

    var sortedSongs: [Song] { content?.sorted[sortOption]?.map(\.song) ?? [] }

    func playlist(id: MusicItemID) -> Playlist? {
        playlists.first { $0.id == id }
    }

    func requestReveal(_ id: MusicItemID) {
        guard content?.records[id] != nil else {
            errorMessage = "The current song is not in this library."
            return
        }
        revealRequest = SongReveal(songID: id)
    }

    func finishReveal() { revealRequest = nil }

    func setFavorites(_ ids: Set<String>, enabled: Bool) {
        if enabled {
            preferences.favorites.formUnion(ids)
        } else {
            preferences.favorites.subtract(ids)
        }
        savePreferences(refresh: .favorites)
    }

    func quickSearch(_ text: String) async throws -> [Song] {
        guard let content else { return [] }
        return try await content.quickSearch(text: text, sort: sortOption, preferences: preferences)
    }

    func artist(containing song: Song) -> LibraryArtist? {
        guard let content else { return nil }
        for name in content.records[song.id]?.artistNames ?? [] {
            if let artist = artist(id: name) { return artist }
        }
        return content.artists.first { $0.songs.contains { $0.id == song.id } }
    }

    func album(containing song: Song) -> LibraryAlbum? {
        content?.albums.first { $0.songs.contains { $0.id == song.id } }
    }

    func artist(id: LibraryArtist.ID) -> LibraryArtist? {
        content?.artists.first { $0.id == id }
    }

    func album(id: LibraryAlbum.ID) -> LibraryAlbum? {
        content?.albums.first { $0.id == id }
    }

    func bucket(id: String, section: MusicLibrarySection) -> LibraryBucket? {
        (section == .genres ? content?.genres : content?.years)?.first { $0.id == id }
    }

    func toggleFavorite(_ id: MusicItemID) {
        preferences.favorites.formSymmetricDifference([id.rawValue])
        savePreferences(refresh: .favorites)
    }

    func toggleArtistPin(_ id: String) {
        preferences.pinnedArtists.formSymmetricDifference([id])
        savePreferences(refresh: .artists)
    }

    func toggleAlbumPin(_ id: LibraryAlbum.ID) {
        preferences.pinnedAlbums.formSymmetricDifference([id])
        savePreferences(refresh: .albums)
    }

    func recordPlayback(_ id: String, at date: Date = Date()) {
        preferences.record(id, at: date)
        savePreferences(refresh: .recentlyPlayed)
    }

    func savePlaylist(_ playlist: SmartPlaylist) {
        guard playlist.isValid else { return }
        var updated = playlist
        updated.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = preferences.smartPlaylists.firstIndex(where: { $0.id == playlist.id }) {
            preferences.smartPlaylists[index] = updated
        } else {
            preferences.smartPlaylists.append(updated)
        }
        savePreferences(refresh: .smartPlaylists)
    }

    func deletePlaylist(_ id: UUID) {
        preferences.smartPlaylists.removeAll { $0.id == id }
        savePreferences(refresh: .smartPlaylists)
    }

    func songs(for playlist: SmartPlaylist) async -> [Song] {
        await playlist.evaluate(records: content?.titles ?? [], favorites: preferences.favorites)
    }

    private func savePreferences(refresh target: MusicLibrarySection) {
        preferences.save(to: defaults)
        if section == target { refreshFilteredContent() }
    }

    func configureSmartArtistGrouping(isEnabled: Bool, separatorCharacters: String) {
        let new = ArtistGrouping(
            enabled: isEnabled,
            separators: SmartArtistGroupingSettings.normalizedSeparatorCharacters(separatorCharacters)
        )
        guard new != grouping else { return }
        grouping = new
        guard content != nil, !isLoading else { return }
        groupingTask?.cancel()
        groupingTask = Task { [weak self, songs] in
            guard let updated = try? await MusicLibraryContent.updating(nil, from: songs, grouping: new),
                  !Task.isCancelled, let self else { return }
            content = updated
            revision += 1
            refreshFilteredContent()
        }
    }

    private func refreshFilteredContent(debounce: Bool = false) {
        filteringTask?.cancel()
        guard let content else { return }
        isFiltering = true
        let previousSearch = results.search
        filteringTask = Task { [weak self, searchText, section, sortOption, preferences, playlists] in
            do {
                if debounce && !searchText.isEmpty {
                    try await Task.sleep(for: .milliseconds(25))
                }
                let filtered = try await content.results(
                    section: section, sort: sortOption, preferences: preferences,
                    text: searchText, playlists: playlists, previousSearch: previousSearch
                )
                try Task.checkCancellation()
                self?.results = filtered
                self?.isFiltering = false
            } catch {
                if !Task.isCancelled { self?.isFiltering = false }
            }
        }
    }

    func loadIfAuthorized() async {
        authorizationStatus = MusicAuthorization.currentStatus
        guard authorizationStatus == .authorized, content == nil else { return }
        await loadLibrary()
    }

    func requestAuthorization() async {
        authorizationStatus = await MusicAuthorization.request()
        guard authorizationStatus == .authorized else { return }
        await loadLibrary()
    }

    func loadLibrary() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer {
            isLoading = false
            if needsReloadAfterCurrentLoad {
                needsReloadAfterCurrentLoad = false
                Task { await self.loadLibrary() }
            }
        }
        do {
            async let loadedSongs = service.fetchSongs()
            async let loadedPlaylists = service.fetchPlaylists()
            let (songs, playlists) = try await (loadedSongs, loadedPlaylists)
            groupingTask?.cancel()
            while true {
                let preference = grouping
                let updated = try await MusicLibraryContent.updating(content, from: songs, grouping: preference)
                try Task.checkCancellation()
                guard preference == grouping else { continue }
                if content?.revision != updated.revision {
                    content = updated
                    self.songs = songs
                    revision += 1
                }
                self.playlists = playlists
                refreshFilteredContent()
                break
            }
        } catch is CancellationError {
            return
        } catch {
            logger.error("Could not load music library. \(error.localizedDescription, privacy: .public)")
            errorMessage = "Could not load your music library."
        }
    }

    func clearError() { errorMessage = nil }
}
