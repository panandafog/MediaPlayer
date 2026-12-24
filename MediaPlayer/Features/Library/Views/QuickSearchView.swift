import MusicKit
import SwiftUI

struct QuickSearchView: View {
    static let windowID = "quick-search"

    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: MusicLibraryViewModel
    let player: MusicPlayerViewModel
    @State private var text = ""
    @State private var matches: [Song] = []
    @State private var selection = 0
    @State private var loaded: Request?
    @State private var submitted: Request?
    @FocusState private var focused: Bool

    private struct Request: Equatable {
        let text: String
        let revision: Int
        let sort: MusicLibrarySortOption
    }

    private var request: Request {
        Request(text: text, revision: library.revision, sort: library.sortOption)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
#if os(macOS)
                MacLibrarySearchField(
                    text: $text, prompt: "Song, artist, album, genre or year",
                    accessibilityLabel: "Quick Search",
                    commands: .init(move: { _ = step($0) }, submit: submit, cancel: { dismiss() })
                )
                .focused($focused)
                .controlSize(.large)
#else
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Song, artist, album, genre or year", text: $text)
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
            if library.authorizationStatus != .authorized {
                ContentUnavailableView("Library Access Required", systemImage: "lock",
                    description: Text("Allow music library access in Trackfold’s main window."))
            } else if library.isLoading && library.isEmpty || loaded != request {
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
        .task {
            focused = true
            await library.loadIfAuthorized()
        }
        .onChange(of: text) {
            if submitted != request { submitted = nil }
        }
        .task(id: request) {
            let input = request
            do {
                let songs = try await library.quickSearch(input.text)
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
                                SongArtwork(artwork: song.artwork, size: 38)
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
                        .contextMenu { QueueActions(player: player, songs: [song]) }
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

    private func play(_ song: Song) {
        let queue = library.sortedSongs
        guard let index = queue.firstIndex(where: { $0.id == song.id }) else { return }
        dismiss()
        Task { await player.play(at: index, in: queue) }
    }
}
