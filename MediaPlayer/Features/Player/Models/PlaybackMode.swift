import MusicKit

struct PlaybackMode: Codable, Equatable {
    enum Repeat: String, Codable, CaseIterable {
        case off, queue, one

        var title: String {
            switch self {
            case .off: "Repeat Off"
            case .queue: "Repeat Queue"
            case .one: "Repeat One"
            }
        }

        var systemImage: String {
            switch self {
            case .off: "arrow.right"
            case .queue: "repeat"
            case .one: "repeat.1"
            }
        }
    }

    var shuffle = false
    var repeatMode: Repeat = .off

    var title: String {
        shuffle ? "Shuffle, \(repeatMode.title)" : repeatMode.title
    }

    var systemImage: String {
        shuffle && repeatMode == .off ? "shuffle" : repeatMode.systemImage
    }

    var nativeRepeatMode: MusicPlayer.RepeatMode {
        switch repeatMode {
        case .off: .none
        case .queue: .all
        case .one: .one
        }
    }
}
