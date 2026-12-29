import MusicKit
import SonoraKit
import SwiftUI

struct QuickSearchView: View {
    static let windowID = "quick-search"

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: MusicLibraryViewModel
    @ObservedObject var player: MusicPlayerViewModel
    @ObservedObject private var sonora: SonoraLibrary

    init(library: MusicLibraryViewModel, player: MusicPlayerViewModel) {
        self.library = library
        self.player = player
        self.sonora = player.sonora
    }

    private var usesSonora: Bool { player.librarySource == .sonora }
    private var prompt: String {
        usesSonora ? "Song, artist, album or folder" : "Song, artist, album, genre or year"
    }

    @State private var text = ""
    @State private var matches: [PlayerTrack] = []
    @State private var selection = 0
    @State private var loaded: Request?
    @State private var submitted: Request?
    @FocusState private var focused: Bool

    private struct Request: Equatable {
        let text: String
        let revision: Int?
        let sort: MusicLibrarySortOption?
        let sonoraRevision: UUID?
    }

    private var request: Request {
        Request(text: text, revision: usesSonora ? nil : library.revision,
                sort: usesSonora ? nil : library.sortOption,
                sonoraRevision: usesSonora ? sonora.catalog.revision : nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
#if os(macOS)
                MacLibrarySearchField(
                    text: $text, prompt: prompt,
                    accessibilityLabel: "Quick Search",
                    commands: .init(move: { _ = step($0) }, submit: submit, cancel: { dismiss() })
                )
                .focused($focused)
                .controlSize(.large)
#else
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($focused)
                    .submitLabel(.go)
                    .onSubmit(submit)
                    .onKeyPress(.downArrow) { step(1) }
                    .onKeyPress(.upArrow) { step(-1) }
#endif
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            if usesSonora && sonora.session == nil && !sonora.isLoading {
                ContentUnavailableView("Open Sonora", systemImage: "waveform",
                    description: Text("Sign in or try the offline demo in Trackfold’s main window."))
            } else if !usesSonora && library.authorizationStatus != .authorized {
                ContentUnavailableView("Library Access Required", systemImage: "lock",
                    description: Text("Allow music library access in Trackfold’s main window."))
            } else if (usesSonora ? sonora.isLoading : library.isLoading && library.isEmpty) || loaded != request {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: text)
            } else {
                results
            }
        }
#if os(macOS)
        .frame(width: 520, height: 398)
#endif
        .task(id: player.librarySource) {
            focused = true
            if !usesSonora { await library.loadIfAuthorized() }
        }
        .onChange(of: text) {
            if submitted != request { submitted = nil }
        }
        .task(id: request) {
            let input = request
            do {
                let songs: [PlayerTrack]
                if usesSonora {
                    guard let session = sonora.session else { matches = []; return }
                    let tracks = await sonora.catalog.quickSearch(input.text)
                    songs = tracks.map { .sonora($0, session) }
                } else {
                    songs = try await library.quickSearch(input.text).map(PlayerTrack.apple)
                }
                try Task.checkCancellation()
                guard input == request else { return }
                selection = 0
                matches = songs
                loaded = input
                if submitted == input, let first = songs.first { play(first) }
                submitted = nil
            } catch is CancellationError {
                return
            } catch {
                loaded = input
                matches = []
                submitted = nil
            }
        }
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(matches.enumerated(), id: \.offset) { index, song in
                        Button { play(song) } label: {
                            HStack(spacing: 12) {
                                PlayerTrackArtwork(track: song, size: 38)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(song.title).fontWeight(.medium)
                                    Text([song.artistName, song.albumTitle].compactMap { $0 }.joined(separator: " · "))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                Spacer()
                                if selection == index {
                                    Image(systemName: "return").foregroundStyle(.secondary)
                                }
                            }
                            .padding(8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(selection == index ? Color.accentColor.opacity(0.16) : .clear,
                                    in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityAddTraits(selection == index ? .isSelected : [])
                        .contextMenu {
                            switch song {
                            case .apple(let item):
                                QueueActions(player: player, songs: [item])
                            case .sonora(let item, let session):
                                SonoraQueueActions(player: player, track: item, session: session)
                            }
                        }
                        .id(index)
                    }
                }
                .padding(8)
            }
            .onChange(of: selection) { proxy.scrollTo(selection) }
            .onChange(of: loaded) { proxy.scrollTo(0, anchor: .top) }
        }
    }

    private func submit() {
        if loaded == request {
            if matches.indices.contains(selection) { play(matches[selection]) }
        } else {
            submitted = request
        }
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        guard loaded == request, !matches.isEmpty else { return .ignored }
        selection = min(matches.count - 1, max(0, selection + delta))
        return .handled
    }

    private func play(_ track: PlayerTrack) {
        switch track {
        case .apple(let song):
            let queue = library.sortedSongs
            guard let index = queue.firstIndex(where: { $0.id == song.id }) else { return }
            dismiss()
            Task { await player.play(at: index, in: queue) }
        case .sonora(let song, let session):
            let queue = sonora.catalog.tracks
            guard let index = queue.firstIndex(where: { $0.id == song.id }) else { return }
            dismiss()
            player.playSonora(queue, at: index, session: session)
        }
    }
}
