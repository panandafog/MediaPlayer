import AVFoundation
import AuthenticationServices
import Combine
import Foundation
import SonoraDemoSupport
import SonoraKit

@MainActor final class PlayerModel: ObservableObject {
  let player = AVPlayer()
  @Published private(set) var tracks = [Track]()
  @Published private(set) var current: Track?
  @Published private(set) var pi: PlayerState?
  @Published private(set) var live = false
  @Published private(set) var cover: Data?
  private var client: SonoraClient?
  private let server = SonoraClient()

  func startDemo() async throws {
    try await load(SonoraDemo.makeClient(), live: false)
  }

  func connect(presenting window: ASPresentationAnchor) async throws {
    if try await !server.isSignedIn() {
      try await server.signIn(presenting: window)
    }
    try await load(server, live: true)
  }

  func disconnect() async throws {
    reset()
    do { try await server.logout() } catch {
      try await startDemo()
      throw error
    }
    try await startDemo()
  }

  private func reset() {
    player.pause()
    player.replaceCurrentItem(with: nil)
    current = nil
    cover = nil
    pi = nil
    client = nil
    tracks = []
    live = false
  }

  private func load(_ source: SonoraClient, live: Bool) async throws {
    reset()
    self.live = live
    client = source
    tracks = try await source.library()
    pi = try? await source.playerState()
    if let first = tracks.first { try await select(first) }
  }

  func select(_ track: Track) async throws {
    guard let client else { throw SonoraError.signInRequired }
    player.pause()
    let item = try await client.playerItem(for: track)
    player.replaceCurrentItem(with: item)
    current = track
    cover = nil
    cover = try? await client.cover(for: track)
  }

  func refreshPi() async throws {
    guard let client else { throw SonoraError.signInRequired }
    pi = try await client.playerState()
  }

  func send(_ command: PiCommand) async throws {
    guard let client, let snapshot = pi else { throw SonoraError.offline }
    do { try await client.send(command, using: snapshot) } catch {
      pi = try? await client.playerState()
      throw error
    }
    try await refreshPi()
  }

  func seek(to seconds: Double) async {
    let time = CMTime(seconds: seconds, preferredTimescale: 600)
    await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
  }
}
