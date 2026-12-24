//
//  MainWindowNavigation.swift
//  MediaPlayer
//
//

#if os(macOS)
import Combine
import Foundation

@MainActor
final class MainWindowNavigation: ObservableObject {
    enum Action: Equatable {
        case open(LibraryNavigationDestination)
        case revealSong
        case back
        case forward
    }

    struct Request: Equatable {
        let id = UUID()
        let action: Action
    }

    static let windowID = "main-library"

    @Published private(set) var request: Request?

    func open(_ destination: LibraryNavigationDestination) {
        send(.open(destination))
    }

    func send(_ action: Action) {
        request = Request(action: action)
    }

    func consume(_ requestID: UUID) {
        guard request?.id == requestID else {
            return
        }

        request = nil
    }
}
#endif
