import AVFoundation
import Foundation
import SonoraDemoSupport
import XCTest

@testable import SonoraKit

private actor Gate {
  var waiting = false
  private var release: CheckedContinuation<Void, Never>?

  func hold() async {
    await withCheckedContinuation {
      release = $0
      waiting = true
    }
  }

  func resume() {
    release?.resume()
    release = nil
  }
}

private struct Lagged: Transport {
  let gate: Gate
  let status: Int

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    await gate.hold()
    return Reply(
      data: Data("[]".utf8),
      http: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

final class IntegrationTests: XCTestCase {
  func testLogoutDuringLogin() async throws {
    let gate = Gate()
    let store = Memory(nil)
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: store)
    let task = Task {
      try await client.login { u in
        await gate.hold()
        return try callback(u)
      }
    }
    for _ in 0..<100 where !(await gate.waiting) { try await Task.sleep(nanoseconds: 1_000_000) }
    await expect(.authenticationInProgress) { try await client.login { u in try callback(u) } }
    try await client.logout()
    await gate.resume()
    do {
      try await task.value
      XCTFail()
    } catch is CancellationError {}
    let sent = await stub.calls.count
    XCTAssertEqual(sent, 0)
    XCTAssertNil(store.read())
  }

  func testPreviousSessionResponseIsDiscarded() async throws {
    for status in [200, 401] {
      let gate = Gate()
      let store = Memory()
      let client = SonoraClient(transport: Lagged(gate: gate, status: status), store: store)
      let task = Task { try await client.library() }
      for _ in 0..<100 where !(await gate.waiting) { try await Task.sleep(nanoseconds: 1_000_000) }
      store.save(Session(token: "later", expires: Date().addingTimeInterval(3600)))
      await gate.resume()
      do {
        _ = try await task.value
        XCTFail()
      } catch is CancellationError {}
      XCTAssertEqual(store.read()?.token, "later")
    }
  }

  func testCommandLimitsAndConsent() async throws {
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: Memory())
    let state = try snapshot()
    for op: PiCommand in [
      .play(tracks: []), .play(tracks: ["test-a"], startAt: 1),
      .add(tracks: Array(repeating: "test-a", count: 301)), .jump(position: -1),
      .remove(position: 2), .seek(seconds: 51),
    ] {
      await expect(.invalidRequest) { try await client.send(op, using: state) }
    }
    try await client.send(
      .play(tracks: ["test-a"], replaceForeign: true), using: snapshot(foreign: true))
    let calls = await stub.calls
    XCTAssertEqual(calls.count, 1)
    let payload =
      try JSONSerialization.jsonObject(with: XCTUnwrap(calls.first?.httpBody)) as! [String: Any]
    XCTAssertEqual(payload["replace"] as? Bool, true)
    XCTAssertEqual(payload["position"] as? Int, 0)
  }

  func testDemoDuplicateConflictAndIsolation() async throws {
    let client = try SonoraDemo.makeClient()
    let another = try SonoraDemo.makeClient()
    let track = try await client.library().first!
    let original = try await client.playerState()
    let id = UUID()
    let add = PiCommand.add(tracks: [track.id])
    try await client.send(add, using: original, requestID: id)
    try await client.send(add, using: original, requestID: id)
    await expect(.conflict) { try await client.send(.pause, using: original, requestID: id) }
    await expect(.conflict) { try await client.send(add, using: original) }
    let changed = try await client.playerState()
    XCTAssertEqual(changed.queue, [track.id])
    let other = try await another.playerState()
    XCTAssertTrue(other.queue.isEmpty)
    try await client.logout()
    await expect(.signInRequired) { _ = try await client.library() }
  }

  @MainActor func testPlayerDecodesFLACAndSeeks() async throws {
    let client = try SonoraDemo.makeClient()
    let tracks = try await client.library()
    let t = try XCTUnwrap(tracks.first)
    let art = try await client.cover(for: t)
    XCTAssertGreaterThan(art?.count ?? 0, 32)
    let item = try await client.playerItem(for: t)
    let asset = try XCTUnwrap(item.asset as? AVURLAsset)
    XCTAssertNil(asset.url.query)
    XCTAssertNotEqual(asset.url.scheme, "https")
    let duration = try await asset.load(.duration)
    XCTAssertEqual(duration.seconds, Double(t.seconds), accuracy: 0.1)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: try XCTUnwrap(audio.first), outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
    reader.add(output)
    reader.timeRange = CMTimeRange(
      start: CMTime(seconds: 10, preferredTimescale: 48000),
      duration: CMTime(seconds: 0.5, preferredTimescale: 48000))
    XCTAssertTrue(reader.startReading())
    let sample = try XCTUnwrap(output.copyNextSampleBuffer(), String(describing: reader.error))
    XCTAssertGreaterThan(CMSampleBufferGetNumSamples(sample), 0)
    XCTAssertEqual(CMSampleBufferGetPresentationTimeStamp(sample).seconds, 10, accuracy: 0.15)
    reader.cancelReading()
    let state = try await client.playerState()
    XCTAssertTrue(state.queue.isEmpty)
    withExtendedLifetime(item) {}
  }
}

extension IntegrationTests {
  func testDemoTransportControls() async throws {
    let client = try SonoraDemo.makeClient()
    let list = try await client.library()
    let track = try XCTUnwrap(list.first)
    var state = try await client.playerState()
    for (command, status, index) in [
      (PiCommand.play(tracks: [track.id, track.id, track.id]), PlayerState.Status.play, 0),
      (.pause, .pause, 0), (.seek(seconds: 12), .pause, 0), (.resume, .play, 0),
      (.jump(position: 2), .play, 2), (.previous, .play, 1), (.playNext(position: 0), .play, 0),
      (.next, .play, 1), (.remove(position: 0), .play, 0), (.stop, .stop, 0),
    ] {
      try await client.send(command, using: state)
      state = try await client.playerState()
      XCTAssertEqual(state.state, status)
      XCTAssertEqual(state.position, index)
      if case .seek = command { XCTAssertEqual(state.elapsed, 12) }
    }
    XCTAssertEqual(state.queue.count, 2)
  }
}

private actor InterruptedStream: Transport {
  private let stub = Stub()
  private var attempts = [URLRequest]()
  private let status: Int

  init(_ status: Int) { self.status = status }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    if request.httpMethod == "GET" {
      attempts.append(request)
      if attempts.count == 1 {
        if status == 0 { throw URLError(.networkConnectionLost) }
        await stub.configure(status, ["Retry-After": "0"])
      } else {
        await stub.configure()
      }
    }
    return try await stub.send(request, limit: limit)
  }

  func gets() -> [URLRequest] { attempts }
}

extension IntegrationTests {
  func testNewSessionCannotResumeEarlierStream() async throws {
    let store = Memory()
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: store)
    let info = try await client.streamInfo(for: track())
    store.save(Session(token: "new-user", expires: Date().addingTimeInterval(60)))
    do {
      _ = try await client.read(0..<4, from: info)
      XCTFail("Stream must not transfer to the new user")
    } catch is CancellationError {}
    let calls = await stub.calls
    XCTAssertEqual(calls.count, 1)
  }

  func testInterruptedReadReusesExactRange() async throws {
    for status in [429, 0] {
      let source = InterruptedStream(status)
      let client = SonoraClient(transport: source, store: Memory())
      let info = try await client.streamInfo(for: track())
      let bytes = try await client.read(0..<4, from: info)
      XCTAssertEqual(bytes, Data("fLaC".utf8))
      let requests = await source.gets()
      XCTAssertEqual(requests.count, 2)
      XCTAssertEqual(requests.first?.allHTTPHeaderFields, requests.last?.allHTTPHeaderFields)
    }
  }

  func testLimitsRetriesAndCancellation() async throws {
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: Memory())
    let info = try await client.streamInfo(for: track())
    await stub.configure(429, ["Retry-After": "0"])
    await expect(.rateLimited(retryAfter: 0)) { _ = try await client.read(0..<4, from: info) }
    let count = await stub.calls.count
    XCTAssertEqual(count, 4)
    await stub.configure(429, ["Retry-After": "3"])
    let task = Task { try await client.read(0..<4, from: info) }
    try await Task.sleep(nanoseconds: 50_000_000)
    task.cancel()
    do {
      _ = try await task.value
      XCTFail()
    } catch is CancellationError {}
    let total = await stub.calls.count
    XCTAssertEqual(total, 5)
  }
}
