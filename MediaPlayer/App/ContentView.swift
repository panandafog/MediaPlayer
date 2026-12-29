//
//  ContentView.swift
//  MediaPlayer
//
//  Created by Andrey Pantyuhin on 31.05.2026.
//

import MusicKit
import SonoraKit
import SwiftUI

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
#if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var tagEditor: TagEditorModel
#endif

    @ObservedObject var player: MusicPlayerViewModel
    @ObservedObject var library: MusicLibraryViewModel
#if os(macOS)
    @ObservedObject var mainWindowNavigation: MainWindowNavigation
#endif
    @State private var navigationPath: [LibraryNavigationDestination] = []
    @State private var history = LibraryHistory()
    @State private var isShowingQuickSearch = false
    @State private var bottomAccessoryHeight: CGFloat = 0
    @State private var isShowingNowPlaying = false
    @AppStorage(PlayerSettingsKey.smartArtistSeparatorCharacters)
    private var smartArtistSeparatorCharacters =
        SmartArtistGroupingSettings.defaultSeparatorCharacters
    @AppStorage(PlayerSettingsKey.usesSmartArtistGrouping)
    private var usesSmartArtistGrouping = false
    @AppStorage(PlayerSettingsKey.resumesPlaybackOnLaunch)
    private var resumesPlaybackOnLaunch = false
#if os(iOS)
    @State private var isShowingSettings = false
    @State private var pendingNowPlayingDestination: LibraryNavigationDestination?
#endif

    var body: some View {
#if os(iOS)
        GeometryReader { geometry in
            let bottomInset = geometry.safeAreaInsets.bottom
            // A keyboard inset is much larger than the device's bottom edge inset.
            let deviceBottomInset =
                bottomInset < geometry.size.height / 4 ? bottomInset : 0

            content(bottomSafeAreaInset: deviceBottomInset)
                .frame(
                    width: geometry.size.width,
                    height: geometry.size.height + deviceBottomInset,
                    alignment: .top
                )
        }
#else
        content(bottomSafeAreaInset: 0)
#endif
    }

    private func content(bottomSafeAreaInset: CGFloat) -> some View {
        Group {
#if os(iOS)
            ZStack(alignment: .bottom) {
                navigationContent
                bottomAccessory(bottomSafeAreaInset: bottomSafeAreaInset)
            }
#else
            navigationContent
                .overlay(alignment: .bottom) {
                    bottomAccessory(bottomSafeAreaInset: bottomSafeAreaInset)
                }
#endif
        }
#if os(iOS)
        .sheet(
            isPresented: $isShowingNowPlaying,
            onDismiss: openPendingNowPlayingDestination
        ) {
            NowPlayingFullScreenView(
                player: player,
                onOpenArtist: openArtistFromNowPlaying,
                onOpenAlbum: openAlbumFromNowPlaying
            )
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $isShowingQuickSearch) {
            QuickSearchView(library: library, player: player)
        }
        .sheet(isPresented: $isShowingSettings) {
            PlayerSettingsView()
        }
#endif
        .task(id: player.librarySource) {
            updateSmartArtistGrouping()
            if player.librarySource == .sonora {
                await player.sonora.restore()
            } else {
                await loadLibraryAndRestorePlayback()
            }
#if os(macOS)
            openRequestedMainWindowDestination()
#endif
        }
        .onChange(of: scenePhase) {
            if scenePhase == .active {
                player.refreshPlaybackState()

                Task {
                    await loadLibraryAndRestorePlayback()
                }
            } else {
                player.savePlaybackPosition()
            }
        }
        .onChange(of: usesSmartArtistGrouping) {
            resetNavigation()
            updateSmartArtistGrouping()
        }
        .onChange(of: smartArtistSeparatorCharacters) {
            resetNavigation()
            updateSmartArtistGrouping()
        }
        .onReceive(library.$songs) { songs in
            player.refreshMetadata(from: songs)
        }
#if os(macOS)
        .onChange(of: mainWindowNavigation.request) {
            openRequestedMainWindowDestination()
        }
#endif
        .alert(
            "Error",
            isPresented: Binding(
                get: { library.errorMessage != nil },
                set: { isPresented in
                    if !isPresented {
                        library.clearError()
                    }
                }
            )
        ) {
            Button("OK", action: library.clearError)
        } message: {
            Text(library.errorMessage ?? "")
        }
    }

    @ViewBuilder
    private var navigationContent: some View {
        if player.librarySource == .sonora {
            NavigationStack {
                SonoraLibraryView(library: player.sonora, player: player, onQuickSearch: quickSearch)
                    .toolbar {
                        ToolbarItem(placement: .navigation) { sourceMenu }
#if os(macOS)
                        ToolbarItem(placement: .primaryAction) {
                            SettingsLink { Label("Settings", systemImage: "gearshape") }
                        }
                        ToolbarItem(placement: .secondaryAction) {
                            Button("Tag Editor", systemImage: "tag") {
                                tagEditor.open()
                                openWindow(id: TagEditorModel.windowID)
                            }
                        }
#else
                        ToolbarItem(placement: .secondaryAction) {
                            Button("Settings", systemImage: "gearshape") { isShowingSettings = true }
                        }
#endif
                    }
            }
            .environment(\.playerAccessoryHeight, bottomAccessoryHeight)
        } else {
            appleNavigation
        }
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Music Source", selection: $player.librarySource) {
                ForEach(LibrarySource.allCases) { source in
                    Label(source.rawValue, systemImage: source == .apple ? "music.note" : "externaldrive.connected.to.line.below")
                        .tag(source)
                }
            }
        } label: {
            Label("Music Source", systemImage: "music.note.house")
        }
        .help("Choose Apple Music or Sonora")
    }

    private var appleNavigation: some View {
        NavigationStack(path: Binding(
            get: { navigationPath },
            set: { newPath in
                var next = currentPage
                next.path = newPath
                navigate(to: next, nativePop: newPath.count < navigationPath.count)
            }
        )) {
            MusicLibraryView(
                library: library,
                player: player
            )
            .navigationTitle(library.section.title)
            .toolbar {
                ToolbarItem(placement: .navigation) { sourceMenu }
                if navigationPath.isEmpty && (history.canGoBack || history.canGoForward) {
                    ToolbarItemGroup(placement: .navigation) {
                        Button("Back", systemImage: "chevron.backward", action: goBack)
                            .disabled(!history.canGoBack)
                        Button("Forward", systemImage: "chevron.forward", action: goForward)
                            .disabled(!history.canGoForward)
                    }
                }
#if os(macOS)
                ToolbarItemGroup(placement: .primaryAction) {
                    if library.authorizationStatus == .authorized,
                       navigationPath.isEmpty {
                        MacLibrarySearchField(text: $library.searchText)
                            .frame(width: 230)
                    }

                    if library.authorizationStatus == .authorized {
                        libraryMenu
                    }

                    SettingsLink {
                        Label("Settings", systemImage: "gearshape")
                    }
                    Button("Tag Editor", systemImage: "tag") {
                        tagEditor.open()
                        openWindow(id: TagEditorModel.windowID)
                    }
                }
#else
                if library.authorizationStatus == .authorized {
                    ToolbarItem(placement: .primaryAction) {
                        libraryMenu
                    }
                }

                ToolbarItem(placement: .secondaryAction) {
                    Button {
                        isShowingSettings = true
                    } label: {
                        Label("Settings", systemImage: "gearshape")
                    }
                }
#endif
            }
            .navigationDestination(for: LibraryNavigationDestination.self) { destination in
                LibraryNavigationDestinationView(
                    destination: destination,
                    library: library,
                    player: player
                )
                .toolbar {
                    if history.canGoForward {
                        ToolbarItem(placement: .navigation) {
                            Button("Forward", systemImage: "chevron.forward", action: goForward)
                        }
                    }
                }
            }
        }
        .environmentObject(library)
        .environment(\.playerAccessoryHeight, bottomAccessoryHeight)
#if os(iOS)
        .searchable(
            text: $library.searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "Search library"
        )
#endif
    }

    private func refreshLibrary() {
        Task {
            await library.loadLibrary()
            await player.restorePlaybackIfNeeded(
                from: library.songs,
                startsPlaying: resumesPlaybackOnLaunch
            )
        }
    }

    private var libraryMenu: some View {
        MusicLibraryMenu(
            section: Binding(
                get: { library.section },
                set: { section in
                    if section != library.section { navigate(to: LibraryPage(section: section)) }
                }
            ),
            sortOption: $library.sortOption,
            isRefreshing: library.isLoading,
            player: player,
            onQuickSearch: quickSearch,
            onRevealSong: revealSong,
            onRefresh: refreshLibrary
        )
    }

    private func loadLibraryAndRestorePlayback() async {
        guard player.librarySource == .apple else { return }
        await library.loadIfAuthorized()
        await player.restorePlaybackIfNeeded(
            from: library.songs,
            startsPlaying: resumesPlaybackOnLaunch
        )
    }

    private func updateSmartArtistGrouping() {
        library.configureSmartArtistGrouping(
            isEnabled: usesSmartArtistGrouping,
            separatorCharacters: smartArtistSeparatorCharacters
        )
    }

    private func openNowPlaying() {
#if os(macOS)
        openWindow(id: PlayerWindow.id)
#else
        isShowingNowPlaying = true
#endif
    }

    private func openArtist(for song: Song) {
        guard let artist = library.artist(containing: song) else {
            return
        }

        open(.artist(artist.id))
    }

    private func openAlbum(for song: Song) {
        guard let album = library.album(containing: song) else {
            return
        }

        open(.album(album.id))
    }

    private var currentPage: LibraryPage {
        LibraryPage(section: library.section, path: navigationPath, search: library.searchText)
    }

    private func resetNavigation() {
        history = LibraryHistory()
        navigationPath = []
        library.finishReveal()
    }

    private func apply(_ page: LibraryPage) {
        library.finishReveal()
        if library.section != page.section { library.section = page.section }
        if library.searchText != page.search { library.searchText = page.search }
        if navigationPath != page.path { navigationPath = page.path }
    }

    private func navigate(to page: LibraryPage, nativePop: Bool = false) {
        guard page != currentPage else { return }
        history.record(from: currentPage, to: page, nativePop: nativePop)
        apply(page)
    }

    private func goBack() {
        let page = currentPage
        if let prior = history.back(from: page) { apply(prior) }
    }

    private func goForward() {
        let page = currentPage
        if let next = history.forward(from: page) { apply(next) }
    }

    private func quickSearch() {
#if os(macOS)
        openWindow(id: QuickSearchView.windowID)
#else
        isShowingQuickSearch = true
#endif
    }

    private func revealSong() {
        if case .sonora(let track, _) = player.currentTrack {
            player.librarySource = .sonora
            player.sonora.query = ""
            player.sonora.revealID = track.id
            return
        }
        player.librarySource = .apple
        guard let song = player.currentSong else { return }
        navigate(to: LibraryPage(section: .songs))
        library.requestReveal(song.id)
    }

    private func open(_ destination: LibraryNavigationDestination) {
        player.librarySource = .apple
        var next = currentPage
        if let index = navigationPath.lastIndex(of: destination) {
            next.path = Array(navigationPath.prefix(index + 1))
        } else {
            next.path.append(destination)
        }
        navigate(to: next)
    }

#if os(macOS)
    private func openRequestedMainWindowDestination() {
        guard let request = mainWindowNavigation.request else {
            return
        }

        switch request.action {
        case .open(let destination): open(destination)
        case .revealSong: revealSong()
        case .back: if player.librarySource == .apple { goBack() }
        case .forward: if player.librarySource == .apple { goForward() }
        }
        mainWindowNavigation.consume(request.id)
    }
#endif

    private func bottomAccessory(bottomSafeAreaInset: CGFloat) -> some View {
        NowPlayingBarContainer(
            player: player,
            bottomSafeAreaInset: bottomSafeAreaInset,
            onOpenDetails: openNowPlaying,
            onOpenArtist: openArtist,
            onOpenAlbum: openAlbum
        )
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.height
        } action: { height in
            bottomAccessoryHeight = height
        }
    }

#if os(iOS)
    private func openArtistFromNowPlaying(_ song: Song) {
        guard let artist = library.artist(containing: song) else {
            return
        }

        closeNowPlayingAndOpen(.artist(artist.id))
    }

    private func openAlbumFromNowPlaying(_ song: Song) {
        guard let album = library.album(containing: song) else {
            return
        }

        closeNowPlayingAndOpen(.album(album.id))
    }

    private func closeNowPlayingAndOpen(_ destination: LibraryNavigationDestination) {
        pendingNowPlayingDestination = destination
        isShowingNowPlaying = false
    }

    private func openPendingNowPlayingDestination() {
        guard let destination = pendingNowPlayingDestination else {
            return
        }

        pendingNowPlayingDestination = nil
        open(destination)
    }
#endif
}

#Preview {
#if os(macOS)
    ContentView(
        player: MusicPlayerViewModel(),
        library: MusicLibraryViewModel(),
        mainWindowNavigation: MainWindowNavigation()
    )
    .environmentObject(ArtworkAccentTheme())
    .environmentObject(TagEditorModel())
#else
    ContentView(player: MusicPlayerViewModel(), library: MusicLibraryViewModel())
        .environmentObject(ArtworkAccentTheme())
#endif
}
