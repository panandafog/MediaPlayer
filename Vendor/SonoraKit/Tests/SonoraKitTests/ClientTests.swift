import AVFoundation
import CryptoKit
import Foundation
import SonoraDemoSupport
import XCTest

@testable import SonoraKit

final class Memory: SessionStore, @unchecked Sendable {
  private let lock = NSLock()
  private var value: Session?

  init(_ token: String? = "unit", seconds: Double = 3600) {
    value = token.map { Session(token: $0, expires: Date().addingTimeInterval(seconds)) }
  }

  func read() -> Session? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func save(_ value: Session?) {
    lock.lock()
    defer { lock.unlock() }
    self.value = value
  }
}

let trackJSON =
  #"{"id":"test-a","title":"A","album":"Album","artist":"Example","size":12,"number":1,"hz":48000,"bits":24,"seconds":42,"cover":"test-a","folder":"a"}"#
func track(_ id: String = "test-a", cover: String = "test-a") throws -> Track {
  let raw = trackJSON.replacingOccurrences(of: #""id":"test-a""#, with: "\"id\":\"\(id)\"")
    .replacingOccurrences(of: #""cover":"test-a""#, with: "\"cover\":\"\(cover)\"")
  return try JSONDecoder().decode(Track.self, from: Data(raw.utf8))
}

func snapshot(_ state: String = "play", foreign: Bool = false) throws -> PlayerState {
  let raw = """
    {"state":"\(state)","revision":"8/42/play","queue":["test-a","test-a"],"position":0,"elapsed":1.5,"duration":42,"foreign":\(foreign),"failed":false,"audio":"48000:24:2"}
    """
  return try JSONDecoder().decode(PlayerState.self, from: Data(raw.utf8))
}

actor Stub: Transport {
  var calls = [URLRequest]()
  var status: Int?
  var headers: [String: String] = [:]
  var body: Data?
  var fail = false

  func configure(
    _ code: Int? = nil, _ headers: [String: String] = [:], _ data: Data? = nil, fail: Bool = false
  ) {
    status = code
    self.headers = headers
    body = data
    self.fail = fail
  }

  func send(_ request: URLRequest, limit: Int) async throws -> Reply {
    calls.append(request)
    if fail { throw URLError(.notConnectedToInternet) }
    let u = request.url!
    var code = 200
    var h = [String: String]()
    var data = Data()
    switch u.path {
    case "/api/v1/session":
      data = Data(#"{"access_token":"fake-only","expires_in":3600,"token_type":"Bearer"}"#.utf8)
    case "/api/v1/library": data = Data("[\(trackJSON)]".utf8)
    case "/api/v1/cover/test-a":
      data = Data([255, 216])
      h["Content-Type"] = "image/jpeg"
    case "/api/v1/state":
      data = Data(
        #"{"state":"stop","revision":"1//stop","queue":[],"position":-1,"elapsed":0,"duration":0,"foreign":false,"failed":false,"audio":""}"#
          .utf8)
    case "/api/v1/control": break
    case "/auth/logout": code = 204
    case "/api/v1/tracks/test-a/stream":
      h = [
        "Content-Type": "audio/flac", "ETag": "\"v1\"", "Content-Length": "12",
        "Accept-Ranges": "bytes",
      ]
      if request.httpMethod == "GET" {
        data = Data("fLaC".utf8)
        code = 206
        h["Content-Range"] = "bytes 0-3/12"
        h["Content-Length"] = "4"
      }
    default: code = 404
    }
    h.merge(headers) { _, b in b }
    return Reply(
      data: body ?? data,
      http: HTTPURLResponse(url: u, statusCode: status ?? code, httpVersion: nil, headerFields: h)!)
  }
}

func expect(_ error: SonoraError, _ work: () async throws -> Void) async {
  do {
    try await work()
    XCTFail("Expected \(error)")
  } catch let result as SonoraError { XCTAssertEqual(result, error) } catch {
    XCTFail("Unexpected error")
  }
}

func callback(_ start: URL, override: String? = nil) throws -> URL {
  let q = try XCTUnwrap(URLComponents(url: start, resolvingAgainstBaseURL: false)?.queryItems)
  XCTAssertEqual(start.host, "music.mlnn.me")
  XCTAssertEqual(start.path, "/auth/mobile")
  XCTAssertEqual(q.first { $0.name == "code_challenge_method" }?.value, "S256")
  let state = try XCTUnwrap(q.first { $0.name == "state" }?.value)
  return URL(string: "me.mlnn.music:/oauth/callback?state=\(override ?? state)&code=one-time")!
}

actor URLRecord {
  var last: URL?

  func capture(_ u: URL) { last = u }
}

final class ClientTests: XCTestCase {
  func testLoginAndPKCE() async throws {
    let store = Memory(nil)
    let stub = Stub()
    let log = URLRecord()
    let client = SonoraClient(transport: stub, store: store)
    try await client.login { u in
      await log.capture(u)
      return try callback(u)
    }
    let list = try await client.library()
    XCTAssertEqual(list.first?.bits, 24)
    let calls = await stub.calls
    XCTAssertEqual(calls.map { $0.url!.path }, ["/api/v1/session", "/api/v1/library"])
    let req = try XCTUnwrap(calls.first)
    XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
    let json = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(req.httpBody))
    XCTAssertEqual(json["code"], "one-time")
    let verifier = try XCTUnwrap(json["code_verifier"])
    let digest = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    let start = await log.last
    let query = URLComponents(url: try XCTUnwrap(start), resolvingAgainstBaseURL: false)?.queryItems
    XCTAssertEqual(query?.first { $0.name == "code_challenge" }?.value, digest)
    XCTAssertEqual(calls.last?.value(forHTTPHeaderField: "Authorization"), "Bearer fake-only")
    XCTAssertFalse(calls.contains { $0.url!.absoluteString.contains("fake-only") })
    XCTAssertEqual(store.read()?.token, "fake-only")
    try await client.logout()
    XCTAssertNil(store.read())
    let paths = await stub.calls.map { $0.url!.path }
    XCTAssertEqual(paths.last, "/auth/logout")
  }

  func testInvalidCallbacksNeverExchange() async throws {
    let store = Memory(nil)
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: store)
    for variant in ["state", "authority", "path", "scheme", "fragment", "duplicate"] {
      await expect(.invalidCallback) {
        try await client.login { url in
          let valid = try callback(url, override: variant == "state" ? "wrong" : nil).absoluteString
          switch variant {
          case "authority":
            return URL(string: valid.replacingOccurrences(of: ":/", with: "://elsewhere/"))!
          case "path":
            return URL(string: valid.replacingOccurrences(of: "callback", with: "other"))!
          case "scheme":
            return URL(string: valid.replacingOccurrences(of: "me.mlnn.music", with: "alien"))!
          case "duplicate": return URL(string: valid + "&code=two")!
          case "fragment": return URL(string: valid + "#token")!
          default: return URL(string: valid)!
          }
        }
      }
    }
    let sent = await stub.calls.count
    XCTAssertEqual(sent, 0)
  }

  func testRangeAndVersions() async throws {
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: Memory())
    let info = try await client.streamInfo(for: track())
    let data = try await client.read(0..<4, from: info)
    XCTAssertEqual(data, Data("fLaC".utf8))
    let calls = await stub.calls
    XCTAssertEqual(calls.map { $0.httpMethod }, ["HEAD", "GET"])
    XCTAssertEqual(calls.last?.value(forHTTPHeaderField: "Range"), "bytes=0-3")
    XCTAssertEqual(calls.last?.value(forHTTPHeaderField: "If-Range"), "\"v1\"")
    XCTAssertTrue(
      calls.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer unit" })
    await stub.configure(200)
    await expect(.streamChanged) { _ = try await client.read(0..<4, from: info) }
    await stub.configure(206, ["ETag": "\"v2\""])
    await expect(.streamChanged) { _ = try await client.read(0..<4, from: info) }
    await stub.configure(206, ["Content-Range": "bytes 1-4/12"])
    await expect(.invalidResponse) { _ = try await client.read(0..<4, from: info) }
    await stub.configure(206, [:], Data([0]))
    await expect(.invalidResponse) { _ = try await client.read(0..<4, from: info) }
    await expect(.invalidRange) { _ = try await client.read(4..<13, from: info) }
  }

  func testCoverAndState() async throws {
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: Memory())
    let empty = try await client.cover(for: track(cover: ""))
    XCTAssertNil(empty)
    let art = try await client.cover(for: track())
    XCTAssertEqual(art, Data([255, 216]))
    let state = try await client.playerState()
    XCTAssertEqual(state.state, .stop)
    await expect(.invalidRequest) { _ = try await client.cover(for: track(cover: "../state")) }
    let count = await stub.calls.count
    XCTAssertEqual(count, 2)
  }

  func testCommands() async throws {
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: Memory())
    let state = try snapshot()
    let ops: [PiCommand] = [
      .play(tracks: ["test-a"]), .add(tracks: ["test-a"]), .jump(position: 1), .remove(position: 1),
      .playNext(position: 1), .pause, .resume, .stop, .next, .previous, .seek(seconds: 12),
    ]
    for op in ops { try await client.send(op, using: state) }
    let rid = UUID()
    try await client.send(.pause, using: state, requestID: rid)
    try await client.send(.pause, using: state, requestID: rid)
    await expect(.foreignQueue) {
      try await client.send(.play(tracks: ["test-a"]), using: snapshot(foreign: true))
    }
    await expect(.offline) { try await client.send(.pause, using: snapshot("offline")) }
    await expect(.invalidRequest) { try await client.send(.seek(seconds: -1), using: state) }
    await expect(.invalidRequest) { try await client.send(.playNext(position: 0), using: state) }
    let calls = await stub.calls
    let payload = try calls.map {
      try JSONSerialization.jsonObject(with: XCTUnwrap($0.httpBody)) as! [String: Any]
    }
    XCTAssertEqual(
      payload.map { $0["action"] as? String },
      [
        "play", "add", "jump", "remove", "playNext", "pause", "resume", "stop", "next", "previous",
        "seek", "pause", "pause",
      ])
    XCTAssertTrue(payload.allSatisfy { $0["revision"] as? String == state.revision })
    XCTAssertEqual(payload.last?["request"] as? String, rid.uuidString)
    XCTAssertEqual(calls.last?.httpBody, calls.dropLast().last?.httpBody)
    XCTAssertTrue(calls.allSatisfy { $0.url?.path == "/api/v1/control" && $0.httpMethod == "POST" })
  }

  func testHTTPFailuresAndLogout() async throws {
    let store = Memory()
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: store)
    let statuses: [Int: SonoraError] = [
      403: .forbidden, 404: .notFound, 409: .conflict, 416: .invalidRange,
      429: .rateLimited(retryAfter: 4), 503: .serviceUnavailable,
    ]
    for (status, error) in statuses {
      await stub.configure(status, ["Retry-After": "4"])
      await expect(error) { _ = try await client.library() }
    }
    await stub.configure(401)
    await expect(.signInRequired) { _ = try await client.library() }
    XCTAssertNil(store.read())
    store.save(Session(token: "another", expires: Date().addingTimeInterval(60)))
    await stub.configure(fail: true)
    do {
      try await client.logout()
      XCTFail()
    } catch {}
    XCTAssertNil(store.read())
  }

  func testExpiry() async throws {
    let store = Memory("old", seconds: -1)
    let stub = Stub()
    let client = SonoraClient(transport: stub, store: store)
    await expect(.signInRequired) { _ = try await client.library() }
    XCTAssertNil(store.read())
    let sent = await stub.calls.count
    XCTAssertEqual(sent, 0)
  }
}
