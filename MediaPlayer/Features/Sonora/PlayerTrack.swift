import SonoraKit
import MusicKit
import SwiftUI

enum PlayerTrack: Identifiable {
    case apple(Song)
    case sonora(SonoraTrack, SonoraSession)

    var id: String {
        switch self {
        case .apple(let song): "apple:" + song.id.rawValue
        case .sonora(let track, let session): (session.demo ? "demo:" : "sonora:") + track.id
        }
    }

    var appleSong: Song? {
        if case .apple(let song) = self { return song }
        return nil
    }

    var title: String {
        switch self {
        case .apple(let song): song.title
        case .sonora(let track, _): track.title
        }
    }

    var artistName: String {
        switch self {
        case .apple(let song): song.artistName
        case .sonora(let track, _): track.artist
        }
    }

    var albumTitle: String? {
        switch self {
        case .apple(let song): song.albumTitle
        case .sonora(let track, _): track.album
        }
    }

    var duration: TimeInterval? {
        switch self {
        case .apple(let song): song.duration
        case .sonora(let track, _): Double(track.seconds)
        }
    }
}

struct PlayerTrackArtwork: View {
    let track: PlayerTrack
    let size: CGFloat
    var usesHighResolutionSource = false
    var cornerRadius: CGFloat? = nil
    var highResolutionState: Binding<HighResolutionArtworkState>? = nil

    var body: some View {
        switch track {
        case .apple(let song):
            SongArtwork(artwork: song.artwork, size: size, usesHighResolutionSource: usesHighResolutionSource,
                        cornerRadius: cornerRadius, highResolutionState: highResolutionState)
        case .sonora(let song, let session):
            SonoraCover(track: song, session: session, size: size, radius: cornerRadius ?? 7)
                .id(track.id)
        }
    }
}

private struct SonoraCover: View {
    let track: SonoraTrack
    let session: SonoraSession
    let size: CGFloat
    let radius: CGFloat
    @State private var image: Image?

    var body: some View {
        Group {
            if let image { image.resizable().scaledToFill() }
            else { SongArtwork(artwork: nil, size: size, cornerRadius: radius) }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .task(id: track.cover) {
            image = nil
            guard let data = await session.cover(track), !Task.isCancelled else { return }
#if os(macOS)
            image = NSImage(data: data).map(Image.init(nsImage:))
#else
            image = UIImage(data: data).map(Image.init(uiImage:))
#endif
        }
    }
}

struct PlayerTrackInfo: View {
    let track: PlayerTrack
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch track {
        case .apple(let song):
            TrackDetailsView(song: song)
        case .sonora(let item, let session):
            NavigationStack {
                List {
                    HStack(spacing: 16) {
                        PlayerTrackArtwork(track: track, size: 96)
                        VStack(alignment: .leading) {
                            Text(item.title).font(.headline)
                            Text(item.artist)
                            Text(item.album).foregroundStyle(.secondary)
                        }
                    }
                    LabeledContent("Source", value: session.demo ? "Sonora Demo" : "Sonora")
                    LabeledContent("Audio", value: "FLAC · \(item.hz) Hz · \(item.bits) bit")
                    LabeledContent("Track", value: String(item.number))
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                    LabeledContent("Folder", value: item.folder)
                }
                .navigationTitle("Track Info")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
#if os(macOS)
            .frame(minWidth: 420, minHeight: 420)
#endif
        }
    }
}
