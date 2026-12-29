import AVFoundation
import Foundation
import SonoraKit
import Testing
@testable import PlayerApp

@MainActor
struct SonoraIntegrationTests {
    private func song(_ id: String, folder: String, number: Int, title: String = "Café") throws -> SonoraTrack {
        let data = try JSONSerialization.data(withJSONObject: [
            "id": id, "title": title, "artist": "Mélodie", "album": "Live", "folder": folder,
            "size": 42, "number": number, "hz": 48000, "bits": 16, "seconds": 18, "cover": ""
        ])
        return try JSONDecoder().decode(SonoraTrack.self, from: data)
    }

    @Test func searchAndGroupByFolderWithoutDuplicateIDs() async throws {
        let second = try song("b", folder: "North", number: 2)
        let first = try song("a", folder: "North", number: 1)
        let other = try song("c", folder: "South", number: 1)
        let duplicate = try song("b", folder: "South", number: 2, title: "Duplicate")
        let catalog = SonoraCatalog([second, first, other, duplicate])
        #expect(catalog.byID["b"] == second)
        #expect(catalog.search("  CAFE   melodie north ") == [second, first])
        #expect(catalog.search("duplicate").isEmpty)
        let albums = await SonoraFilter(query: "", display: .albums, selection: nil).apply(catalog)
        #expect(albums.groups.count == 2)
        let north = try #require(albums.groups.first { $0.id == "North" })
        let list = await SonoraFilter(query: "", display: .albums, selection: north).apply(catalog)
        #expect(list.tracks == [first, second])
        let artists = await SonoraFilter(query: "", display: .artists, selection: nil).apply(catalog)
        #expect(artists.groups.count == 1)
    }

    @Test func quickSearchLimitsResultsWithoutTruncatingTheLibrary() async throws {
        let songs = try (1...55).map { try song(String($0), folder: "Autumn", number: $0) }
        let catalog = SonoraCatalog(songs)
        let first = await catalog.quickSearch("")
        let filtered = await catalog.quickSearch("autumn")
        #expect(first == Array(songs.prefix(50)))
        #expect(filtered == first)
        #expect(catalog.search("autumn") == songs)
    }

    @Test func demoProvidesCoverAndPlayableFLACWithoutAudioOutput() async throws {
        let library = SonoraLibrary()
        await library.connect(demo: true)
        let session = try #require(library.session)
        let song = try #require(library.catalog.tracks.first)
        #expect(session.demo)
        #expect(PlayerTrack.sonora(song, session).id == "demo:tide")
        let cover = await session.cover(song)
        #expect(cover?.isEmpty == false)
        let info = try await session.client.streamInfo(for: song)
        let header = try await session.client.read(0..<4, from: info)
        #expect(header == Data("fLaC".utf8))
        let item = try await session.client.playerItem(for: song)
        let duration = try await item.asset.load(.duration)
        #expect(abs(duration.seconds - Double(song.seconds)) < 1)
        await library.disconnect()
        #expect(library.catalog.tracks.isEmpty)
        let staleCover = await session.cover(song)
        #expect(staleCover == nil)
    }

    @Test func piRejectsStaleConfirmationAndDisconnectedSession() async throws {
        let library = SonoraLibrary()
        await library.connect(demo: true)
        let session = try #require(library.session)
        let song = try #require(library.catalog.tracks.first)
        let pi = PiRemote(session: session)
        await pi.refresh()
        let initial = try #require(pi.state)
        #expect(initial.queue.isEmpty)
        await pi.replace([song, song], snapshot: initial)
        let playing = try #require(pi.state)
        #expect(playing.queue == ["tide", "tide"])
        #expect(playing.state == .play)
        await pi.replace([song], snapshot: initial)
        #expect(pi.message != nil)
        await pi.send(.next, snapshot: playing)
        let next = try #require(pi.state)
        #expect(next.position == 1)
        await pi.send(.pause, snapshot: next)
        let paused = try #require(pi.state)
        #expect(paused.state == .pause)
        await library.disconnect()
        await pi.send(.resume, snapshot: paused)
        let final = try await session.client.playerState()
        #expect(final.state == .pause)
        await library.connect(demo: true)
        let fresh = try #require(library.session)
        let newState = try await fresh.client.playerState()
        #expect(newState.queue.isEmpty)
    }

    @Test func localPlaybackHonorsRepeatAndCancelsPendingStreamOnExit() async throws {
        let library = SonoraLibrary()
        await library.connect(demo: true)
        let session = try #require(library.session)
        let song = try #require(library.catalog.tracks.first)
        var queue = try #require(PlaybackQueue([song, song], startingAt: 1))
        #expect(queue.destination(delta: 1, automatic: true) == nil)
        queue.setMode(PlaybackMode(repeatMode: .queue))
        #expect(queue.destination(delta: 1, automatic: true) == 0)
        queue.setMode(PlaybackMode(repeatMode: .one))
        #expect(queue.destination(delta: 1, automatic: true) == 1)
        #expect(queue.destination(delta: -1, automatic: false) == 0)
        let stream = SonoraPlayback()
        library.onDisconnect = { stream.stop() }
        stream.start(queue, session: session)
        stream.pause()
        stream.seek(to: 4)
        #expect(stream.time.value == 4)
        await library.disconnect()
        await Task.yield()
        #expect(!stream.active)
        #expect(!stream.isPlaying)
        #expect(stream.queue == nil)
        #expect(stream.time.value == 0)
    }
}
