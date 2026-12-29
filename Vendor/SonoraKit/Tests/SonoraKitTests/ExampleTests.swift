import AVFoundation
import SonoraDemoSupport
import XCTest

@testable import ExampleModel
@testable import SonoraKit

@MainActor final class ExampleTests: XCTestCase {
  func testPreviewAndPiAreIndependent() async throws {
    let model = PlayerModel()
    model.player.isMuted = true
    try await model.startDemo()
    XCTAssertFalse(model.live)
    XCTAssertEqual(model.tracks.count, 1)
    let song = try XCTUnwrap(model.current)
    XCTAssertNotNil(model.cover)
    let item = try XCTUnwrap(model.player.currentItem)
    for _ in 0..<200 where item.status == .unknown { try await Task.sleep(nanoseconds: 25_000_000) }
    XCTAssertEqual(item.status, .readyToPlay, String(describing: item.error))
    XCTAssertEqual(model.player.rate, 0)
    await model.seek(to: 11)
    XCTAssertEqual(model.player.currentTime().seconds, 11, accuracy: 0.2)
    XCTAssertEqual(model.pi?.queue, [])
    try await model.send(.play(tracks: [song.id]))
    XCTAssertEqual(model.pi?.state, .play)
    XCTAssertEqual(model.player.rate, 0)
    try await model.select(song)
    XCTAssertEqual(model.pi?.state, .play)
    try await model.startDemo()
    XCTAssertEqual(model.pi?.queue, [])
  }

  func testDemoCannotOpenLiveBrowser() async throws {
    let client = try SonoraDemo.makeClient()
    await expect(.forbidden) {
      try await client.login { u in
        XCTFail("No browser in demo mode")
        return try callback(u)
      }
    }
  }
}
