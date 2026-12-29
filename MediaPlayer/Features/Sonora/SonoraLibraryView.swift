import SonoraKit
import AuthenticationServices
import SwiftUI

struct SonoraLibraryView: View {
    @ObservedObject var library: SonoraLibrary
    @ObservedObject var player: MusicPlayerViewModel
    let onQuickSearch: () -> Void
    @State private var remote: RemoteRequest?
    @State private var details: PlayerTrack?
    @State private var display = SonoraDisplay.songs
    @State private var selection: SonoraGroup?

    private struct RemoteRequest: Identifiable {
        let id = UUID()
        let tracks: [SonoraTrack]
    }

    var body: some View {
        VStack(spacing: 0) {
            if let message = library.message {
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle")
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { library.message = nil }
                        .labelStyle(.iconOnly)
                }
                .font(.callout).padding().background(.quaternary)
            }
            if let session = library.session {
                browser(session)
                    .id(ObjectIdentifier(session))
            } else if library.isLoading {
                ProgressView("Opening Sonora…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                login.avoidsPlayerAccessory()
            }
        }
        .navigationTitle(library.session?.demo == true ? "Sonora Demo" : "Sonora")
        .onChange(of: library.session.map(ObjectIdentifier.init)) {
            selection = nil
            display = .songs
            results = SonoraResults()
            details = nil
            remote = nil
        }
        .sheet(item: $remote) { request in
            if let session = library.session {
                PiRemoteView(session: session, catalog: library.catalog, proposed: request.tracks)
            }
        }
        .sheet(item: $details) { track in PlayerTrackInfo(track: track) }
    }

    private var login: some View {
        ContentUnavailableView {
            Label("Your Sonora Library", systemImage: "waveform")
        } description: {
            Text("Stream original FLAC files from music.mlnn.me or control your Raspberry Pi.")
        } actions: {
            Button("Sign in with Clavis ID") {
#if os(macOS)
                let anchor = NSApp.keyWindow
#else
                let anchor = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .first(where: { $0.activationState == .foregroundActive })?.keyWindow
#endif
                guard let anchor else {
                    library.message = "Open Trackfold’s main window to sign in."
                    return
                }
                Task { await library.connect(window: anchor) }
            }
            .buttonStyle(.borderedProminent)
            Button("Try Offline Demo") { Task { await library.connect(demo: true) } }
                .buttonStyle(.bordered)
        }
    }

    private func browser(_ session: SonoraSession) -> some View {
        VStack(spacing: 0) {
            if let selection {
                HStack {
                    Button(display.rawValue, systemImage: "chevron.backward") { self.selection = nil }
                    Text(selection.title).font(.headline).lineLimit(1)
                    Spacer()
                }.padding(12)
            } else {
                Picker("Browse", selection: $display) {
                    ForEach(SonoraDisplay.allCases, id: \.self) { Text($0.rawValue) }
                }
                .labelsHidden().pickerStyle(.segmented).padding(12)
            }
            if session.demo {
                Label("Offline demo · Raspberry Pi is simulated", systemImage: "network.slash")
                    .font(.caption).foregroundStyle(.secondary).padding(.bottom, 8)
            }
            if library.isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                songs(session).id(library.catalog.revision)
            }
        }
        .searchable(text: $library.query, prompt: "Search Sonora")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Raspberry Pi", systemImage: "hifispeaker") {
                    remote = RemoteRequest(tracks: [])
                }
                .help("Raspberry Pi Remote")
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Quick Search", systemImage: "magnifyingglass", action: onQuickSearch)
                    Button("Refresh Sonora", systemImage: "arrow.clockwise") {
                        selection = nil
                        Task { await library.refresh() }
                    }.disabled(library.isLoading)
                    if case .sonora(let track, _) = player.currentTrack {
                        Button("Show Current Song", systemImage: "scope") {
                            library.query = ""
                            library.revealID = track.id
                        }
                    }
                    Divider()
                    Button(session.demo ? "Leave Demo" : "Sign Out", systemImage: "rectangle.portrait.and.arrow.right") {
                        Task { await library.disconnect() }
                    }
                } label: { Label("Sonora Options", systemImage: "ellipsis.circle") }
            }
        }
        .onChange(of: library.revealID, initial: true) {
            if library.revealID != nil { selection = nil; display = .songs }
        }
    }

    @State private var results = SonoraResults()
    private func songs(_ session: SonoraSession) -> some View {
        let filter = SonoraFilter(query: library.query, display: display, selection: selection)
        return ScrollViewReader { proxy in
            List {
                ForEach(results.groups) { group in
                    Button { selection = group } label: {
                        HStack(spacing: 12) {
                            PlayerTrackArtwork(track: .sonora(group.first, session), size: 46)
                            VStack(alignment: .leading) {
                                Text(group.title).font(.headline)
                                Text(group.subtitle).font(.subheadline).foregroundStyle(.secondary)
                            }.lineLimit(1)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                ForEach(results.tracks.enumerated(), id: \.element.id) { index, track in
                    let item = PlayerTrack.sonora(track, session)
                    HStack {
                        Button { player.playSonora(results.tracks, at: index, session: session) } label: {
                            SonoraRow(track: item, current: player.currentTrack?.id == item.id)
                        }.buttonStyle(.plain)
                        Menu {
                            SonoraQueueActions(player: player, track: track, session: session)
                            Button("Play on Raspberry Pi…", systemImage: "hifispeaker") {
                                remote = RemoteRequest(tracks: [track])
                            }
                            if (2...300).contains(results.tracks.count) {
                                Button("Send List to Pi…", systemImage: "list.bullet") {
                                    remote = RemoteRequest(tracks: results.tracks)
                                }
                            }
                            Button("Track Info", systemImage: "info.circle") { details = item }
                        } label: { Label("Track Options", systemImage: "ellipsis") }
                        .labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
                    }.id(track.id)
                }
            }
            .listStyle(.plain)
            .avoidsPlayerAccessory()
            .overlay {
                if results.tracks.isEmpty && results.groups.isEmpty {
                    if library.query.isEmpty {
                        ContentUnavailableView("No Sonora Tracks", systemImage: "music.note.list")
                    } else { ContentUnavailableView.search(text: library.query) }
                }
            }
            .task(id: filter) {
                let found = await filter.apply(library.catalog)
                guard !Task.isCancelled else { return }
                results = found
                await reveal(proxy)
            }
            .task(id: library.revealID) { await reveal(proxy) }
        }
    }

    private func reveal(_ proxy: ScrollViewProxy) async {
        guard let id = library.revealID, results.tracks.contains(where: { $0.id == id }) else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        proxy.scrollTo(id, anchor: .center)
        library.revealID = nil
    }
}

struct SonoraRow: View {
    let track: PlayerTrack
    let current: Bool

    var body: some View {
        HStack(spacing: 12) {
            PlayerTrackArtwork(track: track, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(track.title).fontWeight(.medium)
                Text([track.artistName, track.albumTitle].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            Spacer()
            if current { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.tint) }
            Text(TrackDurationFormatter.string(from: track.duration))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }.contentShape(Rectangle())
    }
}

enum SonoraDisplay: String, CaseIterable, Sendable {
    case songs = "Songs", albums = "Albums", artists = "Artists"
}

struct SonoraGroup: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let first: SonoraTrack
}

struct SonoraResults: Sendable {
    var tracks: [SonoraTrack] = []
    var groups: [SonoraGroup] = []
}

struct SonoraFilter: Equatable, Sendable {
    let query: String
    let display: SonoraDisplay
    let selection: SonoraGroup?

    @concurrent nonisolated func apply(_ catalog: SonoraCatalog) async -> SonoraResults {
        let matches = catalog.search(query)
        guard display != .songs else { return SonoraResults(tracks: matches) }
        func key(_ song: SonoraTrack) -> String { display == .albums ? song.folder : song.artist }
        if let selection {
            let group = matches.filter { key($0) == selection.id }
            return SonoraResults(tracks: group.sorted { ($0.folder, $0.number) < ($1.folder, $1.number) })
        }
        let groups = Dictionary(grouping: matches, by: key).compactMap { id, tracks -> SonoraGroup? in
            guard let first = tracks.first else { return nil }
            let name = display == .albums ? first.album : first.artist
            let count = tracks.count == 1 ? "1 song" : "\(tracks.count) songs"
            return SonoraGroup(id: id, title: name.isEmpty ? "Unknown" : name,
                               subtitle: display == .albums ? "\(first.artist) · \(count)" : count, first: first)
        }
        return SonoraResults(groups: groups.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })
    }
}

struct SonoraQueueActions: View {
    let player: MusicPlayerViewModel
    let track: SonoraTrack
    let session: SonoraSession

    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            player.enqueueSonora([track], at: .next, session: session)
        }
        Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") {
            player.enqueueSonora([track], at: .last, session: session)
        }
    }
}
