//
//  MusicLibraryMenu.swift
//  MediaPlayer
//
//

import SwiftUI

struct MusicLibraryMenu: View {
    @Binding var section: MusicLibrarySection
    @Binding var sortOption: MusicLibrarySortOption
    let isRefreshing: Bool
    @ObservedObject var player: MusicPlayerViewModel
    let onQuickSearch: () -> Void
    let onRevealSong: () -> Void
    let onRefresh: () -> Void

    var body: some View {
        Menu {
            Button("Quick Search", systemImage: "magnifyingglass", action: onQuickSearch)
#if os(iOS)
                .keyboardShortcut("k", modifiers: .command)
#endif
            Button("Show Current Song", systemImage: "music.note.list", action: onRevealSong)
                .disabled(player.currentTrack == nil)
            Section("Browse") {
                Picker("Browse Library", selection: $section) {
                    ForEach(MusicLibrarySection.allCases) { section in
                        Label(section.title, systemImage: section.systemImage)
                            .tag(section)
                    }
                }
            }

            if section == .songs || section == .favorites {
                Section("Sort Songs") {
                    Picker("Sort Songs", selection: $sortOption) {
                        ForEach(MusicLibrarySortOption.allCases) { option in
                            Text(option.title)
                                .tag(option)
                        }
                    }
                }
            }

            Divider()

            Button(action: onRefresh) {
                Label(
                    isRefreshing ? "Refreshing Library..." : "Refresh Library",
                    systemImage: "arrow.clockwise"
                )
            }
            .disabled(isRefreshing)
        } label: {
            Label(section.title, systemImage: section.systemImage)
        }
        .accessibilityLabel("Library Options")
    }
}
